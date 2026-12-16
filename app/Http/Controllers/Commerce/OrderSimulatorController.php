<?php

namespace App\Http\Controllers\Commerce;

use App\Services\RequestPermissions;
use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

class OrderSimulatorController
{
    public function page(Request $request)
    {
        $this->authorize($request);
        $actor = $request->user()->getAuthIdentifier();

        return $this->simulate(function () use ($actor) {
            DB::statement('EXEC dbo.sp_RequireCommerceOrderSimulation ?', [$actor]);

            return Inertia::render('Commerce/OrderSimulator');
        });
    }

    public function lookups(Request $request)
    {
        $this->authorize($request);
        $data = $request->validate([
            'productSearch' => 'nullable|string|max:150',
            'partySearch' => 'nullable|string|max:150',
            'brand' => 'nullable|integer|min:1',
            'selected' => 'sometimes|list|max:500',
            'selected.*' => 'integer|min:1',
        ]);

        return $this->simulate(fn () => array_combine(['products', 'parties', 'brands', 'units'], DB::selectResultSets(
            'EXEC dbo.sp_GetCommerceOrderSimulationLookups ?,?,?,?,?', [
                $request->user()->getAuthIdentifier(), $data['productSearch'] ?? null, $data['partySearch'] ?? null,
                $this->json($data['selected'] ?? []), $data['brand'] ?? null,
            ]
        )));
    }

    public function productDefaults(Request $request, int $product)
    {
        $this->authorize($request);
        return $this->simulate(function () use ($request, $product) {
            DB::statement('EXEC dbo.sp_RequireCommerceOrderSimulation ?', [$request->user()->getAuthIdentifier()]);
            [$rows, $levels] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$product]);
            $item = $rows[0] ?? null;
            abort_unless($item && (int) $item->IsActive === 1, 404);
            $base = collect($levels)->first(fn ($level) => (int) $level->Position === 0 && (int) $level->CanOrder === 1);

            return ['quantity' => $base ? (int) ($item->MinimumPurchaseQuantity ?? 1) : 1];
        });
    }

    public function calculate(Request $request)
    {
        $this->authorize($request);
        $data = $request->validate([
            'party' => 'required|integer|min:1', 'brand' => 'nullable|integer|min:1',
            'date' => 'required|date_format:Y-m-d', 'payment' => 'required|in:CASH,NON_CASH',
            'items' => 'required|list|max:500', 'items.*' => 'required|array:productId,unitId,quantity',
            'items.*.productId' => 'required|integer|min:1', 'items.*.unitId' => 'required|integer|min:1',
            'items.*.quantity' => 'required|integer|between:1,2147483647',
        ], [
            'payment.required' => 'نحوه پرداخت را انتخاب کنید.',
            'payment.in' => 'نحوه پرداخت باید نقدی یا غیرنقدی باشد.',
        ]);

        return $this->simulate(function () use ($request, $data) {
            $actor = $request->user()->getAuthIdentifier();
            $party = $data['party'];
            $brand = $data['brand'] ?? null;
            $date = $data['date'];
            $payment = $data['payment'];
            $items = $this->json($data['items']);
            [$lines, $groups] = DB::selectResultSets('EXEC dbo.sp_PrepareCommerceOrderSimulation ?,?,?,?', [$actor, $party, $brand, $items]);

            $pricing = [];
            $packages = [];
            foreach ($groups as $group) {
                [$prices, $units] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?', [
                    $actor, $group->ProductID, $date, $group->Packages, null, $party,
                ]);
                $pricing[$group->ProductID] = $prices[0];
                $packages[$group->ProductID] = array_column($units, 'PackageSaleAmount', 'Position');
            }

            $complete = true;
            $discountInput = [];
            foreach ($lines as $line) {
                $line->Price = $pricing[$line->ProductID];
                $line->UnitPrice = $packages[$line->ProductID][$line->Position] ?? null;
                if ($line->UnitPrice === null) {
                    $complete = false;
                }
                $discountInput[] = ['productId' => $line->ProductID, 'unitId' => $line->UnitID,
                    'quantity' => $line->Quantity, 'unitPrice' => $line->UnitPrice];
            }

            [$awards, $giftParticipation] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?', [
                $actor, $party, $brand, $date, $items, $payment,
            ]);

            $discounts = $allocations = $financialLines = [];
            $summary = null;
            if ($complete) {
                [$discounts, $allocations, $financialLines, $totals] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceDiscounts ?,?,?,?,?,?', [
                    $actor, $party, $brand, $date, $payment, $this->json($discountInput),
                ]);
                $summary = $totals[0];
            }

            [$giftMetadata, $discountMetadata, $giftTotals, $combined] = DB::selectResultSets(
                'EXEC dbo.sp_DescribeCommerceOrderSimulation ?,?,?,?,?', [
                    $actor, $this->json($awards), $this->json($discounts),
                    $summary->LineDiscountRial ?? null, $summary->OrderDiscountRial ?? null,
                ]
            );

            $giftByRule = array_column($giftMetadata, null, 'RuleID');
            $discountByRule = array_column($discountMetadata, null, 'RuleID');
            $awards = array_map(fn ($award) => (object) ((array) $award + (array) ($giftByRule[$award->RuleID] ?? [])), $awards);
            $discounts = array_map(fn ($discount) => (object) ((array) $discount + (array) ($discountByRule[$discount->RuleID] ?? [])), $discounts);

            $financialByLine = array_column($financialLines, null, 'LineID');
            foreach ($lines as $line) {
                $line->Financial = $this->stringFields($financialByLine[$line->LineID] ?? null, ['Gross', 'LineDiscount', 'NetRial', 'UnitPrice', 'BaseQuantity']);
            }
            if ($summary !== null) {
                $summary->TotalDiscountRial = $combined[0]->TotalDiscountRial;
                $summary = $this->stringFields($summary, ['GrossRial', 'LineDiscountRial', 'OrderDiscountRial', 'PayableRial']);
            }

            return [
                'complete' => $complete, 'lines' => $lines, 'summary' => $summary, 'giftTotals' => $giftTotals,
                'awards' => array_map(fn ($row) => $this->stringFields($row, ['GiftQuantity', 'GiftBaseQuantity', 'ParticipatingBaseQuantity']), $awards),
                'giftParticipation' => array_map(fn ($row) => $this->stringFields($row, ['PurchaseQuantity']), $giftParticipation),
                'discounts' => array_map(fn ($row) => $this->stringFields($row, ['CalculationBase', 'DiscountRial']), $discounts),
                'allocations' => array_map(fn ($row) => $this->stringFields($row, ['BaseQuantity', 'LineBasis', 'AllocatedRial']), $allocations),
            ];
        });
    }

    public function conditions(Request $request, string $kind, int $document, int $rule)
    {
        $this->authorize($request);
        $actor = $request->user()->getAuthIdentifier();
        $procedures = [
            'price' => 'sp_GetCommercePricingDocument',
            'gift' => 'sp_GetCommerceGiftDocument',
            'discount' => 'sp_GetCommerceDiscountDocument',
        ];
        abort_unless(isset($procedures[$kind]), 404);

        return $this->simulate(function () use ($actor, $kind, $document, $rule, $procedures) {
            DB::statement('EXEC dbo.sp_RequireCommerceOrderSimulation ?', [$actor]);
            [$header, $rows] = DB::selectResultSets('EXEC dbo.'.$procedures[$kind].' ?,?', [$actor, $document]);
            $row = collect($rows)->first(fn ($item) => (int) ($kind === 'price' ? $item->ItemID : $item->RuleID) === $rule);
            abort_unless($row && isset($header[0]), 404);

            foreach (['CustomerTypes', 'Types', 'Activities', 'Products', 'RuleBrands', 'RuleCategories'] as $field) {
                $row->$field = json_decode($row->$field ?? '[]', true, flags: JSON_THROW_ON_ERROR);
            }
            // Both sales lookup procedures expose the same CRM dictionaries.
            [, , $brands, $types, $activities] = DB::selectResultSets('EXEC dbo.sp_GetCommerceGiftLookups ?', [$actor]);

            $model = null;
            if ($kind !== 'price') {
                $modelProcedure = $kind === 'gift' ? 'sp_GetCommerceGiftModels' : 'sp_GetCommerceDiscountModels';
                $model = collect(DB::select('EXEC dbo.'.$modelProcedure.' ?', [$actor]))
                    ->first(fn ($entry) => (int) $entry->ModelVersionID === (int) $row->ModelVersionID);
                if ($model) {
                    $model->Tiers = json_decode($model->Tiers, true, flags: JSON_THROW_ON_ERROR);
                }
            }

            return ['document' => $header[0], 'rule' => $row, 'model' => $model, 'brands' => $brands, 'types' => $types, 'activities' => $activities];
        });
    }

    private function authorize(Request $request): void
    {
        $user = $request->user();
        abort_unless((bool) $user->IsActive, 403);
        $permissions = array_column(RequestPermissions::rows($user->getAuthIdentifier()), 'PermissionCode');
        $required = ['COMMERCE_ORDER_SIMULATOR_VIEW', 'COMMERCE_PRICING_VIEW', 'COMMERCE_GIFT_VIEW', 'COMMERCE_DISCOUNT_VIEW'];
        abort_if(array_diff($required, $permissions) !== [], 403);
    }

    private function simulate(callable $operation)
    {
        try {
            return $operation();
        } catch (QueryException $error) {
            return match ((int) ($error->errorInfo[1] ?? 0)) {
                51210, 51270, 51280 => abort(403),
                51295 => response()->json(['message' => $this->minimumPurchaseMessage($error)], 422),
                51211, 51215, 51271, 51281, 51291, 8115 => response()->json([
                    'message' => 'کالا، بسته‌بندی، تعداد یا مبلغ یکی از ردیف‌ها برای محاسبه معتبر نیست.',
                ], 422),
                default => throw $error,
            };
        }
    }

    private function minimumPurchaseMessage(QueryException $error): string
    {
        $message = (string) ($error->errorInfo[2] ?? '');
        $start = strpos($message, 'حداقل خرید');

        return $start === false ? 'تعداد یکی از کالاها از کف خرید آن کمتر است.' : substr($message, $start);
    }

    private function json(array $value): string
    {
        return json_encode($value, JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE);
    }

    private function stringFields(?object $row, array $fields): ?object
    {
        if ($row === null) {
            return null;
        }
        foreach ($fields as $field) {
            if (isset($row->$field)) {
                $row->$field = (string) $row->$field;
            }
        }

        return $row;
    }
}
