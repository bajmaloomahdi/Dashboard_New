<?php

namespace App\Http\Controllers\Commerce;

use App\Services\AttachmentDownload;
use App\Services\Commerce\CheckoutCalculation;

use App\Services\Crm\CrmPartyService;
use App\Services\Crm\Support\CrmBrandLogo;
use Illuminate\Database\QueryException;
use Illuminate\Contracts\Encryption\DecryptException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Crypt;
use Illuminate\Support\Facades\File;
use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Str;
use Illuminate\Validation\ValidationException;
use Inertia\Inertia;

class ShopController
{
    private const BANNER_DIRECTORY = 'shop/banners';
    private const BANNER_NAME = '[0-9]{16}-[a-f0-9]{32}\.(?:jpg|png|webp)';

    public function page(Request $request)
    {
        return Inertia::render('Shop/Catalog', [
            'shopAccount' => $this->actor($request),
            'shopBanners' => $this->banners(),
            'showAllProducts' => $request->query('view') === 'products',
        ]);
    }

    public function checkout(Request $request)
    {
        return Inertia::render('Shop/Checkout', ['shopAccount' => $this->actor($request)]);
    }

    public function checkoutGroups(Request $request)
    {
        $actor = $this->actor($request);
        $data = $request->validate($this->checkoutRules());

        return $this->checkoutOperation(function () use ($actor, $data) {
            [$groups, $lines] = DB::selectResultSets('EXEC dbo.sp_GetCommerceCheckoutGroups ?,?', [
                $actor, $this->checkoutJson($data['items']),
            ]);

            return compact('groups', 'lines');
        });
    }

    public function calculateCheckout(Request $request, CheckoutCalculation $calculator)
    {
        $actor = $this->actor($request);
        $marketer = $request->routeIs('commerce.checkout.*');
        if ($marketer) $this->requireCheckoutMenu($actor, 'commerce/checkout');
        $data = $request->validate($this->checkoutRules() + [
            'payment' => 'required|in:CASH,NON_CASH', 'notes' => 'nullable|string|max:1000',
            ...($marketer ? ['party' => 'required|integer|min:1'] : []),
        ]);
        $data['channel'] = $marketer ? 'MARKETER' : 'SHOP';
        return $this->checkoutOperation(fn () => $this->checkoutPreview($calculator, $actor, $data));
    }

    public function confirmCheckout(Request $request, CheckoutCalculation $calculator)
    {
        $actor = $this->actor($request);
        $marketer = $request->routeIs('commerce.checkout.*');
        if ($marketer) $this->requireCheckoutMenu($actor, 'commerce/checkout');
        $data = $request->validate($this->checkoutRules() + [
            'payment' => 'required|in:CASH,NON_CASH', 'notes' => 'nullable|string|max:1000',
            'quote' => 'required|string|max:4096', 'requestId' => 'required|uuid',
            ...($marketer ? ['party' => 'required|integer|min:1'] : []),
        ]);
        $data['channel'] = $marketer ? 'MARKETER' : 'SHOP';
        $inputHash = $this->checkoutHash($data);
        try {
            $quote = json_decode(Crypt::decryptString($data['quote']), true, 512, JSON_THROW_ON_ERROR);
        } catch (DecryptException | \JsonException) {
            abort(422, 'محاسبه سفارش معتبر نیست. دوباره محاسبه کنید.');
        }
        abort_unless(($quote['actor'] ?? null) === $actor && ($quote['input'] ?? null) === $inputHash
            && ($quote['requestId'] ?? null) === $data['requestId'], 422,
            'سبد خرید تغییر کرده است. دوباره محاسبه کنید.');

        return $this->checkoutOperation(fn () => DB::transaction(function () use ($actor, $data, $quote, $calculator, $inputHash) {
            $existing = DB::select('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$actor, $data['requestId']]);
            if ($existing) {
                abort_unless(hash_equals($existing[0]->InputHash, $inputHash), 409, 'این شناسه قبلاً برای سفارش دیگری استفاده شده است.');
                return ['orders' => $existing];
            }
            abort_if(($quote['expires'] ?? 0) < time(), 409, 'زمان تأیید محاسبه گذشته است. دوباره محاسبه کنید.');
            $orders = $calculator->calculate($actor, $data['items'], $data['payment'], isset($data['party']) ? (int) $data['party'] : null, $data['channel']);
            abort_unless($this->checkoutComplete($orders), 409, 'قیمت معتبر برای همه اقلام موجود نیست.');
            abort_unless(hash_equals((string) ($quote['result'] ?? ''), hash('sha256', $this->checkoutJson($orders))), 409,
                'نتیجه سفارش تغییر کرده است. دوباره محاسبه کنید.');
            return ['orders' => DB::select('EXEC dbo.sp_SaveCommerceCheckout ?,?,?,?,?,?,?,?', [
                $actor, $data['requestId'], $inputHash, $data['channel'], $orders[0]['group']->CustomerPartyID,
                $data['payment'], $data['notes'] ?? null, $this->checkoutJson($orders),
            ])];
        }, 3));
    }

    public function orders(Request $request)
    {
        $actor = $this->actor($request);
        $orders = DB::select('EXEC dbo.sp_GetCommerceConfirmedOrders ?,?', [$actor, 'CUSTOMER']);

        return Inertia::render('Shop/Orders', ['shopAccount' => $actor, 'orders' => array_map(self::orderSummary(...), $orders)]);
    }

    public function marketerCheckout(Request $request)
    {
        $this->requireCheckoutMenu($this->actor($request), 'commerce/checkout');

        return Inertia::render('Commerce/MarketerCheckout', ['orderDate' => now('Asia/Tehran')->toDateString()]);
    }

    public function marketerCheckoutOptions(Request $request)
    {
        $actor = $this->actor($request);
        $this->requireCheckoutMenu($actor, 'commerce/checkout');
        $data = $request->validate([
            'brand' => 'nullable|integer|min:1|max:2147483647',
            'customerSearch' => 'nullable|string|max:150',
            'productSearch' => 'nullable|string|max:150',
        ]);

        return $this->checkoutOperation(function () use ($actor, $data) {
            [$brands, $customers, $products, $units] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceMarketerCheckoutOptions ?,?,?,?',
                [$actor, $data['brand'] ?? null, $data['customerSearch'] ?? null, $data['productSearch'] ?? null]
            );
            $units = collect($units)->groupBy('ProductID');
            foreach ($products as $product) {
                $product->units = $units->get($product->ProductID, collect())->values();
            }

            return response()->json(compact('brands', 'customers', 'products'))->header('Cache-Control', 'no-store');
        });
    }

    public function receivedOrders(Request $request)
    {
        $actor = $this->actor($request);
        $this->requireCheckoutMenu($actor, 'commerce/received-orders');
        $orders = DB::select('EXEC dbo.sp_GetCommerceConfirmedOrders ?,?', [$actor, 'SUPPLIER']);

        return Inertia::render('Commerce/ReceivedOrders', ['orders' => array_map(self::orderSummary(...), $orders)]);
    }

    public static function orderSummary(object $order): object
    {
        $order->details = json_decode($order->PricingSnapshot, true, 512, JSON_THROW_ON_ERROR);
        unset($order->PricingSnapshot);

        return $order;
    }

    private function checkoutPreview(CheckoutCalculation $calculator, int $actor, array $data): array
    {
        $orders = $calculator->calculate($actor, $data['items'], $data['payment'], isset($data['party']) ? (int) $data['party'] : null, $data['channel']);
        $requestId = (string) Str::uuid();
        $quote = $this->checkoutComplete($orders) ? Crypt::encryptString($this->checkoutJson([
            'actor' => $actor, 'requestId' => $requestId, 'input' => $this->checkoutHash($data), 'expires' => time() + 900,
            'result' => hash('sha256', $this->checkoutJson($orders)),
        ])) : null;
        return compact('orders', 'quote', 'requestId');
    }

    private function requireCheckoutMenu(int $actor, string $path): void
    {
        abort_unless(in_array($path, $this->menuPaths($actor), true), 403);
    }

    private function checkoutComplete(array $orders): bool
    {
        return $orders !== [] && !in_array(false, array_column($orders, 'complete'), true);
    }

    private function checkoutHash(array $data): string
    {
        $items = array_map(fn ($line) => [
            'productId' => (int) $line['productId'], 'unitId' => (int) $line['unitId'], 'quantity' => (int) $line['quantity'],
        ], $data['items']);
        return hash('sha256', $this->checkoutJson([$items, $data['payment'], $data['notes'] ?? null, $data['channel'], (int) ($data['party'] ?? 0)]));
    }

    private function checkoutJson(array $data): string
    {
        return json_encode($data, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE);
    }

    private function checkoutRules(): array
    {
        return [
            'items' => 'required|list|min:1|max:500',
            'items.*' => 'required|array:productId,unitId,quantity',
            'items.*.productId' => 'required|integer|min:1|max:2147483647',
            'items.*.unitId' => 'required|integer|min:1|max:2147483647',
            'items.*.quantity' => 'required|integer|min:1|max:2147483647',
        ];
    }

    private function checkoutOperation(callable $operation): mixed
    {
        try {
            return $operation();
        } catch (QueryException $error) {
            match ((int) ($error->errorInfo[1] ?? 0)) {
                51330 => abort(403, 'برای سفارش، حساب کاربری باید به یک طرف‌حساب فعال متصل باشد.'),
                51331 => abort(422, 'کالا، بسته‌بندی، برند یا تأمین‌کننده یکی از اقلام معتبر نیست.'),
                51332 => abort(409, 'برای یکی از برندهای سبد، بیش از یک تأمین‌کننده ثبت شده است.'),
                51334 => abort(409, 'این شناسه قبلاً برای سفارش دیگری استفاده شده است.'),
                51335 => abort(403, 'این برند یا تأمین‌کننده در محدوده ثبت سفارش شما نیست.'),
                51295 => abort(422, preg_replace('/^.*\[SQL Server\]/s', '', $error->errorInfo[2] ?? '') ?: 'حداقل خرید رعایت نشده است.'),
                default => throw $error,
            };
        }

    }

    public function manageBanners(Request $request)
    {
        $this->authorizeBannerManagement($request);

        return Inertia::render('Commerce/ShopBanners', ['banners' => $this->banners()]);
    }

    public function addBanner(Request $request)
    {
        $this->authorizeBannerManagement($request);
        $imageRules = ['image', 'mimes:jpg,jpeg,png,webp', 'max:2048', 'dimensions:max_width=6000,max_height=6000'];
        $data = $request->validate([
            'image' => ['required_without:images', 'prohibits:images', ...$imageRules],
            'images' => ['required_without:image', 'list', 'min:1', 'max:10'],
            'images.*' => ['required', ...$imageRules],
            'placement' => ['sometimes', 'required', 'in:home,catalog'],
        ]);
        $images = $data['images'] ?? [$data['image']];
        $placement = $data['placement'] ?? 'home';
        $destination = $this->bannerDestination($request);
        $disk = Storage::disk('local');
        $timestamp = (int) (microtime(true) * 1_000_000);
        $staged = [];
        $complete = false;
        try {
            foreach ($images as $index => $image) {
                $extension = match ($image->getMimeType()) {
                    'image/jpeg' => 'jpg',
                    'image/png' => 'png',
                    'image/webp' => 'webp',
                };
                $name = sprintf('%016d', $timestamp - $index).'-'.bin2hex(random_bytes(16)).'.'.$extension;
                $staged[] = $path = self::BANNER_DIRECTORY.'/'.$name;
                abort_unless($disk->putFileAs(self::BANNER_DIRECTORY, $image, $name.'.pending'), 500);
                if ($destination !== null) {
                    File::replace($disk->path($path.'.link'), $destination);
                }
                if ($placement === 'catalog') {
                    File::replace($disk->path($path.'.placement'), $placement);
                }
            }
            $this->withBannerLock(function () use ($disk, $staged) {
                foreach ($staged as $path) {
                    abort_unless($disk->move($path.'.pending', $path), 500);
                }
            });
            $complete = true;
        } finally {
            if (!$complete) {
                foreach ($staged as $path) {
                    $disk->delete([$path.'.pending', $path.'.link', $path.'.placement', $path]);
                }
            }
        }

        return response()->json(['banners' => $this->banners()], 201);
    }

    public function removeBanner(Request $request, string $banner)
    {
        $this->authorizeBannerManagement($request);
        $path = $this->bannerPath($banner);
        $this->withBannerLock(function () use ($path) {
            $disk = Storage::disk('local');
            abort_if($disk->exists($path) && !$disk->delete($path), 500);
            abort_if($disk->exists($path.'.link') && !$disk->delete($path.'.link'), 500);
            abort_if($disk->exists($path.'.order') && !$disk->delete($path.'.order'), 500);
            abort_if($disk->exists($path.'.placement') && !$disk->delete($path.'.placement'), 500);
        });

        return ['banners' => $this->banners()];
    }

    public function updateBannerLink(Request $request, string $banner)
    {
        $this->authorizeBannerManagement($request);
        $path = $this->bannerPath($banner);
        $destination = $this->bannerDestination($request);
        $this->withBannerLock(function () use ($path, $destination) {
            $disk = Storage::disk('local');
            abort_unless($disk->exists($path), 404);
            File::replace($disk->path($path.'.link'), $destination ?? '');
        });

        return ['banners' => $this->banners()];
    }

    public function updateBannerOrder(Request $request, string $banner)
    {
        $this->authorizeBannerManagement($request);
        $path = $this->bannerPath($banner);
        $order = $request->validate(['order' => ['present', 'nullable', 'integer', 'between:1,999999']])['order'];
        $this->withBannerLock(function () use ($path, $order) {
            $disk = Storage::disk('local');
            abort_unless($disk->exists($path), 404);
            File::replace($disk->path($path.'.order'), (string) $order);
        });

        return ['banners' => $this->banners()];
    }

    private function bannerDestination(Request $request): ?string
    {
        $destination = $request->validate(['destination' => ['nullable', 'string', 'max:2048']])['destination'] ?? null;
        if ($destination === null || $destination === '') {
            return null;
        }

        $validPath = str_starts_with($destination, '/') && !str_starts_with($destination, '//');
        $validHttps = str_starts_with(strtolower($destination), 'https://')
            && filter_var($destination, FILTER_VALIDATE_URL)
            && parse_url($destination, PHP_URL_USER) === null;
        if ((!$validPath && !$validHttps) || preg_match('/[\x00-\x20\x7f]/', $destination) || str_contains($destination, '\\')) {
            throw ValidationException::withMessages(['destination' => 'لینک باید مسیر داخلی مثل /shop یا آدرس کامل https باشد.']);
        }

        return $destination;
    }

    private function withBannerLock(callable $change): void
    {
        $directory = Storage::disk('local')->path(self::BANNER_DIRECTORY);
        File::ensureDirectoryExists($directory);
        $lock = fopen($directory.'/.lock', 'c');
        abort_if($lock === false, 500);
        try {
            abort_unless(flock($lock, LOCK_EX), 500);
            $change();
        } finally {
            fclose($lock);
        }
    }

    public function bannerImage(Request $request, string $banner)
    {
        $this->actor($request);
        $mime = match (pathinfo($banner, PATHINFO_EXTENSION)) {
            'jpg' => 'image/jpeg',
            'png' => 'image/png',
            'webp' => 'image/webp',
            default => abort(404),
        };

        return AttachmentDownload::open('local', $this->bannerPath($banner), null, [
            'Content-Type' => $mime, 'X-Content-Type-Options' => 'nosniff', 'Cache-Control' => 'private, no-cache',
        ]);
    }

    private function banners(): array
    {
        $disk = Storage::disk('local');

        return collect($disk->files(self::BANNER_DIRECTORY))
            ->map(fn ($path) => basename($path))
            ->filter(fn ($name) => preg_match('/\A'.self::BANNER_NAME.'\z/', $name))
            ->map(fn ($name) => [
                'id' => $name,
                'url' => route('shop.banner-image', $name, false),
                'destination' => $disk->get(self::BANNER_DIRECTORY.'/'.$name.'.link') ?: null,
                'order' => (int) $disk->get(self::BANNER_DIRECTORY.'/'.$name.'.order') ?: null,
                'placement' => $disk->get(self::BANNER_DIRECTORY.'/'.$name.'.placement') === 'catalog' ? 'catalog' : 'home',
            ])
            ->sort(fn ($a, $b) => (($a['order'] ?? PHP_INT_MAX) <=> ($b['order'] ?? PHP_INT_MAX)) ?: strcmp($b['id'], $a['id']))
            ->values()->all();
    }

    private function bannerPath(string $name): string
    {
        abort_unless(preg_match('/\A'.self::BANNER_NAME.'\z/', $name), 404);

        return self::BANNER_DIRECTORY.'/'.$name;
    }

    private function authorizeBannerManagement(Request $request): void
    {
        $menus = $this->menuPaths((int) $request->user()->getAuthIdentifier());
        abort_unless(in_array('commerce/shop-banners', $menus, true)
            && in_array('commerce/products', $menus, true)
            && in_array('users', $menus, true), 403);
    }

    public function catalog(Request $request): array
    {
        $this->actor($request);
        $data = $request->validate([
            'search' => 'nullable|string|max:150', 'page' => 'sometimes|integer|between:1,1000000',
            'brands' => 'sometimes|list|max:100', 'brands.*' => 'integer|min:1|distinct',
            'categories' => 'sometimes|list|max:100', 'categories.*' => 'integer|min:1|distinct',
            'direction' => 'sometimes|in:asc,desc',
            'section' => 'sometimes|in:featured,recent', 'size' => 'sometimes|integer|between:1,24',
        ]);
        [$count, $items, $units, $brands, $categories] = DB::selectResultSets('EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?', [
            $data['search'] ?? null, json_encode($data['brands'] ?? [], JSON_THROW_ON_ERROR),
            json_encode($data['categories'] ?? [], JSON_THROW_ON_ERROR), $data['page'] ?? 1, $data['size'] ?? 24,
            (int) (($data['direction'] ?? 'asc') === 'desc'),
            isset($data['section']) ? strtoupper($data['section']) : null,
        ]);
        $units = collect($units)->groupBy('ProductID');
        foreach ($items as $item) {
            $item->units = $units->get($item->ProductID, collect())->values();
        }

        $logos = collect(DB::select('EXEC dbo.sp_Crm_GetBrands @SearchText=?, @IsActive=?', [null, 1]))->keyBy('BrandID');
        foreach ($brands as $brand) {
            $logo = $logos->get($brand->BrandID);
            $brand->LogoUrl = !empty($logo->LogoPath) ? route('shop.brand-logo', $brand->BrandID, false) : null;
        }

        return ['items' => $items, 'total' => (int) $count[0]->Total, 'brands' => $brands, 'categories' => $categories];
    }

    public function creationDates(Request $request): array
    {
        $this->actor($request);
        $input = $request->validate(['products' => 'required|list|max:24', 'products.*' => 'required|integer|min:1|distinct']);
        $dates = [];
        foreach ($input['products'] as $id) {
            $product = DB::selectOne('EXEC dbo.sp_GetCommerceProduct ?', [$id]);
            if ($product && (int) $product->IsActive === 1) {
                $dates[$id] = $product->CreatedAt;
            }
        }

        return ['dates' => $dates];
    }

    public function product(Request $request, int $product)
    {
        $actor = $this->actor($request);
        [$items, $units] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$product]);
        $row = $items[0] ?? null;
        abort_unless($row && (int) $row->IsActive === 1, 404);
        [$price, $gifts, $discounts] = array_pad(
            DB::selectResultSets('EXEC dbo.sp_GetCommerceShopProductOffers ?', [$product]),
            3, [],
        );
        abort_unless($price, 404);
        $offer = function ($rule): array {
            return array_replace((array) $rule, [
                'Tiers' => json_decode($rule->Tiers, true, 512, JSON_THROW_ON_ERROR),
                'RestrictedCustomer' => (int) $rule->RestrictedCustomer === 1,
            ]);
        };
        [$types] = DB::selectResultSets('EXEC dbo.sp_GetPackagingTypes');
        $orderableTypes = collect($types)->filter(fn ($type) => (int) $type->IsActive === 1)->pluck('PackagingTypeID');
        $images = collect(DB::select('EXEC dbo.sp_GetCommerceProductFiles ?', [$product]))
            ->filter(fn ($file) => (int) $file->IsImage === 1)
            ->sortBy([['IsPrimary', 'desc'], ['SortOrder', 'asc'], ['FileID', 'asc']])
            ->pluck('FileID')->values();

        return Inertia::render('Shop/Product', [
            'shopAccount' => $actor,
            'gifts' => array_map($offer, $gifts),
            'discounts' => array_map($offer, $discounts),
            'product' => [
                'ProductID' => $product, 'Name' => $row->Name, 'ProductCode' => $row->ProductCode,
                'Description' => $row->Description, 'Barcode' => $row->Barcode, 'ImageID' => $images->first(),
                'BaseSaleAmount' => $price[0]->BaseSaleAmount,
                'units' => collect($units)->filter(fn ($unit) => (int) $unit->CanOrder === 1 && $orderableTypes->contains($unit->PackagingTypeID))->values(),
                'images' => $images,
            ],
        ]);
    }

    public function image(Request $request, int $product, int $file)
    {
        $this->actor($request);
        $row = DB::selectOne('EXEC dbo.sp_GetCommerceProductFiles ?,?', [$product, $file]);
        abort_unless($row && (int) $row->IsImage === 1, 404);
        $item = DB::selectOne('EXEC dbo.sp_GetCommerceProduct ?', [$product]);
        abort_unless($item && (int) $item->IsActive === 1, 404);

        return AttachmentDownload::open('local', $row->StorageKey, null, [
            'Content-Type' => $row->MimeType, 'X-Content-Type-Options' => 'nosniff', 'Cache-Control' => 'private, no-cache',
        ]);
    }

    public function brandLogo(Request $request, int $brand, CrmPartyService $parties)
    {
        $this->actor($request);
        $file = $parties->getBrandLogoFile($brand);
        abort_unless($file, 404);

        return Storage::disk(CrmBrandLogo::DISK)->response($file['path'], null, [
            'Content-Type' => $file['mime'], 'X-Content-Type-Options' => 'nosniff',
            'Content-Security-Policy' => "default-src 'none'", 'Cache-Control' => 'private, no-cache',
        ]);
    }

    private function actor(Request $request): int
    {
        $actor = (int) $request->user()->getAuthIdentifier();
        abort_unless(in_array('commerce/products', $this->menuPaths($actor), true), 403);

        return $actor;
    }

    private function menuPaths(int $actor): array
    {
        return array_map(
            fn ($menu) => trim((string) ($menu->Url ?? ''), '/'),
            DB::select('EXEC dbo.sp_GetUserMenus @UserID=?', [$actor]),
        );
    }
}
