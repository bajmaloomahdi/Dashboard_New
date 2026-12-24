<?php

namespace App\Http\Controllers\Commerce;

use App\Services\RequestPermissions;
use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

class OrderSimulatorController
{
    public const REQUIRED_PERMISSIONS = ['COMMERCE_ORDER_SIMULATOR_VIEW', 'COMMERCE_PRICING_VIEW', 'COMMERCE_GIFT_VIEW', 'COMMERCE_DISCOUNT_VIEW'];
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
            'customersOnly' => 'sometimes|boolean',
            'brand' => 'nullable|integer|min:1',
            'selected' => 'sometimes|list|max:500',
            'selected.*' => 'integer|min:1',
        ]);

        if (!empty($data['customersOnly'])) {
            $search = trim($data['partySearch'] ?? '');
            return $this->simulate(fn () => ['parties' => DB::select(
                'EXEC dbo.sp_GetCommerceOrderSimulationLookups @Actor=?, @PartySearch=?, @CustomersOnly=1, @PartySize=?',
                [$request->user()->getAuthIdentifier(), $search !== '' ? $search : null, $search === '' ? 5 : 50]
            )]);
        }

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
            'preview' => 'sometimes|array:kind,document,rule|required_array_keys:kind,document',
            'preview.kind' => 'required_with:preview|in:gift,discount',
            'preview.document' => 'required_with:preview|integer|between:1,2147483647',
            'preview.rule' => 'sometimes|integer|between:1,2147483647',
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
            $preview = $data['preview'] ?? null;
            if ($preview === null) {
                [$lines, $groups] = DB::selectResultSets('EXEC dbo.sp_PrepareCommerceOrderSimulation ?,?,?,?', [$actor, $party, $brand, $items]);
                return $this->calculateGroup($actor, $party, $brand, $date, $payment, $items, $lines, $groups);
            }
            $procedure = $preview['kind'] === 'gift' ? 'sp_GetCommerceGiftDocument' : 'sp_GetCommerceDiscountDocument';
            [$header, $rules] = DB::selectResultSets('EXEC dbo.'.$procedure.' ?,?', [$actor, $preview['document']]);
            abort_unless(isset($header[0]) && in_array($header[0]->Status, ['DRAFT', 'APPROVED'], true), 404);
            abort_if(isset($preview['rule']) && !collect($rules)->contains(fn ($rule) => (int) $rule->RuleID === (int) $preview['rule']), 404);
            [$lines, $groups] = DB::selectResultSets('EXEC dbo.sp_PrepareCommerceOrderSimulation ?,?,?,?,?,?', [
                $actor, $party, $brand, $items, $preview['document'], $preview['kind'],
            ]);
            $results = [];
            foreach (collect($lines)->groupBy('BrandID') as $brandId => $brandLines) {
                $rows = $brandLines->values()->all();
                $productIds = array_map('intval', array_column($rows, 'ProductID'));
                $productGroups = array_values(array_filter($groups, fn ($group) => in_array((int) $group->ProductID, $productIds, true)));
                $brandItems = array_map(fn ($line) => [
                    'productId' => (int) $line->ProductID, 'unitId' => (int) $line->UnitID, 'quantity' => (int) $line->Quantity,
                ], $rows);
                $result = $this->calculateGroup($actor, $party, (int) $brandId, $date, $payment, $this->json($brandItems), $rows, $productGroups, $preview);
                $results[] = ['group' => ['BrandID' => (int) $brandId, 'BrandName' => $rows[0]->BrandName], 'result' => $result];
            }
            return ['previewGroups' => $results, 'document' => $header[0]];
        });
    }

    private function calculateGroup(int $actor, int $party, ?int $brand, string $date, string $payment, string $items, array $lines, array $groups, ?array $preview = null): array
    {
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

        $giftArguments = [$actor, $party, $brand, $date, $items, $payment];
        $giftPreview = ($preview['kind'] ?? null) === 'gift';
        $giftSets = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?'.($giftPreview ? ',NULL,?' : ''),
            $giftPreview ? [...$giftArguments, $preview['document']] : $giftArguments);
        [$awards, $giftParticipation] = $giftSets;
        $diagnostics = $giftPreview ? $giftSets[3] : [];

        $discounts = $allocations = $financialLines = [];
        $summary = null;
        if ($complete) {
            $discountArguments = [$actor, $party, $brand, $date, $payment, $this->json($discountInput)];
            $discountPreview = ($preview['kind'] ?? null) === 'discount';
            $discountSets = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceDiscounts ?,?,?,?,?,?'.($discountPreview ? ',NULL,?' : ''),
                $discountPreview ? [...$discountArguments, $preview['document']] : $discountArguments);
            [$discounts, $allocations, $financialLines, $totals] = $discountSets;
            if ($discountPreview) {
                $diagnostics = $discountSets[4];
            }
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
        foreach ($lines as $index => $line) {
            $line->Financial = $this->stringFields($financialByLine[$index + 1] ?? null, ['Gross', 'LineDiscount', 'NetRial', 'UnitPrice', 'BaseQuantity']);
        }
        if ($summary !== null) {
            $summary->TotalDiscountRial = $combined[0]->TotalDiscountRial;
            $summary = $this->stringFields($summary, ['GrossRial', 'LineDiscountRial', 'OrderDiscountRial', 'PayableRial']);
        }

        if ($preview !== null) {
            foreach ($allocations as $allocation) {
                $allocation->LineID = $lines[$allocation->LineID - 1]->LineID;
            }
            foreach ($diagnostics as $rule) {
                $rule->ProductConditions = json_decode($rule->ProductConditions ?: '[]', true, flags: JSON_THROW_ON_ERROR);
                $rule->Evaluations = json_decode($rule->Evaluations ?: '[]', true, flags: JSON_THROW_ON_ERROR);
                if ($giftPreview && $complete) {
                    foreach ($rule->Evaluations as &$evaluation) {
                        $products = array_column($evaluation['Products'] ?? [], 'ProductID');
                        $evaluation['MatchedAmount'] = (string) array_sum(array_map(fn ($line) =>
                            in_array((int) $line->ProductID, $products, true) ? (int) $line->Financial->Gross : 0, $lines));
                    }
                    unset($evaluation);
                }
            }
        }
        return [
            ...($preview !== null ? ['diagnostics' => $diagnostics] : []),
            'complete' => $complete, 'lines' => $lines, 'summary' => $summary, 'giftTotals' => $giftTotals,
            'awards' => array_map(fn ($row) => $this->stringFields($row, ['GiftQuantity', 'GiftBaseQuantity', 'ParticipatingBaseQuantity']), $awards),
            'giftParticipation' => array_map(fn ($row) => $this->stringFields($row, ['PurchaseQuantity']), $giftParticipation),
            'discounts' => array_map(fn ($row) => $this->stringFields($row, ['CalculationBase', 'DiscountRial']), $discounts),
            'allocations' => array_map(fn ($row) => $this->stringFields($row, ['BaseQuantity', 'LineBasis', 'AllocatedRial']), $allocations),
        ];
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

            foreach (['CustomerTypes', 'Types', 'Activities', 'Products', 'RuleBrands', 'RuleCategories', 'RuleSuppliers'] as $field) {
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
        abort_if(array_diff(self::REQUIRED_PERMISSIONS, $permissions) !== [], 403);
    }

    private function simulate(callable $operation)
    {
        try {
            return $operation();
        } catch (QueryException $error) {
            return match ((int) ($error->errorInfo[1] ?? 0)) {
                51210, 51270, 51280 => abort(403),
                51295 => response()->json(['message' => $this->minimumPurchaseMessage($error)], 422),
                51335 => response()->json(['message' => 'محدودیت خرید مشتری اجازه خرید یکی از کالاها را نمی‌دهد.'], 422),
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
