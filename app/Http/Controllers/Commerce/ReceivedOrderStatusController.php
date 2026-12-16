<?php

namespace App\Http\Controllers\Commerce;

use App\Services\Message\MessageComposer;
use App\Services\RequestPermissions;
use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

final class ReceivedOrderStatusController extends ShopController
{
    private const PERMISSIONS = [
        'APPROVED' => 'COMMERCE_ORDERS_APPROVE',
        'REJECTED' => 'COMMERCE_ORDERS_REJECT',
        'PENDING' => 'COMMERCE_ORDERS_RETURN',
    ];

    public function show(Request $request, string $order)
    {
        $actor = $this->authorizedActor($request, $order);
        $header = $this->orderPage($request, $actor, 'RECEIVED', [$order])['orders'][0] ?? null;
        abort_if($header === null, 404, 'سفارش در محدودهٔ دسترسی شما نیست.');

        try {
            [[$status], $history, $products] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceReceivedOrderStatus ?,?',
                [$actor, $order],
            );
        } catch (QueryException $error) {
            $this->handleDatabaseError($error);
        }

        return response()->json([
            'order' => $header,
            'status' => $status->Status,
            'version' => (int) $status->StatusVersion,
            'actions' => [
                'APPROVED' => (bool) $status->CanApprove,
                'REJECTED' => (bool) $status->CanReject,
                'PENDING' => (bool) $status->CanReturn,
            ],
            'history' => $history,
            'products' => (object) array_column($products, null, 'ProductID'),
        ])->header('Cache-Control', 'no-store');
    }

    public function update(Request $request, string $order, MessageComposer $messages)
    {
        $actor = $this->authorizedActor($request, $order);
        $input = $request->validate([
            'status' => ['required', Rule::in(array_keys(self::PERMISSIONS))],
            'version' => 'required|integer|between:0,2147483646',
            'requestId' => 'required|uuid',
            'reason' => 'nullable|required_unless:status,APPROVED|string|max:1000',
        ], ['reason.required_unless' => 'ثبت دلیل برای این عملیات الزامی است.']);
        abort_unless(in_array(self::PERMISSIONS[$input['status']],
            array_column(RequestPermissions::rows($actor), 'PermissionCode'), true), 403, 'مجوز این عملیات را ندارید.');

        try {
            $replayed = DB::transaction(function () use ($actor, $order, $input, $messages): bool {
                $result = DB::selectOne('EXEC dbo.sp_ChangeCommerceReceivedOrderStatus ?,?,?,?,?,?', [
                    $actor, $order, $input['version'], $input['requestId'], $input['status'], $input['reason'] ?? null,
                ]);
                if ($result->Replayed) {
                    return true;
                }
                if ($result->Recipients) {
                    $this->notify($messages, $actor, $order, $result, $input);
                }
                return false;
            });
        } catch (QueryException $error) {
            $this->handleDatabaseError($error);
        }

        return response()->json(['replayed' => $replayed]);
    }

    private function authorizedActor(Request $request, string $order): int
    {
        abort_if(strlen($order) === 19 && strcmp($order, '9223372036854775807') > 0, 404);
        $actor = (int) $request->user()->getAuthIdentifier();
        $this->requireCheckoutMenu($actor, 'commerce/received-orders');

        return $actor;
    }

    private function notify(MessageComposer $messages, int $actor, string $order, object $result, array $input): void
    {
        abort_unless($result->MessageTypeID && $result->PriorityID, 503, 'تنظیمات اعلان را بررسی کنید.');
        $status = match ($input['status']) {
            'APPROVED' => 'تأیید شده',
            'REJECTED' => 'رد شده',
            'PENDING' => 'در انتظار تأیید',
        };
        $subject = "سفارش {$order} · {$status} · {$result->SellerName}";
        $body = $subject;
        if ($input['status'] === 'REJECTED') {
            $body .= "\nدلیل رد {$input['reason']}";
            $subject .= " · دلیل رد {$input['reason']}";
        }
        $notice = $messages->insert([
            'MessageTypeID' => (int) $result->MessageTypeID,
            'msgPriorityID' => (int) $result->PriorityID,
            'Subject' => mb_strimwidth($subject, 0, 490, '…', 'UTF-8'),
            'MessageText' => $body,
            'RecipientType' => 1,
            'RecipientUserIDs' => explode(',', $result->Recipients),
            'SenderUserID' => $actor,
            'CreateUserID' => $actor,
        ]);
        abort_unless($notice['success'], 503, 'ثبت اعلان انجام نشد. دوباره تلاش کنید.');
    }

    private function handleDatabaseError(QueryException $error): never
    {
        match ((int) ($error->errorInfo[1] ?? 0)) {
            51330 => abort(403, 'مجوز این عملیات یا دسترسی به سفارش را ندارید.'),
            51331 => abort(409, 'وضعیت سفارش تغییر کرده است. وضعیت تازه را بررسی کنید.'),
            51332 => abort(422, 'وضعیت یا دلیل تغییر نامعتبر است.'),
            default => throw $error,
        };
    }
}
