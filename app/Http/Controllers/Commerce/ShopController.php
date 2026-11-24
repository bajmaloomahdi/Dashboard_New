<?php

namespace App\Http\Controllers\Commerce;

use App\Services\Crm\CrmPartyService;
use App\Services\Crm\Support\CrmBrandLogo;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Inertia\Inertia;

class ShopController
{
    public function page(Request $request)
    {
        return Inertia::render('Shop/Catalog', ['shopAccount' => $this->actor($request)]);
    }

    public function catalog(Request $request): array
    {
        $this->actor($request);
        $data = $request->validate([
            'search' => 'nullable|string|max:150', 'page' => 'sometimes|integer|between:1,1000000',
            'brands' => 'sometimes|list|max:100', 'brands.*' => 'integer|min:1|distinct',
            'categories' => 'sometimes|list|max:100', 'categories.*' => 'integer|min:1|distinct',
            'direction' => 'sometimes|in:asc,desc',
        ]);
        [$count, $items, $units, $brands, $categories] = DB::selectResultSets('EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?', [
            $data['search'] ?? null, json_encode($data['brands'] ?? [], JSON_THROW_ON_ERROR),
            json_encode($data['categories'] ?? [], JSON_THROW_ON_ERROR), $data['page'] ?? 1, 24,
            (int) (($data['direction'] ?? 'asc') === 'desc'),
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
        [$types] = DB::selectResultSets('EXEC dbo.sp_GetPackagingTypes');
        $orderableTypes = collect($types)->filter(fn ($type) => (int) $type->IsActive === 1)->pluck('PackagingTypeID');
        $images = collect(DB::select('EXEC dbo.sp_GetCommerceProductFiles ?', [$product]))
            ->filter(fn ($file) => (int) $file->IsImage === 1)
            ->sortBy([['IsPrimary', 'desc'], ['SortOrder', 'asc'], ['FileID', 'asc']])
            ->pluck('FileID')->values();

        return Inertia::render('Shop/Product', [
            'shopAccount' => $actor,
            'product' => [
                'ProductID' => $product, 'Name' => $row->Name, 'ProductCode' => $row->ProductCode,
                'Description' => $row->Description, 'Barcode' => $row->Barcode, 'ImageID' => $images->first(),
                'units' => collect($units)->filter(fn ($unit) => (int) $unit->CanOrder === 1 && $orderableTypes->contains($unit->PackagingTypeID))->values(),
                'images' => $images,
            ],
        ]);
    }

    public function image(Request $request, int $product, int $file)
    {
        $this->actor($request);
        $row = DB::selectOne('EXEC dbo.sp_GetCommerceProductFiles ?,?', [$product, $file]);
        abort_unless($row && (int) $row->IsImage === 1 && Storage::disk('local')->exists($row->StorageKey), 404);
        $item = DB::selectOne('EXEC dbo.sp_GetCommerceProduct ?', [$product]);
        abort_unless($item && (int) $item->IsActive === 1, 404);

        return Storage::disk('local')->response($row->StorageKey, null, [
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
        $menus = DB::select('EXEC dbo.sp_GetUserMenus @UserID=?', [$actor]);
        abort_unless(collect($menus)->contains(fn ($menu) => trim((string) ($menu->Url ?? ''), '/') === 'commerce/products'), 403);

        return $actor;
    }
}
