<?php

namespace App\Http\Controllers\Crm;

use App\Services\AttachmentBatch;
use App\Services\AttachmentDownload;

use App\Services\Crm\CrmMasterDataService;
use App\Services\Crm\CrmPartyService;
use App\Services\Crm\Exceptions\CrmValidationException;
use App\Services\Crm\Support\CrmPartyAttachmentFiles;
use App\Services\Crm\Support\CrmPartyImageFiles;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

/**
 * طرف‌حساب (CrmParties): فهرست (کارت)، ایجاد/ویرایش، فعال/غیرفعال‌سازی.
 */
class CrmPartyController extends CrmApiController
{
    private const PERM_VIEW = 'CRM_VIEW';
    private const PERM_MANAGE = 'CRM_MANAGE_PARTIES';

    public function __construct(private CrmPartyService $parties, private CrmMasterDataService $masterData)
    {
    }

    /** GET crm/parties — صفحهٔ Inertia (کارت‌گرید، هم‌الگو با Projects/WorkflowDefinitions). */
    public function page(Request $request)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $validated = $request->validate([
            'search' => 'nullable|string|max:200',
            'isActive' => 'nullable|boolean',
            'partyNature' => 'nullable|string|in:INDIVIDUAL,LEGAL',
            'cooperationEnded' => 'nullable|boolean',
        ]);

        $cooperationEnded = isset($validated['cooperationEnded'])
            ? (bool) $validated['cooperationEnded']
            : null;
        $parties = $this->parties->listParties(
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
            null,
            $validated['partyNature'] ?? null,
            $cooperationEnded,
        );

        return Inertia::render('Crm/Parties/Index', [
            'parties' => $parties,
            'filters' => array_merge($validated, ['cooperationEnded' => $cooperationEnded]),
            'canManage' => $this->userCan(self::PERM_MANAGE),
            'canDelete' => $this->userCan(CrmDeleteController::PERM_DELETE),
            // گزینه‌هایِ «نقش» و «سمت»ِ فرمِ ایجاد/ویرایشِ طرف‌حساب (فقط فعال‌ها؛ انتخابِ غیرفعالِ قبلی از خودِ طرف‌حساب می‌آید)
            'positions' => $this->masterData->listPositions(null, true),
            'contactRoles' => $this->masterData->listContactRoles(null, true),
            // گروه و زیرگروهِ اختیاریِ فرمِ تعریفِ طرف‌حسابِ جدید (فقط فعال‌ها)
            'partyTypes' => $this->masterData->listPartyTypes(null, true),
            'activities' => $this->masterData->listActivities(null, null, true),
        ]);
    }

    /** GET crm/parties/{partyId}/roles-positions — انتخاب‌هایِ فعلیِ نقش/سمتِ طرف‌حساب (برایِ ویرایش از فهرست). */
    public function rolesPositions(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->runCrm(fn () => [
            'roles' => $this->parties->listPartyRoles($partyId),
            'positions' => $this->parties->listPartyPositions($partyId),
        ]);
    }

    /** GET crm/parties/{partyId} — صفحهٔ جزئیات با تب‌هایِ برند/آدرس/تماس/مخاطبین. */
    public function show(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $party = $this->parties->getParty($partyId);
        abort_if(! $party, 404, 'طرف‌حساب یافت نشد.');

        return Inertia::render('Crm/Parties/Show', [
            'party' => $party,
            // نقش‌ها و سمت‌هایِ خودِ طرف‌حساب (چندگانه) — جدا از نقش/سمتِ مخاطبین در تبِ «مخاطبین»
            'partyRoles' => $this->parties->listPartyRoles($partyId),
            'partyPositions' => $this->parties->listPartyPositions($partyId),
            'brandCategories' => $this->parties->listPartyBrandCategories($partyId),
            'commercialBrands' => fn () => $this->parties->listCommercialBrands($partyId, $this->actorId()),
            'addresses' => $this->parties->listAddresses($partyId),
            'contacts' => $this->parties->listContacts($partyId),
            'relations' => $this->parties->listRelations($partyId),
            'classifications' => $this->parties->listClassifications($partyId),
            'interactions' => $this->parties->listInteractions($partyId),
            'interactionTypes' => $this->masterData->listInteractionTypes(null, true),
            'partyImages' => $this->parties->listPartyImages($partyId),
            'partyAttachments' => $this->parties->listPartyAttachments($partyId),
            'supplementaryInfo' => $this->parties->getSupplementaryInfo($partyId),
            // پچِ ۱۳۵ — تبِ «پروژه‌ها»: مالک یا پیمانکار؛ فقط پروژه‌هایِ قابلِ دیدن برایِ همین کاربر + تعدادِ بقیه
            'partyProjects' => $this->parties->listPartyProjects($partyId, $this->actorId()),
            // فقط نوع‌هایِ فعال برایِ انتخابِ جدید؛ نوعِ غیرفعالی که همین حالا روی طرف‌حساب ثبت است از خودِ supplementaryInfo می‌آید
            'ownershipTypes' => $this->masterData->listOwnershipTypes(null, true),
            'users' => collect(DB::select('EXEC sp_GetUsers @SearchText = NULL, @IsActive = 1'))
                ->map(fn ($u) => ['UserID' => (int) $u->UserID, 'FullName' => $u->FullName])->values()->all(),
            'addressTitles' => $this->masterData->listAddressTitles(null, true),
            'provinces' => $this->masterData->listProvinces(null, true),
            'contactTypes' => $this->masterData->listContactTypes(null, true),
            'positions' => $this->masterData->listPositions(null, true),
            'contactRoles' => $this->masterData->listContactRoles(null, true),
            'titles' => $this->masterData->listTitles(null, true),
            'departments' => $this->masterData->listDepartments(null, true),
            'partyTypes' => $this->masterData->listPartyTypes(null, true),
            'activities' => $this->masterData->listActivities(null, null, true),
            'canManage' => $this->userCan(self::PERM_MANAGE),
            'canDelete' => $this->userCan(CrmDeleteController::PERM_DELETE),
            'commercialAccountPermissions' => [
                'view' => $this->userCan(CrmOrderCustomerAccessController::VIEW),
                'create' => $this->userCan(CrmOrderCustomerAccessController::CREATE),
                'edit' => $this->userCan(CrmOrderCustomerAccessController::EDIT),
                'toggle' => $this->userCan(CrmOrderCustomerAccessController::TOGGLE),
                'reset' => $this->userCan(CrmOrderCustomerAccessController::RESET),
            ],
            // Map Keyِ نقشهٔ وبِ نشان — فقط از .env، فقط برایِ این صفحه (فرمِ آدرسِ طرف‌حساب)
            'neshanMapKey' => config('services.neshan.map_key'),
            // فقط وجودِ کلیدِ Service (نه خودِ کلید) — تا UI بداند جست‌وجویِ محل (Geocoding) در دسترس است
            'neshanSearchEnabled' => (string) config('services.neshan.service_key') !== '',
        ]);
    }

    /** GET crm/parties (JSON) — برایِ Reload سمتِ کلاینت بعد از عملیات. */
    public function index(Request $request)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $validated = $request->validate([
            'search' => 'nullable|string|max:200',
            'isActive' => 'nullable|boolean',
            'partyNature' => 'nullable|string|in:INDIVIDUAL,LEGAL',
            'cooperationEnded' => 'nullable|boolean',
        ]);

        $cooperationEnded = isset($validated['cooperationEnded'])
            ? (bool) $validated['cooperationEnded']
            : null;

        return $this->runCrm(function () use ($validated, $cooperationEnded) {
            $parties = $this->parties->listParties(
                $validated['search'] ?? null,
                array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
                null,
                $validated['partyNature'] ?? null,
                $cooperationEnded,
            );

            return ['items' => $parties];
        });
    }

    public function options(Request $request)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        $input = $request->validate(['search' => 'nullable|string|max:200', 'ongoing' => 'sometimes|boolean']);
        $search = trim($input['search'] ?? '');

        return $this->runCrm(function () use ($search, $input) {
            $parties = DB::select(
                'EXEC dbo.sp_SearchCrmPartiesForContractor @SearchText = ?, @Size = ?, @RequireOngoingCooperation = ?',
                [$search !== '' ? $search : null, $search === '' ? 5 : 50, (int) ($input['ongoing'] ?? false)]
            );
            $items = array_map(fn ($party) => [
                'PartyID' => (int) $party->PartyID,
                'DisplayName' => $party->TradeName ?: $party->OfficialName,
            ], $parties);

            return ['items' => $items];
        });
    }

    public function store(Request $request)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'partyId' => 'nullable|integer|exists:CrmParties,PartyID',
            'partyNature' => 'nullable|string|max:20',
            'officialName' => 'nullable|string|max:200',
            'tradeName' => 'nullable|string|max:200',
            'registrationNumber' => 'nullable|string|max:50',
            'economicCode' => 'nullable|string|max:50',
            'identifierNumber' => 'nullable|string|max:20',
            'identifierDate' => 'nullable|date',
            'description' => 'nullable|string',
            'departmentId' => 'nullable|integer|exists:CrmDepartments,DepartmentID',
            'partyTypeId' => 'nullable|integer|exists:CrmPartyTypes,PartyTypeID',
            'activityId' => 'nullable|integer|exists:CrmActivities,ActivityID',
            // نقش‌ها/سمت‌هایِ خودِ طرف‌حساب — اختیاری؛ فقط اگر ارسال شوند Sync می‌شوند (آرایهٔ خالی = برداشتنِ همه)
            'roleIds' => 'sometimes|nullable|array',
            'roleIds.*' => 'integer|distinct|exists:CrmContactRoles,ContactRoleID',
            'positionIds' => 'sometimes|nullable|array',
            'positionIds.*' => 'integer|distinct|exists:CrmPositions,PositionID',
            'allowDuplicateName' => 'sometimes|boolean', // تأییدِ ثبت با وجودِ نامِ تکراری (پچِ ۱۱۴)
            'identifier1' => 'nullable|string|max:100', // شناسه ۱ و ۲ (پچِ ۱۲۴)
            'identifier2' => 'nullable|string|max:100',
            'commercialRole' => 'sometimes|nullable|in:SUPPLIER,SALES_AGENT,CUSTOMER',
            'expectedCommercialRole' => 'sometimes|nullable|in:SUPPLIER,SALES_AGENT,CUSTOMER',
            // گروه (= نوع) و زیرگروه (= فعالیت)ِ اختیاری فقط هنگامِ تعریفِ طرف‌حسابِ جدید
            'groupId' => 'nullable|integer|exists:CrmPartyTypes,PartyTypeID',
            'subGroupId' => 'nullable|integer|exists:CrmActivities,ActivityID',
            'cooperationEnded' => 'sometimes|nullable|boolean', // قطعِ همکاری (پچِ ۱۱۹)
            'cooperationEndedAt' => 'nullable|date', // الزامی‌بودن با قطعِ همکاری در سرویس (پیامِ فارسی)
        ]);

        try {
            return $this->runCrm(function () use ($validated) {
                $res = $this->parties->saveParty($validated, $this->actorId());

                return ['message' => $res->Message ?? 'طرف‌حساب ذخیره شد.', 'partyId' => (int) $res->PartyID];
            });
        } catch (\Illuminate\Database\QueryException $e) {
            if ((int) ($e->errorInfo[1] ?? 0) === 51026) {
                return response()->json(['success' => false, 'message' => 'اطلاعات تجاری در حال تغییر است. دوباره تلاش کنید.'], 409);
            }
            throw $e;
        }
    }

    /** POST crm/parties/{partyId}/user — تعیین/برداشتنِ کاربرِ این طرف‌حساب (پچِ ۱۲۱) */
    public function setUser(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $validated = $request->validate(['userId' => 'nullable|integer']);

        return $this->runCrm(function () use ($validated, $partyId) {
            $res = $this->parties->setEntityUser('PARTY', $partyId, isset($validated['userId']) ? (int) $validated['userId'] : null, $this->actorId());

            return ['message' => $res->Message ?? 'ذخیره شد.'];
        });
    }

    /** GET crm/linkable-users — کاربرانِ فعال برایِ انتخاب در صفحهٔ طرف‌حساب/مخاطب (پچِ ۱۲۱) */
    public function linkableUsers()
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return response()->json(['success' => true, 'users' => $this->parties->linkableUsers()]);
    }

    /** POST crm/parties/{partyId}/cooperation — ثبت/برداشتنِ قطعِ همکاری از صفحهٔ اصلی (پچِ ۱۲۰) */
    public function setCooperation(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $validated = $request->validate(['cooperationEnded' => 'required|boolean', 'cooperationEndedAt' => 'nullable|date']);

        return $this->runCrm(function () use ($validated, $partyId) {
            $res = $this->parties->setCooperationEnded('PARTY', $partyId, $validated, $this->actorId());

            return ['message' => $res->Message ?? 'ذخیره شد.', 'cooperationEndedAt' => $res->CooperationEndedAt ?? null];
        });
    }

    public function toggleActive(int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($partyId) {
            $res = $this->parties->togglePartyActive($partyId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ طرف‌حساب تغییر کرد.'];
        });
    }

    /* ---------- تعریفِ برند برایِ طرف‌حساب (CrmPartyBrandCategories + ارتباطِ داخلیِ CrmPartyBrands) — تنها مسیرِ ثبت ---------- */

    /** GET crm/party-brand-categories?partyId= */
    public function brandCategoriesIndex(Request $request)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        $validated = $request->validate(['partyId' => 'required|integer']);

        return $this->runCrm(fn () => ['items' => $this->parties->listPartyBrandCategories($validated['partyId'])]);
    }

    public function commercialBrandsIndex(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->runCrm(fn () => ['items' => $this->parties->listCommercialBrands($partyId, $this->actorId())]);
    }

    public function customerMarketAssociations(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        return $this->runCrm(function () use ($partyId) {
            $row = $this->parties->customerMarketAssociations($partyId, $this->actorId());
            abort_if(! $row, 404);

            return $this->customerSelections($row);
        });
    }

    public function commercialAgentCategoryPolicy(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        return $this->runCrm(function () use ($partyId) {
            $row = $this->parties->commercialAgentCategoryPolicy($partyId, $this->actorId());
            abort_if(! $row, 404);

            return ['categories' => array_map('intval', array_column(json_decode($row->Categories ?: '[]', true, flags: JSON_THROW_ON_ERROR), 'id')),
                'version' => $row->PolicyVersion];
        });
    }

    public function saveCommercialAgentCategoryPolicy(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'categories' => 'sometimes|array|list|max:500', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
            'version' => ['nullable', 'regex:/^0x[0-9a-fA-F]{16}$/D'],
        ]);

        return $this->customerConfigurationWrite(fn () => $this->parties->saveCommercialAgentCategoryPolicy($partyId, $input, $this->actorId()));
    }

    public function supplierCategoryPolicy(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->supplierCategoryResponse(fn () => $this->parties->supplierCategoryPolicy($partyId, $this->actorId()));
    }

    public function previewSupplierCategoryPolicy(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        $input = $request->validate([
            'categories' => 'present|array|list|max:500', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
        ]);

        return $this->supplierCategoryResponse(fn () => $this->parties->supplierCategoryPolicy($partyId, $this->actorId(), $input['categories']));
    }

    public function saveSupplierCategoryPolicy(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'categories' => 'present|array|list|max:500', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
            'version' => ['present', 'nullable', 'regex:/^0x[0-9a-fA-F]{16}$/D'],
        ]);

        return $this->supplierCategoryResponse(fn () => $this->parties->saveSupplierCategoryPolicy(
            $partyId, $this->actorId(), $input['categories'], $input['version'],
        ));
    }

    private function supplierCategoryResponse(\Closure $operation)
    {
        try {
            $row = $operation();
        } catch (\Illuminate\Database\QueryException $error) {
            [$status, $message] = match ((int) ($error->errorInfo[1] ?? 0)) {
                51024 => [422, 'تأمین‌کننده یا دسته‌بندی‌های انتخاب‌شده معتبر نیستند.'],
                51026 => [409, 'تنظیمات تغییر کرده یا در حال ذخیره است. اطلاعات را تازه‌سازی کنید.'],
                51031 => [403, 'شما دسترسی لازم برای این عملیات را ندارید.'],
                default => throw $error,
            };
            return response()->json(['success' => false, 'message' => $message], $status);
        }

        abort_if(!$row, 404);
        $success = (bool) ($row->Success ?? true);
        return response()->json([
            'success' => $success,
            'message' => $row->Message ?? '',
            'categories' => array_map('intval', array_column(json_decode($row->Categories ?? '[]', true, flags: JSON_THROW_ON_ERROR), 'id')),
            'version' => $row->PolicyVersion ?? null,
            'conflictCount' => (int) ($row->ConflictCount ?? 0),
            'conflicts' => json_decode($row->Conflicts ?? '[]', true, flags: JSON_THROW_ON_ERROR),
        ], $success ? 200 : 422);
    }

    private function requireBrandCommercialRole(int $partyId): void
    {
        $party = $this->parties->getParty($partyId);
        abort_if(! $party, 404);
        if (! $party->CommercialRole) {
            throw new CrmValidationException('ابتدا نقش تجاری طرف‌حساب را مشخص کنید.');
        }
    }

    public function saveCustomerMarketAssociations(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'brands' => 'present|array|list|max:500', 'brands.*' => 'integer|min:1|max:2147483647|distinct',
            'categories' => 'present|array|list|max:500', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
            'expectedBrands' => 'present|array|list|max:500', 'expectedBrands.*' => 'integer|min:1|max:2147483647|distinct',
            'expectedCategories' => 'present|array|list|max:500', 'expectedCategories.*' => 'integer|min:1|max:2147483647|distinct',
        ]);

        return $this->customerConfigurationWrite(function () use ($partyId, $input) {
            $this->requireBrandCommercialRole($partyId);

            return $this->parties->saveCustomerMarketAssociations($partyId, $input, $this->actorId());
        });
    }

    public function customerPurchasePolicy(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        $row = $this->parties->customerPurchasePolicy($partyId);
        abort_if(! $row, 404);

        return $this->runCrm(fn () => $this->customerSelections($row) + [
            'restrictBrands' => (bool) $row->RestrictBrands, 'restrictCategories' => (bool) $row->RestrictCategories,
            'version' => $row->PolicyVersion,
        ]);
    }

    public function saveCustomerPurchasePolicy(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'restrictBrands' => 'required|boolean', 'restrictCategories' => 'required|boolean',
            'brands' => 'present|array|list|max:500', 'brands.*' => 'integer|min:1|max:2147483647|distinct',
            'categories' => 'present|array|list|max:500', 'categories.*' => 'integer|min:1|max:2147483647|distinct',
            'version' => ['nullable', 'regex:/^0x[0-9a-fA-F]{16}$/D'],
        ]);
        if (($input['restrictBrands'] && ! $input['brands']) || ($input['restrictCategories'] && ! $input['categories'])) {
            return response()->json(['success' => false, 'message' => 'برای هر محدودیت فعال حداقل یک گزینه انتخاب کنید.'], 422);
        }

        return $this->customerConfigurationWrite(fn () => $this->parties->saveCustomerPurchasePolicy($partyId, $input, $this->actorId()));
    }

    private function customerSelections(object $row): array
    {
        return [
            'brands' => array_map('intval', array_column(json_decode($row->Brands ?: '[]', true, flags: JSON_THROW_ON_ERROR), 'id')),
            'categories' => array_map('intval', array_column(json_decode($row->Categories ?: '[]', true, flags: JSON_THROW_ON_ERROR), 'id')),
        ];
    }

    private function customerConfigurationWrite(\Closure $save)
    {
        try {
            return $this->runCrm(fn () => ['message' => $save()->Message]);
        } catch (\Illuminate\Database\QueryException $e) {
            [$status, $message] = match ((int) ($e->errorInfo[1] ?? 0)) {
                51024 => [422, 'طرف‌حساب یا گزینه‌های انتخاب‌شده معتبر نیستند.'],
                51026 => [409, 'اطلاعات هم‌زمان تغییر کرده است. صفحه را تازه‌سازی کنید.'],
                51028 => [409, 'ارتباط قدیمی دارای وابستگی تجاری است و قابل تغییر نیست.'],
                default => throw $e,
            };
            return response()->json(['success' => false, 'message' => $message], $status);
        }
    }

    public function commercialBrandsStore(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'brandId' => 'required|integer|min:1',
            'relationship' => 'required|in:SUPPLIER,SALES_AGENT,CUSTOMER',
            'active' => 'sometimes|boolean',
            'version' => ['nullable', 'regex:/^0x[0-9a-fA-F]{16}$/D'],
            'directSales' => 'sometimes|boolean',
            'areas' => 'sometimes|array|max:2000',
            'areas.*' => 'required|array:provinceId,countyId',
            'areas.*.provinceId' => 'required|integer|min:1',
            'areas.*.countyId' => 'nullable|integer|min:1',
        ]);
        if (($input['directSales'] ?? false) && $input['relationship'] !== 'SUPPLIER') {
            return response()->json(['success' => false, 'message' => 'فروش مستقیم فقط برای تأمین‌کننده مجاز است.'], 422);
        }
        if ($input['relationship'] === 'CUSTOMER' && ! empty($input['areas'])) {
            return response()->json(['success' => false, 'message' => 'محدوده فروش برای مشتری مجاز نیست.'], 422);
        }
        try {
            return $this->runCrm(function () use ($partyId, $input) {
                $this->requireBrandCommercialRole($partyId);
                $row = $this->parties->saveCommercialBrand($partyId, $input, $this->actorId());
                return ['partyBrandId' => (int) $row->PartyBrandID, 'version' => $row->CommercialVersion];
            });
        } catch (\Illuminate\Database\QueryException $e) {
            return $this->commercialBrandError($e);
        }
    }

    public function resolveLegacyCommercialBrands(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate([
            'mode' => 'required|in:PREVIEW,APPLY',
            'expectedRole' => 'required_if:mode,APPLY|nullable|in:SUPPLIER,SALES_AGENT,CUSTOMER',
            'selection' => 'required|list|min:1|max:500',
            'selection.*' => 'required|array:partyBrandId,version,relationship',
            'selection.*.partyBrandId' => 'required|integer|min:1|max:2147483647|distinct',
            'selection.*.version' => ['required', 'regex:/^0x[0-9a-fA-F]{16}$/D'],
            'selection.*.relationship' => 'sometimes|required|in:SUPPLIER,SALES_AGENT,CUSTOMER',
        ]);
        try {
            return $this->runCrm(function () use ($partyId, $input) {
                $this->requireBrandCommercialRole($partyId);

                return ['items' => $this->parties->resolveLegacyCommercialBrands($partyId, $input, $this->actorId())];
            });
        } catch (\Illuminate\Database\QueryException $error) {
            return $this->commercialBrandError($error);
        }
    }

    public function commercialBrandsDelete(Request $request, int $partyId, int $partyBrandId)
    {
        $this->authorizeCrm(CrmDeleteController::PERM_DELETE);
        $input = $request->validate(['version' => ['required', 'regex:/^0x[0-9a-fA-F]{16}$/D']]);

        try {
            return $this->runCrm(function () use ($partyId, $partyBrandId, $input) {
                $this->requireBrandCommercialRole($partyId);

                return ['message' => $this->parties->deleteCommercialBrand($partyId, $partyBrandId, $input['version'], $this->actorId())->Message];
            });
        } catch (\Illuminate\Database\QueryException $e) {
            return $this->commercialBrandError($e);
        }
    }

    private function commercialBrandError(\Illuminate\Database\QueryException $e)
    {
        $code = (int) ($e->errorInfo[1] ?? 0);
        if ($code === 51027 && preg_match('/تأمین‌کننده فعلی این برند: «([^»]+)»/u', (string) ($e->errorInfo[2] ?? ''), $supplier)) {
            return response()->json(['success' => false, 'message' => 'تأمین‌کننده فعلی این برند: «'.$supplier[1].'». ثبت تأمین‌کننده دوم ممکن نیست؛ رابطه نمایندگی فروش را انتخاب کنید.'], 409);
        }
        $dependencies = [
            51032 => 'کالاهای ثبت‌شده',
            51033 => 'سوابق تحلیلی برند و دسته‌بندی',
            51034 => 'دسترسی برند افراد مرتبط',
            51035 => 'سوابق سفارش',
            51036 => 'دسترسی تمام برندهای افراد مرتبط',
            51037 => 'قواعد مشتریان مجاز',
            51038 => 'تخصیص بازاریاب مشتری',
            547 => 'اطلاعات وابسته',
        ];
        [$status, $message] = isset($dependencies[$code])
            ? [409, "این ارتباط به {$dependencies[$code]} وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید."]
            : match ($code) {
                51031 => [403, 'شما دسترسی لازم برای این عملیات را ندارید.'],
                2601, 2627, 51027 => [409, 'برای این برند قبلاً تأمین‌کننده ثبت شده یا ارتباط تکراری است.'],
                51026 => [409, 'ارتباط هم‌زمان تغییر کرده است یا یافت نشد. فهرست را تازه‌سازی کنید.'],
                51023 => [422, 'محدوده تکراری است یا تمام شهرستان‌ها همراه با شهرستان مشخص انتخاب شده است.'],
                51024 => [422, 'نوع یا وضعیت ارتباط با نقش تجاری فعلی طرف‌حساب سازگار نیست.'],
                51025 => [422, 'برند فعال یافت نشد.'],
                51028 => [409, 'این ارتباط به کالا یا سفارش تأمین‌کننده وابسته است.'],
                51029 => [422, 'استان یا شهرستان انتخاب‌شده معتبر نیست.'],
                default => throw $e,
            };
        return response()->json(['success' => false, 'message' => $message], $status);
    }

    /** POST crm/party-brand-categories — ایجاد یا ویرایشِ کاملِ ردیف (دسته/برند/درصد/تاریخ‌ها). */
    public function brandCategoriesStore(Request $request)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'partyBrandCategoryId' => 'nullable|integer|exists:CrmPartyBrandCategories,PartyBrandCategoryID',
            'partyId' => 'nullable|integer|exists:CrmParties,PartyID',
            'brandId' => 'nullable|integer|exists:CrmBrands,BrandID',
            'productCategoryId' => 'nullable|integer|exists:CrmProductCategories,ProductCategoryID',
            'entryDate' => 'nullable|date',
            'exitDate' => 'nullable|date',
            'sharePercent' => 'nullable',
        ]);

        return $this->runCrm(function () use ($validated) {
            if (empty($validated['partyBrandCategoryId']) && ! empty($validated['partyId'])) {
                $this->requireBrandCommercialRole((int) $validated['partyId']);
            }
            $res = $this->parties->savePartyBrandCategory($validated, $this->actorId());

            return ['message' => $res->Message ?? 'ذخیره شد.', 'partyBrandCategoryId' => (int) $res->PartyBrandCategoryID];
        });
    }

    public function brandCategoriesToggle(int $partyBrandCategoryId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($partyBrandCategoryId) {
            $res = $this->parties->togglePartyBrandCategoryActive($partyBrandCategoryId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ ردیف تغییر کرد.'];
        });
    }

    /* ---------- تصاویرِ طرف‌حساب (CrmPartyImages — تبِ «ضمائم و سایر ویژگی‌ها») ---------- */

    /** GET crm/parties/{partyId}/images — فهرستِ تصاویرِ فعال (برایِ Reload بعدِ Upload/Delete). */
    public function imagesIndex(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->runCrm(fn () => ['items' => $this->parties->listPartyImages($partyId)]);
    }

    /** POST crm/parties/{partyId}/images — multipart: images[] + descriptions[] (هم‌اندیس، هردو اختیاری‌بودنِ توضیح). */
    public function imagesStore(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($request, $partyId) {
            $files = $request->file('images');
            $descriptions = $request->input('descriptions', []);
            if (! is_array($files)) {
                throw new CrmValidationException('هیچ تصویری برایِ افزودن انتخاب نشده است.');
            }
            if (! is_array($descriptions)) {
                throw new CrmValidationException('توضیحاتِ تصویر نامعتبر است.');
            }

            $count = $this->parties->addPartyImages($partyId, $files, $descriptions, $this->actorId());

            return ['message' => $count > 1 ? "{$count} تصویر ثبت شد." : 'تصویر ثبت شد.'];
        });
    }

    /** POST crm/party-images/{imageId}/delete — حذفِ منطقی (IsActive=0)؛ فایلِ فیزیکی باقی می‌ماند. */
    public function imagesDestroy(int $imageId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($imageId) {
            $res = $this->parties->deletePartyImage($imageId, $this->actorId());

            return ['message' => $res->Message ?? 'تصویر حذف شد.'];
        });
    }

    /**
     * POST crm/party-images/{imageId}/description — ویرایشِ فقط توضیحِ یک تصویر. هیچ شناسهٔ Party/تصویرِ
     * دیگری از بدنهٔ درخواست پذیرفته نمی‌شود — تصویرِ هدف همیشه دقیقاً همان imageIdِ Route است.
     */
    public function imagesUpdateDescription(Request $request, int $imageId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'description' => 'nullable|string|max:500',
        ]);

        return $this->runCrm(function () use ($validated, $imageId) {
            $res = $this->parties->updatePartyImageDescription($imageId, $validated['description'] ?? null, $this->actorId());

            return ['message' => $res->Message ?? 'توضیحاتِ تصویر به‌روزرسانی شد.'];
        });
    }

    /* ---------- فایل‌هایِ پیوستِ طرف‌حساب (CrmPartyAttachments — تبِ «ضمائم و سایر ویژگی‌ها»، غیر از تصاویر) ---------- */

    /** GET crm/parties/{partyId}/attachments — فهرستِ فایل‌هایِ فعال (برایِ Reload بعدِ Upload/Delete). */
    public function attachmentsIndex(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->runCrm(fn () => ['items' => $this->parties->listPartyAttachments($partyId)]);
    }

    /** POST crm/parties/{partyId}/attachments — multipart: files[] + descriptions[] */
    public function attachmentsStore(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($request, $partyId) {
            $files = $request->file('files');
            if (! is_array($files)) {
                throw new CrmValidationException('هیچ فایلی برایِ افزودن انتخاب نشده است.');
            }

            $input = $request->validate(['descriptions' => 'sometimes|array|max:10', 'descriptions.*' => 'nullable|string|max:500']);
            $count = $this->parties->addPartyAttachments($partyId, $files, $this->actorId(), $input['descriptions'] ?? []);

            return ['message' => $count > 1 ? "{$count} فایل ثبت شد." : 'فایل ثبت شد.'];
        });
    }

    /** POST crm/party-attachments/{attachmentId}/delete — حذفِ منطقی (IsActive=0)؛ فایلِ فیزیکی باقی می‌ماند. */
    public function attachmentsDestroy(Request $request, int $attachmentId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        AttachmentBatch::authorizeDeletion($request->user());
        $parent = $request->validate(['partyId' => 'sometimes|integer|min:1|max:2147483647'])['partyId'] ?? null;

        return $this->runCrm(function () use ($attachmentId, $parent) {
            $res = $this->parties->deletePartyAttachment($attachmentId, $this->actorId(), $parent);

            return ['message' => $res->Message ?? 'فایل حذف شد.'];
        });
    }

    /** POST crm/party-attachments/{attachmentId}/description — ویرایشِ فقط توضیحِ یک فایل (هدف فقط از Route). */
    public function attachmentsUpdateDescription(Request $request, int $attachmentId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'description' => 'nullable|string|max:500',
        ]);

        return $this->runCrm(function () use ($validated, $attachmentId) {
            $res = $this->parties->updatePartyAttachmentDescription($attachmentId, $validated['description'] ?? null, $this->actorId());

            return ['message' => $res->Message ?? 'توضیحاتِ فایل به‌روزرسانی شد.'];
        });
    }

    /**
     * GET crm/party-attachments/{attachmentId}/download — استریم از Private Disk با نامِ اصلیِ فایل
     * (همیشه attachment، هرگز inline). فایلِ حذف‌شده (IsActive=0) یا ناموجود → 404.
     */
    public function attachmentDownload(int $attachmentId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $file = $this->parties->getPartyAttachmentFile($attachmentId);
        abort_if(! $file, 404, 'فایل یافت نشد.');

        return AttachmentDownload::open(CrmPartyAttachmentFiles::DISK, $file['path'], $file['name'], [
            'Content-Type' => 'application/octet-stream',
            'X-Content-Type-Options' => 'nosniff',
            'Cache-Control' => 'private, no-store',
            'Content-Security-Policy' => "default-src 'none'",
        ], 'attachment');
    }

    /* ---------- اطلاعاتِ تکمیلیِ طرف‌حساب (CrmPartySupplementaryInfo — تبِ «ضمائم و سایر ویژگی‌ها») ---------- */

    /** GET crm/parties/{partyId}/supplementary-info — item: null یعنی هنوز چیزی ثبت نشده است. */
    public function supplementaryInfoShow(int $partyId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        return $this->runCrm(fn () => ['item' => $this->parties->getSupplementaryInfo($partyId)]);
    }

    /** POST crm/parties/{partyId}/supplementary-info — Upsert؛ PartyID فقط از Route (نه از بدنهٔ درخواست). */
    public function supplementaryInfoStore(Request $request, int $partyId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'ownershipTypeId' => 'nullable|integer|exists:CrmOwnershipTypes,OwnershipTypeID',
            'areaSqm'         => 'bail|nullable|numeric|min:0|max:9999999999.99|decimal:0,2',
        ], [
            'areaSqm.numeric' => 'متراژ باید عدد باشد.',
            'areaSqm.min'     => 'متراژ نمی‌تواند منفی باشد.',
            'areaSqm.max'     => 'متراژ بیش از حدِ مجاز است.',
            'areaSqm.decimal' => 'متراژ حداکثر دو رقمِ اعشار می‌پذیرد.',
            'ownershipTypeId.exists' => 'نوعِ مالکیت یافت نشد.',
        ]);

        return $this->runCrm(function () use ($validated, $partyId) {
            $res = $this->parties->saveSupplementaryInfo($partyId, $validated, $this->actorId());

            return [
                'message' => $res->Message ?? 'اطلاعاتِ تکمیلی ذخیره شد.',
                'item' => $this->parties->getSupplementaryInfo($partyId),
            ];
        });
    }

    /**
     * GET crm/party-images/{imageId} — استریمِ تصویر از Private Disk (بدونِ Public Storage، بدونِ
     * افشایِ مسیر). دستکاریِ imageId فقط ردیفِ همان شناسهٔ فعال را برمی‌گرداند؛ ردیفِ حذف‌شده
     * (IsActive=0) یا ناموجود → 404 (نه خطایِ عمومی‌تر که وجودِ آن را لو بدهد).
     */
    public function imageShow(int $imageId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $file = $this->parties->getPartyImageFile($imageId);
        abort_if(! $file, 404);

        return AttachmentDownload::open(CrmPartyImageFiles::DISK, $file['path'], null, [
            'Content-Type' => $file['mime'],
            'Content-Disposition' => 'inline',
            'Cache-Control' => 'private, max-age=31536000, immutable',
            'X-Content-Type-Options' => 'nosniff',
            'Content-Security-Policy' => "default-src 'none'",
        ]);
    }
}
