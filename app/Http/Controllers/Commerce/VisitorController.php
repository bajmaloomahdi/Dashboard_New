<?php

namespace App\Http\Controllers\Commerce;

use App\Services\Commerce\CheckoutCalculation;
use App\Services\Commerce\CommerceMenuAccess;
use App\Services\Crm\CrmPartyService;
use App\Services\RequestPermissions;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;

final class VisitorController extends ShopController
{
    public function login(Request $request)
    {
        return $request->user()
            ? redirect()->route('visitor.app')
            : $this->shell(['login' => true, 'sessionExpired' => $request->query('reason') === 'idle']);
    }

    public function screen(Request $request)
    {
        $context = $this->context($request);
        $banners = $context['mode'] === 'customer' ? $this->banners() : [];

        return $this->shell($context + [
            'idleSession' => $request->attributes->get(\App\Services\IdleSession::ATTRIBUTE),
            'pushSession' => hash('sha256', $request->session()->getId()),
            'banners' => array_values(array_map(fn ($banner) => [
                'id' => $banner['id'],
                'url' => route('visitor.banner', $banner['id'], false),
                'destination' => $banner['destination'],
            ], array_filter($banners, fn ($banner) => $banner['placement'] === 'home'))),
        ]);
    }

    public function products(Request $request)
    {
        $actor = $this->actor($request);
        if (!$this->isMarketerCheckout($request)) {
            $preview = $request->validate(['preview' => 'sometimes|boolean'])['preview'] ?? false;
            if ($preview) {
                $request->merge(['size' => 6, 'page' => 1]);
            }
            $catalog = parent::catalog($request);
            foreach ($catalog['brands'] as $brand) {
                $brand->BrandID = (int) $brand->BrandID;
                if ($brand->LogoUrl) {
                    $brand->LogoUrl = route('visitor.logo', $brand->BrandID, false);
                }
            }
            $this->normalizeCatalog($catalog['items'], $catalog['categories']);
            if ($preview && $request->input('section') === 'featured') {
                foreach ($catalog['items'] as $item) {
                    $offers = $this->productOffers($item->ProductID);
                    $item->HasGift = count($offers['gifts']) > 0;
                    $item->HasDiscount = count($offers['discounts']) > 0;
                }
            }
            return $this->json($catalog);
        }

        $channel = $this->checkoutChannel($request);
        $input = $request->validate([
            'brand' => ($channel === 'PURCHASE' ? 'required' : 'nullable').'|integer|min:1|max:2147483647',
            'party' => ($channel === 'PURCHASE' ? 'required' : 'nullable').'|integer|min:1|max:2147483647',
            'search' => 'nullable|string|max:150',
            'category' => 'nullable|integer|min:1|max:2147483647',
            'brands' => 'sometimes|list|max:100', 'brands.*' => 'integer|min:1|max:2147483647|distinct',
            'categories' => 'sometimes|list|max:100', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
            'allBrands' => 'sometimes|boolean',
            'page' => 'sometimes|integer|between:1,1000000',
            'size' => 'sometimes|integer|between:1,24',
            'offer' => 'nullable|in:gift,discount',
        ]);
        abort_if($channel === 'MARKETER' && !isset($input['party']) && isset($input['offer']), 422,
            'برای مشاهده پیشنهادهای فروش ابتدا مشتری را انتخاب کنید.');
        return $this->checkoutOperation(function () use ($actor, $input, $channel) {
            $brandId = isset($input['brand']) ? (int) $input['brand'] : null;
            $parameters = [$actor, $channel, $brandId, isset($input['party']) ? (int) $input['party'] : null, $input['search'] ?? null,
                $input['category'] ?? null, $input['page'] ?? 1, $input['size'] ?? 24,
                isset($input['offer']) ? strtoupper($input['offer']) : null];
            $procedure = 'EXEC dbo.sp_GetVisitorOperatorCatalog ?,?,?,?,?,?,?,?,?';
            if (isset($input['brands']) || isset($input['categories']) || !empty($input['allBrands'])) {
                $procedure .= ',?,?';
                $parameters[] = isset($input['brands']) ? json_encode($input['brands'], JSON_THROW_ON_ERROR)
                    : (!empty($input['allBrands']) ? '[]' : null);
                $parameters[] = isset($input['categories']) ? json_encode($input['categories'], JSON_THROW_ON_ERROR) : null;
            }
            [$count, $items, $units, $categories, $brands, $leafBrands] = array_pad(DB::selectResultSets($procedure, $parameters), 6, []);
            $units = collect($units)->groupBy('ProductID');
            foreach ($items as $item) {
                $item->units = $units->get($item->ProductID, collect())->values();
            }
            $this->normalizeCatalog($items, $categories);

            $result = [
                'items' => $items, 'total' => (int) $count[0]->Total, 'categories' => $categories,
                'brands' => array_map(fn ($brand) => [
                    'BrandID' => (int) $brand->BrandID,
                    'Name' => $brand->Name,
                    'LogoUrl' => empty($brand->HasLogo) ? null : route('visitor.logo', [
                        'brand' => (int) $brand->BrandID, 'operation' => $channel === 'PURCHASE' ? 'purchase' : 'sales',
                    ], false),
                ], $brands),
            ];
            if ($channel === 'MARKETER' && $brandId === null) {
                $result['categoryOptions'] = collect($leafBrands)->groupBy('ProductCategoryID')
                    ->map(fn ($rows) => [
                        'ProductCategoryID' => (int) $rows->first()->ProductCategoryID,
                        'DisplayName' => $rows->first()->DisplayName,
                        'BrandIDs' => $rows->pluck('BrandID')->map(fn ($id) => (int) $id)->values()->all(),
                    ])->values()->all();
            }
            return $this->json($result);
        });
    }

    public function validateCatalogSelection(Request $request, int $product)
    {
        $actor = $this->actor($request);
        abort_unless($this->isMarketerCheckout($request) && $this->checkoutChannel($request) === 'MARKETER', 403);
        $this->requireCheckoutMenu($actor, 'commerce/checkout');
        abort_unless($product > 0 && $product <= 2147483647, 404);
        $input = $request->validate([
            'party' => 'required|integer|min:1|max:2147483647',
            'brand' => 'required|integer|min:1|max:2147483647',
            'unitId' => 'required|integer|min:1|max:2147483647',
            'quantity' => 'required|integer|min:1|max:2147483647',
        ]);
        $party = (int) $input['party'];
        $brand = (int) $input['brand'];
        $items = json_encode([['productId' => $product, 'unitId' => (int) $input['unitId'],
            'quantity' => (int) $input['quantity']]], JSON_THROW_ON_ERROR);

        return $this->checkoutOperation(function () use ($actor, $product, $party, $brand, $items) {
            [$groups, $lines] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel=?, @RequiredBrand=?, @RequiredProduct=?',
                [$actor, $items, $party, 'MARKETER', $brand, $product],
            );
            abort_unless(count($groups) === 1 && count($lines) === 1, 403, 'کالا برای مشتری انتخاب‌شده مجاز نیست.');
            [, $units] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?,?,?,?,?', [
                $actor, null, null, null, null, $groups[0]->CustomerPartyID, $items, 'MARKETER', 1, $groups[0]->BrandID,
            ]);
            $unit = collect($units)->first(fn ($row) => (int) $row->ProductID === $product
                && (int) $row->Position === (int) $lines[0]->Position);
            abort_if($unit?->PackageSaleAmount === null, 422, 'برای این کالا و بسته‌بندی قیمت فروش معتبر وجود ندارد.');

            return $this->json(['unitPrice' => (string) $unit->PackageSaleAmount]);
        });
    }

    public function homeCatalog(Request $request)
    {
        $this->requireCustomerMode($request);
        $actor = $this->actor($request);

        return $this->checkoutOperation(function () use ($actor) {
            [$totals, $members, $items, $units, $brands, $categories] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?,?,?',
                [null, '[]', '[]', 1, 24, 0, null, $actor, 1],
            );

            $units = collect($units)->groupBy('ProductID');
            foreach ($items as $item) {
                $item->units = $units->get($item->ProductID, collect())->values();
            }
            $this->normalizeCatalog($items, $categories);
            $products = collect($items)->keyBy('ProductID');

            foreach ($brands as $brand) {
                $brand->BrandID = (int) $brand->BrandID;
                $brand->LogoUrl = $brand->HasLogo ? route('visitor.logo', $brand->BrandID, false) : null;
                unset($brand->HasLogo);
            }

            $sections = [];
            foreach (['initial' => 'InitialTotal', 'featured' => 'FeaturedTotal', 'recent' => 'RecentTotal'] as $name => $total) {
                $sections[$name] = ['items' => [], 'total' => (int) $totals[0]->{$total}];
            }
            $featuredIds = collect($members)->where('Section', 'featured')->pluck('ProductID')->map(fn ($id) => (int) $id)->values()->all();
            $badges = $featuredIds ? collect(DB::select('EXEC dbo.sp_GetCommerceShopProductOffers ?,?,?', [
                null, json_encode($featuredIds, JSON_THROW_ON_ERROR), $actor,
            ]))->keyBy('ProductID') : collect();
            foreach ($members as $member) {
                $item = $products->get($member->ProductID);
                if ($member->Section === 'featured') {
                    // The same product can be displayed in other sections without offer badges.
                    $item = clone $item;
                    $badge = $badges->get($item->ProductID);
                    abort_unless($badge, 404);
                    $item->HasGift = (bool) $badge->HasGift;
                    $item->HasDiscount = (bool) $badge->HasDiscount;
                }
                $sections[$member->Section]['items'][] = $item;
            }

            return $this->json($sections + ['brands' => $brands, 'categories' => $categories]);
        });
    }

    private function normalizeCatalog(array $items, array $categories): void
    {
        $factors = $items ? collect(DB::select('EXEC dbo.sp_GetVisitorPackagingFactors ?', [
            json_encode(array_map('intval', array_column($items, 'ProductID')), JSON_THROW_ON_ERROR),
        ]))->groupBy('ProductID') : collect();
        foreach ($items as $item) {
            $item->ProductID = (int) $item->ProductID;
            if (isset($item->BrandID)) {
                $item->BrandID = (int) $item->BrandID;
            }
            $item->ImageID = isset($item->ImageID) ? (int) $item->ImageID : null;
            $units = $factors->get($item->ProductID, collect())->keyBy('PackagingTypeID');
            foreach ($item->units as $unit) {
                $unit->PackagingTypeID = (int) $unit->PackagingTypeID;
                $unit->BaseUnits = $units->get($unit->PackagingTypeID)->BaseUnits ?? null;
            }
        }
        foreach ($categories as $category) {
            $category->ProductCategoryID = (int) $category->ProductCategoryID;
            $category->ParentCategoryID = isset($category->ParentCategoryID) ? (int) $category->ParentCategoryID : null;
        }
    }

    public function customers(Request $request)
    {
        $input = $request->validate([
            'brand' => 'nullable|integer|min:1|max:2147483647',
            'search' => 'nullable|string|max:150',
        ]);
        $brand = isset($input['brand']) ? (int) $input['brand'] : null;
        $actor = $this->customerPickerActor($request, $brand);

        $search = trim($input['search'] ?? '');

        return $this->json(DB::select('EXEC dbo.sp_GetVisitorAuthorizedCustomers ?,?,?,NULL,?', [
            $actor, $brand, $search === '' ? null : $search, $search === '' ? 5 : 50,
        ]));
    }

    public function recentCustomers(Request $request)
    {
        $input = $request->validate(['brand' => 'nullable|integer|min:1|max:2147483647']);
        $brand = isset($input['brand']) ? (int) $input['brand'] : null;
        $actor = $this->customerPickerActor($request, $brand);
        $candidates = [];
        foreach ($this->confirmedOrders($actor, 'MARKETER') as $order) {
            $group = self::orderSummary($order)->details['group'] ?? [];
            $party = (int) ($group['CustomerPartyID'] ?? 0);
            if ($party > 0 && ($brand === null || (int) ($group['BrandID'] ?? 0) === $brand)) {
                $candidates[$party] = $party;
                if (count($candidates) === 10) {
                    break;
                }
            }
        }

        $customers = $candidates ? DB::select('EXEC dbo.sp_GetVisitorAuthorizedCustomers ?,?,?,?', [
            $actor, $brand, null, json_encode(array_values($candidates), JSON_THROW_ON_ERROR),
        ]) : [];

        return $this->json(array_slice($customers, 0, 5));
    }

    private function customerPickerActor(Request $request, ?int $brand): int
    {
        $actor = $this->actor($request);
        abort_unless($this->checkoutChannel($request) === 'MARKETER'
            && ($brand === null || in_array($brand, array_column($this->context($request)['brands'], 'BrandID'), true)), 403);

        return $actor;
    }

    public function history(Request $request)
    {
        $actor = $this->actor($request);
        $channel = $this->checkoutChannel($request);
        if ($channel === 'SHOP') {
            if ($this->context($request)['managedCustomer']) {
                $history = $this->galleryHistory($request, $actor);
            } else {
                $receiptOnly = $request->validate(['receiptOnly' => 'sometimes|boolean'])['receiptOnly'] ?? false;
                $history = $this->orderPage($request, $actor, 'SHOP', includeOptions: !$receiptOnly);
            }
            return $this->json($request->has('page') ? $history : $history['orders']);
        }
        $query = $channel === 'MARKETER' ? $request->validate([
            'search' => 'nullable|string|max:150',
            'from' => 'nullable|date_format:Y-m-d',
            'through' => 'nullable|date_format:Y-m-d',
            'status' => 'nullable|in:PENDING,APPROVED,REJECTED,CONFIRMED',
            'page' => 'sometimes|integer|between:1,1000000',
            'orderIds' => 'sometimes|list|max:100', 'orderIds.*' => ['regex:/^[1-9][0-9]{0,18}$/D','distinct'],
        ]) : [];
        if (($query['status'] ?? null) === 'CONFIRMED') {
            $query['status'] = 'PENDING';
        }
        $paged = isset($query['page']);
        if ($channel === 'MARKETER') {
            [$total, $rows] = $this->marketerHistory($actor, $query);
        } else {
            $rows = $this->confirmedOrders($actor, $channel);
        }
        $orders = array_map(self::orderSummary(...), $rows);
        foreach ($orders as $order) {
            $order->Status ??= $channel === 'PURCHASE' ? 'CONFIRMED' : 'PENDING';
            if ($channel === 'MARKETER') {
                $order->ItemCount = (int) $order->ItemCount;
                $order->details['group']['OperationalSellerName'] = $order->OperationalSellerName;
            }
        }
        return $this->json($paged ? ['orders' => $orders, 'total' => $total, 'pageSize' => 25] : $orders);
    }

    public function calculateCheckout(Request $request, CheckoutCalculation $calculator)
    {
        $preview = parent::calculateCheckout($request, $calculator);
        $names = [];
        foreach ($preview['orders'] as $index => $order) {
            if (isset($order['group']->OperationalSellerPartyID)) {
                // Decorate the response after the existing checkout has signed its calculation.
                $group = clone $order['group'];
                $group->OperationalSellerName = $this->operationalSellerName((int) $group->OperationalSellerPartyID, $names);
                $preview['orders'][$index]['group'] = $group;
            }
        }

        return $this->json($preview);
    }

    private function operationalSellerName(int $partyId, array &$names): ?string
    {
        if (!array_key_exists($partyId, $names)) {
            $party = DB::selectOne('EXEC dbo.sp_Crm_GetParty ?', [$partyId]);
            $names[$partyId] = ($party->TradeName ?? null) ?: ($party->OfficialName ?? null);
        }

        return $names[$partyId];
    }

    public function recentPurchases(Request $request)
    {
        $actor = $this->actor($request);
        $operator = $this->isMarketerCheckout($request);
        $channel = $this->checkoutChannel($request);
        $scope = $operator ? $this->validateOrderScope($request) : [];
        if ($operator) {
            $this->requireOrderScope($request, $actor, $scope);
        }

        $purchases = [];
        foreach ($this->confirmedOrders($actor, $channel) as $record) {
            $snapshot = self::orderSummary($record)->details;
            foreach ($snapshot['segments'] ?? [$snapshot] as $segment) {
                if ($operator && !$this->matchesOrderScope($segment, $scope)) {
                    continue;
                }
                foreach ($segment['lines'] ?? [] as $line) {
                    $key = $line['ProductID'].':'.$line['UnitID'];
                    if (!isset($purchases[$key])) {
                        $purchases[$key] = [
                            'orderId' => (string) $record->OrderID,
                            'productId' => (int) $line['ProductID'], 'unitId' => (int) $line['UnitID'],
                            'name' => $line['ProductName'], 'unitName' => $line['UnitName'],
                            'quantity' => (int) $line['Quantity'], 'brandName' => $segment['group']['BrandName'] ?? $record->BrandName,
                        ];
                        if (count($purchases) === 24) {
                            break 3;
                        }
                    }
                }
            }
        }

        return $this->json(array_values($purchases));
    }

    public function repeatOrder(Request $request, string $order)
    {
        $actor = $this->actor($request);
        $operator = $this->isMarketerCheckout($request);
        $channel = $this->checkoutChannel($request);
        $scope = $operator ? $this->validateOrderScope($request) : [];
        $selection = $request->validate([
            'product' => 'required_with:unit|integer|min:1|max:2147483647',
            'unit' => 'required_with:product|integer|min:1|max:2147483647',
        ]);
        $rows = match ($channel) {
            'MARKETER' => $this->marketerHistory($actor, ['orderIds' => [$order]])[1],
            'SHOP' => ($this->context($request)['managedCustomer']
                ? $this->galleryHistory($request, $actor, [$order])
                : $this->orderPage($request, $actor, 'SHOP', [$order]))['orders'],
            default => $this->confirmedOrders($actor, $channel),
        };
        $record = collect($rows)->first(
            fn ($row) => (string) $row->OrderID === $order
        );
        abort_unless($record, 404);
        $snapshot = $record->details ?? self::orderSummary($record)->details;
        $items = $snapshot['items'] ?? [];
        $brand = (int) ($snapshot['group']['BrandID'] ?? 0);
        if ($operator) {
            abort_unless(collect($snapshot['segments'] ?? [$snapshot])->contains(
                fn ($segment) => $this->matchesOrderScope($segment, $scope)
            ), 403, 'برند و مشتری سفارش باید با انتخاب فعلی یکسان باشند.');
        }
        if ($selection) {
            $items = array_values(array_filter($items, fn ($item) => (int) $item['productId'] === (int) $selection['product']
                && (int) $item['unitId'] === (int) $selection['unit']));
            abort_if(!$items, 404, 'این کالا و بسته‌بندی در اقلام خریداری‌شدهٔ سفارش پیدا نشد.');
        }
        abort_if(!$items || !$brand, 422, 'اقلام قابل تکرار برای این سفارش در دسترس نیستند.');

        $requiredBrand = empty($snapshot['segments']) ? $brand : null;
        return $this->checkoutOperation(function () use ($actor, $channel, $scope, $requiredBrand, $items) {
            [, $lines] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel=?, @RequiredBrand=?',
                [$actor, json_encode($items, JSON_THROW_ON_ERROR), $scope['party'] ?? null, $channel, $requiredBrand]
            );
            $draft = [];
            foreach ($lines as $line) {
                $key = $line->ProductID.':'.$line->UnitID;
                $quantity = ($draft[$key]['quantity'] ?? 0) + (int) $line->Quantity;
                abort_if($quantity > 2147483647, 422, 'تعداد یکی از اقلام از سقف مجاز بیشتر است.');
                $draft[$key] = [
                    'productId' => (int) $line->ProductID, 'unitId' => (int) $line->UnitID,
                    'quantity' => $quantity, 'name' => $line->ProductName,
                    ...($scope ? ['brandId' => (int) $line->BrandID] : []),
                    'units' => [['PackagingTypeID' => (int) $line->UnitID, 'Name' => $line->UnitName]],
                ];
            }

            return $this->json(array_values($draft));
        });
    }

    private function validateOrderScope(Request $request): array
    {
        return $request->validate([
            'brand' => 'required|integer|min:1|max:2147483647',
            'party' => 'required|integer|min:1|max:2147483647',
        ]);
    }

    private function matchesOrderScope(array $snapshot, array $scope): bool
    {
        return (int) $scope['brand'] === (int) ($snapshot['group']['BrandID'] ?? 0)
            && (int) $scope['party'] === (int) ($snapshot['group']['CustomerPartyID'] ?? 0);
    }

    private function confirmedOrders(int $actor, string $channel): array
    {
        if ($channel === 'MARKETER') {
            return $this->marketerHistory($actor)[1];
        }
        return DB::select('EXEC dbo.sp_GetCommerceConfirmedOrders ?,?,?', [$actor, 'CUSTOMER', $channel === 'SHOP' ? null : $channel]);
    }

    private function marketerHistory(int $actor, array $query = []): array
    {
        [$count, $orders] = DB::selectResultSets(
            'EXEC dbo.sp_GetCommerceConfirmedOrders ?,?,?,?,?,?,?,?,?,?',
            [$actor, 'MARKETER', 'MARKETER', $query['search'] ?? null, $query['from'] ?? null, $query['through'] ?? null,
                $query['page'] ?? 1, isset($query['page']) && !isset($query['orderIds']) ? 25 : 100,
                isset($query['orderIds']) ? json_encode($query['orderIds'], JSON_THROW_ON_ERROR) : null, $query['status'] ?? null]
        );
        return [(int) $count[0]->Total, $orders];
    }

    public function notifications(Request $request)
    {
        $rows = DB::select('EXEC dbo.sp_GetUserNotifications @UserID = ?', [$this->actor($request)]);

        return $this->json(array_map(fn ($row) => [
            'MessageID' => $row->MessageID, 'Subject' => $row->Subject, 'IsRead' => (bool) $row->IsRead,
        ], array_slice($rows, 0, 20)));
    }

    public function offers(Request $request, int $product)
    {
        $actor = $this->actor($request);
        abort_unless($product > 0 && $product <= 2147483647, 404);
        if ($this->isMarketerCheckout($request)) {
            $input = $request->validate([
                'brand' => 'required|integer|min:1|max:2147483647',
                'party' => 'required|integer|min:1|max:2147483647',
                'unit' => 'required|integer|min:1|max:2147483647',
            ]);
            $channel = $this->checkoutChannel($request);
            $this->requireOrderScope($request, $actor, $input);
            $this->checkoutOperation(fn () => DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel=?, @RequiredBrand=?, @RequiredProduct=?',
                [$actor, json_encode([['productId' => $product, 'unitId' => (int) $input['unit'], 'quantity' => 1]], JSON_THROW_ON_ERROR),
                    (int) $input['party'], $channel, (int) $input['brand'], $product],
            ));
        } else {
            $this->requireCustomerProductAccess($actor, $product);
        }

        $offers = $this->productOffers($product);
        unset($offers['price']);

        return $this->json($offers);
    }

    public function image(Request $request, int $product, int $file)
    {
        $this->requireImageAccess($request, $product);
        return parent::image($request, $product, $file);
    }

    public function productImages(Request $request, int $product)
    {
        $this->requireImageAccess($request, $product);
        if (! $this->isMarketerCheckout($request)) {
            $this->requireCustomerProductAccess($this->actor($request), $product);
        }
        $item = DB::selectOne('EXEC dbo.sp_GetCommerceProduct ?', [$product]);
        abort_unless($item && (int) $item->IsActive === 1, 404);
        $images = collect(DB::select('EXEC dbo.sp_GetCommerceProductFiles ?', [$product]))
            ->filter(fn ($file) => (int) $file->IsImage === 1)
            ->sortBy([['IsPrimary', 'desc'], ['SortOrder', 'asc'], ['FileID', 'asc']])
            ->map(fn ($file) => (int) $file->FileID)
            ->values()->all();

        return $this->json(['images' => $images]);
    }

    private function requireImageAccess(Request $request, int $product): void
    {
        $actor = $this->actor($request);
        abort_unless($product > 0 && $product <= 2147483647, 404);
        if ($this->isMarketerCheckout($request)) {
            $channel = $this->checkoutChannel($request);
            $scope = $request->validate([
                'brand' => 'required|integer|min:1|max:2147483647',
                'party' => ($channel === 'PURCHASE' ? 'required' : 'nullable').'|integer|min:1|max:2147483647',
            ]);
            abort_unless(DB::selectOne('EXEC dbo.sp_GetVisitorOperatorProduct ?,?,?,?,?', [
                $actor, $channel, $scope['brand'], $scope['party'] ?? null, $product,
            ]), 404);
        }
    }

    public function brandLogo(Request $request, int $brand, CrmPartyService $parties)
    {
        $context = $this->context($request);
        if ($context['mode'] === 'operator') {
            $brands = $this->checkoutChannel($request) === 'PURCHASE' ? $context['purchaseBrands'] : $context['brands'];
            abort_unless(in_array($brand, array_column($brands, 'BrandID'), true), 404);
        } else {
            $this->requireCustomerMode($request);
        }
        return parent::brandLogo($request, $brand, $parties);
    }

    public function bannerImage(Request $request, string $banner)
    {
        $this->requireCustomerMode($request);
        return parent::bannerImage($request, $banner);
    }

    protected function actor(Request $request): int
    {
        abort_if($this->context($request)['mode'] === 'blocked', 403, 'حساب شما ارتباط تجاری فعال و مجاز ندارد.');

        return (int) $request->user()->getAuthIdentifier();
    }

    protected function requireCheckoutMenu(int $actor, string $path): void
    {
        if ($path === 'commerce/checkout' && $this->hasManagedOrderAccess($actor)) {
            return;
        }

        parent::requireCheckoutMenu($actor, $path);
    }

    private function hasManagedOrderAccess(int $actor): bool
    {
        return collect(RequestPermissions::rows($actor))->contains('PermissionCode', 'VISITOR_MANAGED_ORDER');
    }

    private function galleryHistory(Request $request, int $actor, ?array $ids = null): array
    {
        $query = $request->validate([
            'search' => 'nullable|string|max:150',
            'from' => 'nullable|date_format:Y-m-d',
            'through' => 'nullable|date_format:Y-m-d',
            'status' => 'nullable|in:PENDING,APPROVED,REJECTED,CONFIRMED',
            'page' => 'sometimes|integer|between:1,1000000',
            'orderIds' => 'sometimes|list|max:100',
            'orderIds.*' => ['regex:/^[1-9][0-9]{0,18}$/D','distinct'],
        ]);
        $ids ??= $query['orderIds'] ?? null;
        $status = $query['status'] ?? null;
        return $this->checkoutOperation(function () use ($actor, $query, $ids, $status) {
            [$count, $rows] = DB::selectResultSets('EXEC dbo.sp_GetCommerceConfirmedOrders ?,?,?,?,?,?,?,?,?,?', [
                $actor, 'GALLERY', null, $query['search'] ?? null, $query['from'] ?? null, $query['through'] ?? null,
                $ids === null ? (int) ($query['page'] ?? 1) : 1, $ids === null ? 25 : 100,
                $ids === null ? null : json_encode($ids, JSON_THROW_ON_ERROR), $status === 'CONFIRMED' ? 'PENDING' : $status,
            ]);

            return ['orders' => array_map(self::orderSummary(...), $rows), 'total' => (int) $count[0]->Total, 'pageSize' => 25];
        });
    }

    protected function isMarketerCheckout(Request $request): bool
    {
        return $this->context($request)['mode'] === 'operator';
    }

    protected function checkoutChannel(Request $request): string
    {
        $context = $this->context($request);
        $operation = $request->validate(['operation' => 'sometimes|in:sales,purchase'])['operation']
            ?? ($context['brands'] ? 'sales' : ($context['purchaseBrands'] ? 'purchase' : 'sales'));
        if ($context['mode'] === 'customer') {
            abort_if($operation === 'purchase', 403);
            return 'SHOP';
        }

        abort_unless($operation === 'purchase' ? $context['purchaseBrands'] : $context['brands'], 403,
            'مجوز فعال برای عملیات انتخاب‌شده وجود ندارد.');
        return $operation === 'purchase' ? 'PURCHASE' : 'MARKETER';
    }

    protected function checkoutQuoteRules(): array
    {
        return ['requestId' => 'sometimes|required|uuid'];
    }

    protected function checkoutScopeRules(): array
    {
        return ['brand' => 'sometimes|required|integer|min:1|max:2147483647'];
    }

    private function requireCustomerMode(Request $request): void
    {
        abort_unless($this->context($request)['mode'] === 'customer', 403);
    }

    private function requireOrderScope(Request $request, int $actor, array $scope): void
    {
        $context = $this->context($request);
        if ($this->checkoutChannel($request) === 'PURCHASE') {
            abort_unless((int) $scope['party'] === $context['purchaseParty']['PartyID']
                && in_array((int) $scope['brand'], array_column($context['purchaseBrands'], 'BrandID'), true), 403);
            return;
        }
        abort_unless($this->findAuthorizedCustomer($actor, (int) $scope['brand'], (int) $scope['party']), 403,
            'این مشتری برای برند انتخاب‌شده در محدوده سفارش‌گیری شما نیست.');
    }

    private function findAuthorizedCustomer(int $actor, int $brand, int $party): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers ?,?,?,?,?', [
            $actor, $brand, $party, null, 1,
        ]);
    }

    private function context(Request $request): array
    {
        if ($request->attributes->has('visitorContext')) {
            return $request->attributes->get('visitorContext');
        }

        $user = $request->user();
        $actor = (int) $user->getAuthIdentifier();
        $context = [
            'account' => $actor, 'name' => $user->full_name ?: $user->UserName,
            'mode' => 'blocked', 'customer' => null, 'brands' => [], 'salesPartyId' => null,
            'purchaseBrands' => [], 'purchaseParty' => null, 'managedCustomer' => false,
        ];
        if ($user->canLogin()) {
            if ($user->CrmPartyID && !$user->CrmPersonID) {
                $party = DB::selectOne('EXEC dbo.sp_Crm_GetParty ?', [(int) $user->CrmPartyID]);
                if ($party && $party->IsActive && !$party->CooperationEndedAt
                    && in_array($party->CommercialRole, [null, 'CUSTOMER'], true)) {
                    $context['mode'] = 'customer';
                    $context['customer'] = ['PartyID' => (int) $party->PartyID, 'DisplayName' => $party->TradeName ?: $party->OfficialName];
                }
            } elseif ($user->CrmPersonID && !$user->CrmPartyID) {
                $context = $this->relatedPersonContext($actor, $context);
            }
        }

        $request->attributes->set('visitorContext', $context);

        return $context;
    }

    private function relatedPersonContext(int $actor, array $context): array
    {
        $managedAccess = $this->hasManagedOrderAccess($actor);
        if ($managedAccess) {
            $gallery = DB::selectOne('EXEC dbo.sp_GetCommerceConfirmedOrders ?,?', [$actor, 'IDENTITY']);
            if ($gallery) {
                $context['mode'] = 'customer';
                $context['managedCustomer'] = true;
                $context['customer'] = ['PartyID' => (int) $gallery->PartyID, 'DisplayName' => $gallery->TradeName ?: $gallery->OfficialName];
                return $context;
            }
        }
        if ($managedAccess || in_array('commerce/checkout', CommerceMenuAccess::paths($actor), true)) {
            [$brands, $purchaseBrands, $roles] = array_pad(
                DB::selectResultSets('EXEC dbo.sp_GetVisitorOperatorScope ?', [$actor]), 3, [],
            );
            if ($brands || $purchaseBrands) {
                $context['mode'] = 'operator';
                $context['brands'] = array_map(fn ($brand) => [
                    'BrandID' => (int) $brand->BrandID, 'Name' => $brand->BrandName,
                ], $brands);
                $context['salesPartyId'] = isset($brands[0]) ? (int) $brands[0]->SellerPartyID : null;
                $context['salesPartyName'] = $brands[0]->SellerName ?? null;
                $context['operatorRoles'] = $roles;
                $context['purchaseBrands'] = array_map(fn ($brand) => [
                    'BrandID' => (int) $brand->BrandID, 'Name' => $brand->BrandName,
                    'LogoUrl' => route('visitor.logo', ['brand' => (int) $brand->BrandID, 'operation' => 'purchase'], false),
                ], $purchaseBrands);
                if ($purchaseBrands) {
                    $context['purchaseParty'] = [
                        'PartyID' => (int) $purchaseBrands[0]->BuyerPartyID, 'DisplayName' => $purchaseBrands[0]->BuyerName,
                    ];
                }
            }
        }
        return $context;
    }

    private function shell(array $boot)
    {
        return response()->view('visitor', ['boot' => $boot])->header('Cache-Control', 'private, no-store');
    }

    private function json(array $data)
    {
        return response()->json($data)->header('Cache-Control', 'private, no-store');
    }
}
