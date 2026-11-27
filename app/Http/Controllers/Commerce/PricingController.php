<?php

namespace App\Http\Controllers\Commerce;

use App\Services\RequestPermissions;

use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use Inertia\Inertia;

class PricingController
{
    private const STATUSES = 'DRAFT,PENDING_APPROVAL,APPROVED,CANCELLED';

    public function page(Request $request)
    {
        $actor = $this->actor($request);
        $permissions = array_column(RequestPermissions::rows($actor), 'PermissionCode');
        abort_unless(in_array('COMMERCE_PRICING_VIEW', $permissions, true), 403);

        return Inertia::render('Commerce/Pricing', [
            'permissions' => array_values(array_filter($permissions, fn ($code) => str_starts_with($code, 'COMMERCE_PRICING_'))),
        ]);
    }

    public function index(Request $request): array
    {
        $actor = $this->actor($request);
        $data = $request->validate([
            'page' => 'required|integer|min:1', 'size' => 'required|integer|between:10,100',
            'number' => 'nullable|regex:/\A[0-9]{1,12}\z/', 'search' => 'nullable|string|max:200',
            'statuses' => 'sometimes|list|max:4', 'statuses.*' => 'in:'.self::STATUSES,
            'sort' => 'required|in:number,effective', 'descending' => 'required|boolean',
        ]);
        [$count, $items] = $this->sql(fn () => DB::selectResultSets('EXEC dbo.sp_GetCommercePricingDocuments ?,?,?,?,?,?,?,?', [
            $actor, $data['page'], $data['size'], $data['search'] ?? null,
            isset($data['statuses']) ? json_encode($data['statuses'], JSON_THROW_ON_ERROR) : null,
            $data['sort'], (int) $data['descending'], $data['number'] ?? null,
        ]));
        return ['items' => $items, 'total' => (int) $count[0]->Total];
    }

    public function lookups(Request $request): array
    {
        $actor = $this->actor($request);
        $data = $request->validate(['search' => 'nullable|string|max:150', 'product' => 'nullable|integer|min:1']);
        [$products, $types, $levels] = $this->sql(fn () => DB::selectResultSets('EXEC dbo.sp_GetCommercePricingLookups ?,?,?', [
            $actor, $data['search'] ?? null, $data['product'] ?? null,
        ]));
        return compact('products', 'types', 'levels');
    }

    public function show(Request $request, int $document): array
    {
        return $this->detail($this->actor($request), $document);
    }

    public function save(Request $request, ?int $document = null): array
    {
        $actor = $this->actor($request);
        $money = 'nullable|string|regex:/\A[0-9]{1,19}\z/';
        $data = $request->validate([
            'revision' => [$document ? 'required' : 'nullable', 'regex:/\A[0-9a-fA-F]{16}\z/'],
            'effectiveFrom' => 'required|date_format:Y-m-d',
            'effectiveTo' => 'nullable|date_format:Y-m-d|after_or_equal:effectiveFrom',
            'description' => 'required|string|max:1000', 'reason' => 'nullable|string|max:1000',
            'notes' => 'sometimes|nullable|string|max:1000',
            'items' => 'present|list|max:500',
            'items.*' => 'required|array:productId,priceType,amount,ruleType,quantityOperator,minQuantity,description,customerTypes',
            'items.*.productId' => 'required|integer|min:1',
            'items.*.priceType' => 'required|in:SALE_BASE,SALE_CONDITIONAL,CONSUMER',
            'items.*.amount' => 'required|string|regex:/\A[0-9]{1,19}\z/',
            'items.*.ruleType' => 'nullable|in:CUSTOMER,QUANTITY,COMBINED',
            'items.*.quantityOperator' => 'nullable|in:GT,GTE',
            'items.*.minQuantity' => $money,
            'items.*.description' => 'nullable|string|max:500',
            'items.*.customerTypes' => 'sometimes|list|max:100',
            'items.*.customerTypes.*' => 'integer|between:-2147483647,2147483647|not_in:0',
        ]);
        $data['items'] = array_map(static function ($item) {
            $item['customerTypes'] = array_map('intval', $item['customerTypes'] ?? []);
            return $item;
        }, $data['items']);
        $statement = 'EXEC dbo.sp_SaveCommercePricingDocument ?,?,?,?,?,?,?,?';
        $bindings = [
            $actor, $document, $data['revision'] ?? null, $data['effectiveFrom'], $data['effectiveTo'] ?? null,
            $data['description'] ?? null, json_encode($data['items'], JSON_THROW_ON_ERROR), $data['reason'] ?? null,
        ];
        if (array_key_exists('notes', $data)) {
            $statement .= ',?,?';
            array_push($bindings, $data['notes'], 1);
        }
        $saved = $this->sql(fn () => DB::selectOne($statement, $bindings));
        return $this->detail($actor, (int) $saved->DocumentID);
    }

    public function status(Request $request, int $document): array
    {
        $actor = $this->actor($request);
        $data = $request->validate([
            'revision' => ['required', 'regex:/\A[0-9a-fA-F]{16}\z/'],
            'action' => 'required|in:SUBMIT,APPROVE,RETURN,CANCEL',
            'reason' => 'required_if:action,CANCEL|nullable|string|max:1000',
        ]);
        $this->sql(fn () => DB::statement('EXEC dbo.sp_SetCommercePricingDocumentStatus ?,?,?,?,?', [
            $actor, $document, $data['revision'], $data['action'], $data['reason'] ?? null,
        ]));
        return $this->detail($actor, $document);
    }

    public function history(Request $request): array
    {
        $actor = $this->actor($request);
        $data = $request->validate([
            'document' => 'required_without:product|nullable|integer|min:1', 'product' => 'nullable|integer|min:1',
        ]);
        return ['entries' => $this->sql(fn () => DB::select('EXEC dbo.sp_GetCommercePricingHistory ?,?,?', [
            $actor, $data['document'] ?? null, $data['product'] ?? null,
        ]))];
    }

    public function preview(Request $request): array
    {
        $actor = $this->actor($request);
        $data = $request->validate([
            'product' => 'required|integer|min:1', 'asOf' => 'nullable|date_format:Y-m-d', 'party' => 'nullable|integer|min:1',
            'types' => 'sometimes|list|max:100|prohibits:party', 'types.*' => 'integer|between:-2147483647,2147483647|not_in:0|distinct',
            'packages' => 'required|list|min:1|max:8',
            'packages.*' => 'array:position,quantity',
            'packages.*.position' => 'required|integer|between:0,7|distinct',
            'packages.*.quantity' => 'required|string|regex:/\A[0-9]{1,19}\z/',
        ]);
        [$price, $packages] = $this->sql(fn () => DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?', [
            $actor, $data['product'], $data['asOf'] ?? null, json_encode($data['packages'], JSON_THROW_ON_ERROR),
            isset($data['types']) ? json_encode(array_map('intval', $data['types']), JSON_THROW_ON_ERROR) : null,
            $data['party'] ?? null,
        ]));
        return ['price' => $price[0], 'packages' => $packages];
    }

    private function detail(int $actor, int $id): array
    {
        [$documents, $items] = $this->sql(fn () => DB::selectResultSets('EXEC dbo.sp_GetCommercePricingDocument ?,?', [$actor, $id]));
        abort_if($documents === [], 404);
        foreach ($items as $item) {
            $item->CustomerTypes = array_map('intval', array_column(json_decode($item->CustomerTypes ?? '[]', true, flags: JSON_THROW_ON_ERROR), 'PartyTypeID'));
        }
        return ['document' => $documents[0], 'items' => $items];
    }

    private function actor(Request $request): int
    {
        $actor = (int) $request->user()->getAuthIdentifier();
        $menus = DB::select('EXEC dbo.sp_GetUserMenus @UserID=?', [$actor]);
        abort_unless(collect($menus)->contains(fn ($menu) => trim((string) ($menu->Url ?? ''), '/') === 'commerce/pricing'), 403);
        return $actor;
    }

    private function sql(callable $operation): mixed
    {
        try {
            return $operation();
        } catch (QueryException $error) {
            $number = (int) ($error->errorInfo[1] ?? 0);
            abort_if($number === 51210, 403);
            $message = match ($number) {
                51211 => 'نوع شرط، مبلغ، تعداد یا تاریخ واردشده معتبر نیست.',
                51212 => 'سند باید برای هر کالا دقیقاً یک قیمت پایه داشته باشد. کالاها و نوع مشتری را بررسی کنید.',
                51213 => 'سند تغییر کرده یا این عملیات در وضعیت فعلی مجاز نیست. سند را دوباره باز کنید.',
                51214 => 'شرط‌های هم‌اولویت یا سند تأییدشدهٔ هم‌تاریخ برای همین کالا وجود دارد.',
                51215, 8115 => 'مقدار محاسبه‌شده از محدودهٔ مجاز بیشتر است.',
                default => throw $error,
            };
            throw ValidationException::withMessages(['pricing' => $message]);
        }
    }
}
