<?php

namespace App\Http\Controllers\Commerce;

use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use App\Services\AttachmentBatch;
use App\Services\AttachmentDownload;
use App\Services\Commerce\ProductAccess;
use Illuminate\Validation\ValidationException;
use Inertia\Inertia;

class ProductController
{
    public function page(Request $request)
    {
        $this->actor($request);
        $user = $request->user();
        return Inertia::render('Commerce/Products', ['access' => [
            'create' => ProductAccess::hasGrant($user, ProductAccess::CREATE),
            'edit' => ProductAccess::hasGrant($user, ProductAccess::EDIT),
            'deleteFile' => ProductAccess::hasGrant($user, ProductAccess::DELETE_FILE),
            'manageShop' => ProductAccess::hasGrant($user, ProductAccess::MANAGE_SHOP),
            'resolveBrand' => ProductAccess::hasGrant($user, 'CRM_MANAGE_PARTIES'),
        ]]);
    }

    public function index(Request $request)
    {
        $actor = $this->actor($request);
        $input = $request->validate([
            'search' => 'nullable|string|max:200',
            'party' => 'nullable|integer|min:1', 'brand' => 'nullable|integer|min:1',
            'category' => 'nullable|integer|min:1', 'active' => 'nullable|boolean',
            'page' => 'required|integer|min:1', 'size' => 'required|integer|between:10,100',
            'sort' => 'required|in:name,code,supplier,brand,category,active', 'descending' => 'required|boolean',
            'filters' => 'sometimes|array:code,name,party,brand,category,active,orderability',
            'filters.code' => 'nullable|string|max:200', 'filters.name' => 'nullable|string|max:200',
            'filters.party' => 'sometimes|list|max:100', 'filters.party.*' => 'integer|min:1|distinct',
            'filters.brand' => 'sometimes|list|max:100', 'filters.brand.*' => 'integer|min:1|distinct',
            'filters.category' => 'sometimes|list|max:100', 'filters.category.*' => 'integer|min:1|distinct',
            'filters.active' => 'sometimes|list|max:2', 'filters.active.*' => 'integer|in:0,1|distinct',
            'filters.orderability' => 'sometimes|list|max:8',
            'filters.orderability.*' => 'string|distinct|in:READY,LEGACY_RELATIONSHIP,INVALID_RELATIONSHIP,PRODUCT_INACTIVE,BRAND_INACTIVE,SUPPLIER_INACTIVE,PACKAGING_MISSING,BASE_PRICE_MISSING',
        ]);
        $sets = $this->write(fn () => DB::selectResultSets('EXEC dbo.sp_GetCommerceProducts ?,?,?,?,?,?,?,?,?,?,?', [
            $input['search'] ?? null, $input['party'] ?? null, $input['brand'] ?? null,
            $input['category'] ?? null, $input['active'] ?? null, $input['page'], $input['size'],
            $input['sort'], (int) $input['descending'],
            isset($input['filters']) ? json_encode($input['filters'], JSON_THROW_ON_ERROR) : null, $actor,
        ]));
        return ['total' => (int) $sets[0][0]->Total, 'items' => $sets[1]];
    }

    public function lookups(Request $request)
    {
        $actor = $this->actor($request);
        $input = $request->validate([
            'search' => 'nullable|string|max:150', 'party' => 'nullable|integer|min:1',
            'partyBrand' => 'nullable|integer|min:1',
            'suppliersOnly' => 'sometimes|boolean',
            'includeCategoryPolicy' => 'sometimes|boolean',
        ]);
        if (!empty($input['suppliersOnly'])) {
            $search = trim($input['search'] ?? '');
            return ['parties' => $this->write(fn () => DB::select(
                'EXEC dbo.sp_GetCommerceProductLookups @Search=?, @Actor=?, @SuppliersOnly=1, @PartySize=?',
                [$search !== '' ? $search : null, $actor, $search === '' ? 5 : 50]
            ))];
        }
        $includePolicy = !empty($input['includeCategoryPolicy']);
        $command = 'EXEC dbo.sp_GetCommerceProductLookups ?,?,?,?';
        if ($includePolicy) {
            $command = 'EXEC dbo.sp_GetCommerceProductLookups @Search=?, @Party=?, @PartyBrand=?, @Actor=?, @IncludeCategoryPolicy=1';
        }
        $sets = $this->write(fn () => DB::selectResultSets($command, [
            $input['search'] ?? null, $input['party'] ?? null, $input['partyBrand'] ?? null, $actor,
        ]));
        [$parties, $brands, $categories, $filterBrands] = $sets;
        if ($categories !== []) {
            $paths = collect(DB::select('EXEC dbo.sp_Crm_GetProductCategories @SearchText = ?, @IsActive = ?', [null, 1]))
                ->pluck('Path', 'ProductCategoryID');
            foreach ($categories as $category) {
                $category->label = $paths->get($category->value) ?? $category->label;
            }
        }
        $result = compact('parties', 'brands', 'categories', 'filterBrands');
        if ($includePolicy) {
            $result['requiresCategory'] = (bool) $sets[4][0]->RequiresCategory;
        }
        return $result;
    }

    public function templates(Request $request)
    {
        $this->actor($request);
        $templates = [];
        foreach (DB::select('EXEC dbo.sp_GetPackagingTemplates') as $row) {
            if ((int) $row->IsActive === 1) {
                $templates[] = [
                    'id' => $row->TemplateID, 'name' => $row->Name,
                    'levels' => array_reverse(json_decode($row->Levels, true, flags: JSON_THROW_ON_ERROR)),
                ];
            }
        }
        return ['templates' => $templates];
    }

    public function show(Request $request, int $product)
    {
        $actor = $this->actor($request);
        return $this->details($product, $actor);
    }

    private function details(int $product, int $actor): array
    {
        [$products, $levels, $orderability] = $this->write(fn () => DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?,?', [$product, $actor]));
        abort_if($products === [], 404);
        $files = array_map(static function ($file) {
            unset($file->StorageKey);
            return $file;
        }, DB::select('EXEC dbo.sp_GetCommerceProductFiles ?', [$product]));
        $visibility = DB::selectOne('EXEC dbo.sp_GetCommerceProductShopVisibility ?', [$product]);
        return ['product' => $products[0], 'orderability' => $orderability[0] ?? null, 'levels' => $levels, 'files' => $files, 'shopVisibility' => [
            'featured' => (bool) $visibility?->ShowInShopFeatured,
            'recent' => (bool) $visibility?->ShowInShopRecent,
        ]];
    }

    public function shopVisibility(Request $request, int $product)
    {
        $actor = $this->actor($request, ProductAccess::MANAGE_SHOP);
        $values = $request->validate([
            'featured' => 'required|boolean', 'recent' => 'required|boolean',
            'expectedFeatured' => 'required|boolean', 'expectedRecent' => 'required|boolean',
        ]);
        $result = $this->write(fn () => DB::selectOne('EXEC dbo.sp_SetCommerceProductShopVisibility ?,?,?,?,?,?', [
            $product, (int) $values['featured'], (int) $values['recent'],
            (int) $values['expectedFeatured'], (int) $values['expectedRecent'], $actor,
        ]));
        abort_unless((int) $result->Applied === 1, 409, 'تنظیمات نمایش تغییر کرده‌اند. صفحه کالا را دوباره باز کنید.');

        return $this->afterChange($request, $product);
    }

    public function save(Request $request, ?int $product = null)
    {
        $actor = $this->actor($request, $product === null ? ProductAccess::CREATE : ProductAccess::EDIT);
        $input = $request->validate([
            'SupplierPartyID' => 'required|integer|min:1', 'ProductCode' => 'required|string|max:80',
            'Name' => 'required|string|max:200', 'ShortName' => 'nullable|string|max:100',
            'Barcode' => 'nullable|string|max:100', 'Description' => 'nullable|string|max:2000',
            'MinimumPurchaseQuantity' => 'sometimes|nullable|integer|between:1,2147483647',
            'PartyBrandID' => 'nullable|integer|min:1', 'ProductCategoryID' => 'nullable|integer|min:1',
            'IsActive' => 'required|boolean',
        ]);
        $command = 'EXEC dbo.sp_SaveCommerceProduct ?,?,?,?,?,?,?,?,?,?,?';
        $bindings = [
            $product, $input['SupplierPartyID'], $input['ProductCode'], $input['Name'], $input['ShortName'] ?? null,
            $input['Barcode'] ?? null, $input['Description'] ?? null, $input['PartyBrandID'] ?? null,
            $input['ProductCategoryID'] ?? null, (int) $input['IsActive'], $actor,
        ];
        if (array_key_exists('MinimumPurchaseQuantity', $input)) {
            $command .= ',?,?';
            $bindings[] = $input['MinimumPurchaseQuantity'];
            $bindings[] = 1;
        }

        return $this->write(fn () => DB::selectOne($command, $bindings));
    }

    public function packaging(Request $request, int $product)
    {
        $actor = $this->actor($request, ProductAccess::EDIT);
        $input = $request->validate([
            'template' => 'nullable|integer|min:1', 'replace' => 'required|boolean',
            'orderable' => 'present|array|max:8', 'orderable.*' => 'required|integer|between:0,7|distinct',
        ]);
        $this->write(fn () => DB::statement('EXEC dbo.sp_SetCommerceProductPackaging ?,?,?,?,?', [
            $product, $input['template'] ?? null, (int) $input['replace'],
            json_encode(array_map('intval', $input['orderable']), JSON_THROW_ON_ERROR), $actor,
        ]));
        return $this->afterChange($request, $product);
    }

    public function upload(Request $request, int $product)
    {
        $actor = $this->actor($request, ProductAccess::EDIT);
        $image = ['file', 'image', 'mimes:jpg,jpeg,png,webp', 'extensions:jpg,jpeg,png,webp',
            function ($attribute, $file, $fail) {
                if ($file->getSize() >= 500 * 1024) {
                    $fail('حجم تصویر باید کمتر از ۵۰۰ کیلوبایت باشد.');
                }
            }];
        $input = $request->validate([
            'file' => ['bail', 'required_without:files', 'prohibits:files', ...$image],
            'files' => 'required_without:file|array|min:1|max:10',
            'files.*' => ['bail', 'required', ...$image],
            'description' => 'sometimes|nullable|string|max:1000|prohibits:files',
            'descriptions' => 'sometimes|array|max:10|prohibits:file',
            'descriptions.*' => 'nullable|string|max:1000',
        ], [
            'file.image' => 'فقط تصویر JPG، JPEG، PNG یا WebP مجاز است.',
            'file.mimes' => 'فرمت‌های مجاز تصویر JPG، JPEG، PNG و WebP هستند.',
            'file.extensions' => 'پسوندهای مجاز jpg، jpeg، png و webp هستند.',
            'files.*.image' => 'فقط تصویر JPG، JPEG، PNG یا WebP مجاز است.',
            'files.*.mimes' => 'فرمت تصویر مجاز نیست.',
            'files.*.extensions' => 'پسوند تصویر مجاز نیست.',
        ]);
        $files = $input['files'] ?? [$input['file']];
        $descriptions = AttachmentBatch::descriptionsFor($files, $input['descriptions'] ?? (isset($input['file']) ? [$input['description'] ?? null] : []));
        $prepared = [];
        try {
            foreach ($files as $key => $file) {
                $prepared[$key] = AttachmentBatch::prepare($file, 'commerce/products', $file->hashName(), 'local');
            }
            DB::transaction(function () use ($prepared, $product, $actor, $files, $descriptions) {
                foreach ($files as $key => $file) {
                    $this->write(fn () => DB::selectOne('EXEC dbo.sp_SaveCommerceProductFile @ProductID=?, @Action=?, @Actor=?, @IsImage=1, @OriginalName=?, @StorageKey=?, @Mime=?, @Size=?, @Description=?', [
                        $product, 'add', $actor, mb_substr($file->getClientOriginalName(), 0, 255), $prepared[$key]['path'],
                        $file->getMimeType(), $file->getSize(), $descriptions[$key] ?? null,
                    ]));
                    AttachmentBatch::commit($prepared[$key]['uploadId']);
                }
            });
        } catch (\Throwable $error) {
            AttachmentBatch::discard($prepared);
            throw $error;
        }
        return $this->afterChange($request, $product);
    }

    public function updateFileDescription(Request $request, int $product, int $file)
    {
        $actor = $this->actor($request, ProductAccess::EDIT);
        $input = $request->validate([
            'description' => 'present|nullable|string|max:1000',
            'expectedDescription' => 'present|nullable|string|max:1000',
        ]);
        $this->write(fn () => DB::selectOne(
            'EXEC dbo.sp_SaveCommerceProductFile @ProductID=?, @Action=?, @Actor=?, @FileID=?, @Description=?, @ExpectedDescription=?',
            [$product, 'description', $actor, $file, $input['description'], $input['expectedDescription']]
        ));

        return $this->afterChange($request, $product);
    }

    public function download(Request $request, int $product, int $file)
    {
        $this->actor($request);
        $row = DB::selectOne('EXEC dbo.sp_GetCommerceProductFiles ?,?', [$product, $file]);
        abort_unless($row, 404);
        $headers = ['Content-Type' => $row->MimeType, 'X-Content-Type-Options' => 'nosniff', 'Cache-Control' => 'private, no-store'];
        return (int) $row->IsImage === 1
            ? AttachmentDownload::open('local', $row->StorageKey, $row->OriginalName ?? null, $headers)
            : AttachmentDownload::open('local', $row->StorageKey, $row->OriginalName, $headers, 'attachment');
    }

    public function removeFile(Request $request, int $product, int $file)
    {
        $actor = $this->actor($request, ProductAccess::DELETE_FILE);
        $retired = DB::transaction(function () use ($product, $actor, $file) {
            $row = $this->write(fn () => DB::selectOne('EXEC dbo.sp_SaveCommerceProductFile ?,?,?,?', [$product, 'delete', $actor, $file]));

            return AttachmentBatch::retire('local', $row->StorageKey);
        });
        if ($retired !== null) {
            DB::afterCommit(fn () => AttachmentBatch::cleanup($retired));
        }
        return $this->afterChange($request, $product);
    }

    public function imageOrder(Request $request, int $product)
    {
        $actor = $this->actor($request, ProductAccess::EDIT);
        $input = $request->validate([
            'images' => 'required|list|min:1|max:10', 'images.*' => 'required|integer|min:1|distinct',
            'primary' => 'required|integer|min:1',
        ]);
        $this->write(fn () => DB::selectOne('EXEC dbo.sp_SaveCommerceProductFile @ProductID=?, @Action=?, @Actor=?, @Images=?, @Primary=?', [
            $product, 'images', $actor, json_encode(array_map('intval', $input['images']), JSON_THROW_ON_ERROR), $input['primary'],
        ]));
        return $this->afterChange($request, $product);
    }

    private function afterChange(Request $request, int $product): array
    {
        return ProductAccess::hasGrant($request->user(), ProductAccess::VIEW)
            ? $this->details($product, (int) $request->user()->getAuthIdentifier())
            : ['success' => true];
    }

    private function actor(Request $request, string $permission = ProductAccess::VIEW): int
    {
        return ProductAccess::authorize($request->user(), $permission);
    }

    private function write(callable $operation): mixed
    {
        try {
            return $operation();
        } catch (QueryException $error) {
            $number = (int) ($error->errorInfo[1] ?? 0);
            abort_if($number === 51177, 403);
            abort_if($number === 51174, 404);
            abort_if($number === 51258, 409, 'توضیح فایل تغییر کرده است. صفحه را تازه‌سازی کنید.');
            abort_if($number === 51026, 409, 'تنظیمات تأمین‌کننده در حال تغییر است. دوباره تلاش کنید.');
            if ($number === 51176) {
                throw ValidationException::withMessages(['ProductCategoryID' => 'یک دسته‌بندی معتبر در دامنه این تأمین‌کننده انتخاب کنید.']);
            }
            $message = match ($number) {
                2601, 2627 => 'این کد برای همین طرف‌حساب قبلاً ثبت شده است.',
                51170 => 'کد و نام کالا الزامی است.',
                51171 => 'طرف‌حساب معتبر نیست یا قابل تغییر نیست.',
                51172 => 'برند یا گروه برای این طرف‌حساب معتبر نیست.',
                51173 => 'الگو یا سطح‌های بسته‌بندی معتبر نیستند.',
                51175 => 'حداکثر ۱۰ تصویر مجاز است. ترتیب و تصویر اصلی را بررسی کنید.',
                default => throw $error,
            };
            throw ValidationException::withMessages(['product' => $message]);
        }
    }
}
