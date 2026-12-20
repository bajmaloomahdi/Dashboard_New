<?php

namespace App\Services\Commerce;

use Closure;
use Illuminate\Http\Exceptions\HttpResponseException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use PDOException;

final class CheckoutPersistence
{
    public function confirm(int $actor, string $requestId, string $inputHash, Closure $save): array
    {
        $transactionLevel = DB::transactionLevel();
        $acknowledgment = null;
        for ($attempt = 1; $attempt <= 3; $attempt++) {
            $readingReceipt = true;
            try {
                // Always resolve an earlier submission before recomputing or writing anything.
                $receipt = $this->receipt($actor, $requestId, $inputHash, $acknowledgment);
                if ($receipt !== null) {
                    return $receipt;
                }
                if ($acknowledgment !== null) {
                    $this->pending(true);
                }

                $readingReceipt = false;
                $acknowledgment = DB::transaction(function () use ($save, $inputHash) {
                    $sets = $save();
                    $ack = $sets[0][0] ?? null;
                    if (count($sets) !== 1 || count($sets[0] ?? []) !== 1 || ! is_object($ack)
                        || ! preg_match('/^[1-9][0-9]*$/D', (string) ($ack->SubmissionID ?? ''))
                        || ! hash_equals($inputHash, (string) ($ack->InputHash ?? ''))
                        || (! property_exists($ack, 'OrderCount'))
                        || ($ack->OrderCount !== null && (int) $ack->OrderCount < 1)) {
                        // The exception must leave the transaction before any success can be returned.
                        $this->pending(false);
                    }
                    return $ack;
                }, 1);

                // DB::transaction has committed its write transaction before fetching the receipt.
                $readingReceipt = true;
                if (DB::transactionLevel() !== $transactionLevel) {
                    $this->pending(true);
                }
                $receipt = $this->receipt($actor, $requestId, $inputHash, $acknowledgment);
                if ($receipt === null) {
                    $this->pending(true);
                }
                return $receipt;
            } catch (PDOException $error) {
                $native = (int) ($error->errorInfo[1] ?? 0);
                $sqlState = (string) ($error->errorInfo[0] ?? $error->getCode());
                $connectionUncertain = str_starts_with($sqlState, '08') || in_array($sqlState, ['HYT00', 'HYT01'], true);
                $retryable = $native === 1205 || $connectionUncertain;
                if ($retryable && $attempt < 3 && DB::transactionLevel() === $transactionLevel) {
                    Log::info('commerce.checkout.retry', ['requestId' => $requestId, 'attempt' => $attempt, 'native' => $native, 'receipt' => $readingReceipt]);
                    if ($connectionUncertain && $transactionLevel === 0) {
                        DB::disconnect();
                    }
                    usleep(random_int(50_000, 150_000) * $attempt);
                    continue;
                }
                if ($readingReceipt || $retryable) {
                    Log::warning('commerce.checkout.pending', ['requestId' => $requestId, 'attempt' => $attempt, 'native' => $native, 'receipt' => $readingReceipt]);
                    $this->pending($acknowledgment !== null);
                }
                throw $error;
            }
        }
        $this->pending($acknowledgment !== null);
    }

    private function receipt(int $actor, string $requestId, string $inputHash, ?object $ack): ?array
    {
        $sets = DB::selectResultSets('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?,1', [$actor, $requestId], false);
        $state = $sets[0][0] ?? null;
        $orders = $sets[1] ?? [];
        if (count($sets) !== 2 || count($sets[0] ?? []) !== 1 || ! is_object($state)) {
            $this->pending($ack !== null);
        }
        if (($state->ReceiptState ?? null) === 'DENIED') {
            abort(403, 'دسترسی به رسید این سفارش مجاز نیست.');
        }
        if (($state->ReceiptState ?? null) === 'MISSING' && $orders === []) {
            return null;
        }
        if (($state->ReceiptState ?? null) !== 'FOUND' || ! preg_match('/^[1-9][0-9]*$/D', (string) ($state->SubmissionID ?? ''))) {
            $this->pending($ack !== null);
        }
        abort_unless(hash_equals($inputHash, (string) $state->InputHash), 409, 'این شناسه قبلاً برای سفارش دیگری استفاده شده است.');
        if ($ack !== null && ((string) $ack->SubmissionID !== (string) $state->SubmissionID
            || ($ack->OrderCount !== null && (int) $ack->OrderCount !== (int) $state->OrderCount))) {
            $this->pending(true);
        }
        if ((int) $state->OrderCount < 1 || count($orders) !== (int) $state->OrderCount) {
            $this->pending(true);
        }
        $ids = [];
        foreach ($orders as $order) {
            $id = (string) ($order->OrderID ?? '');
            if (! preg_match('/^[1-9][0-9]*$/D', $id) || isset($ids[$id])
                || ! hash_equals($inputHash, (string) ($order->InputHash ?? ''))
                || ! preg_match('/^[0-9]+$/D', (string) ($order->PayableRial ?? ''))
                || (int) ($order->ItemCount ?? 0) < 1) {
                $this->pending(true);
            }
            $ids[$id] = true;
        }
        return ['orders' => $orders];
    }

    private function pending(bool $committed): never
    {
        throw new HttpResponseException(response()->json([
            'code' => 'CHECKOUT_PENDING',
            'message' => $committed
                ? 'سفارش ثبت شده است اما دریافت رسید تکمیل نشد. برای بازیابی رسید، دوباره تلاش کنید.'
                : 'نتیجه ثبت سفارش هنوز مشخص نیست. سبد خرید حفظ شده است. با همان سفارش دوباره تلاش کنید.',
        ], 503));
    }
}
