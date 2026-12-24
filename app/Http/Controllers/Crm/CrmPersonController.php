<?php

namespace App\Http\Controllers\Crm;

use App\Services\Crm\CrmMasterDataService;
use App\Services\Crm\CrmPartyService;
use App\Services\GlobalSearch\PersianNormalizer;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

/**
 * شخص/مخاطب (CrmPersons) — مستقل از طرف‌حساب — و رابطهٔ آن با یک طرف‌حساب
 * (CrmPartyPersonRelations + نقش‌هایِ چندگانه در CrmPartyPersonRelationRoles).
 *
 * مدلِ مفهومی: Party ↔ Relationship ↔ Person. یک شخص می‌تواند به چند طرف‌حساب
 * مرتبط باشد؛ سمت روی رابطه تک‌مقداری است، نقش چندمقداری (Multi-Select).
 */
class CrmPersonController extends CrmApiController
{
    private const PERM_VIEW = 'CRM_VIEW';
    private const PERM_MANAGE = 'CRM_MANAGE_PARTIES';

    public function __construct(private CrmPartyService $parties, private CrmMasterDataService $masterData)
    {
    }

    /** GET crm/persons-page — صفحهٔ مستقلِ مدیریتِ مخاطبین (فهرست + ایجاد/ویرایش/فعال‌سازی). */
    public function page(Request $request)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $validated = $request->validate([
            'search' => 'nullable|string|max:200',
            'isActive' => 'nullable|boolean',
        ]);

        return Inertia::render('Crm/Persons/Index', [
            'persons' => $this->parties->listPersons(
                $validated['search'] ?? null,
                array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
            ),
            'titles' => $this->masterData->listTitles(null, true),
            'filters' => $validated,
            'canManage' => $this->userCan(self::PERM_MANAGE),
            'canDelete' => $this->userCan(CrmDeleteController::PERM_DELETE),
        ]);
    }

    /** GET crm/persons/{personId} — صفحهٔ جزئیاتِ مخاطب، با تب‌هایِ اطلاعاتِ تماس/آدرس (مستقل از هر طرف‌حساب). */
    public function show(int $personId)
    {
        $this->authorizeCrm(self::PERM_VIEW);

        $person = $this->parties->getPerson($personId);
        abort_if(! $person, 404, 'فرد مرتبط یافت نشد.');

        return Inertia::render('Crm/Persons/Show', [
            'person' => $person,
            'contacts' => $this->parties->listContacts(null, $personId),
            'addresses' => $this->parties->listAddresses(null, $personId),
            'relations' => $this->parties->listRelationsForPerson($personId),
            // همهٔ تعاملاتِ این مخاطب: مستقیم (بدونِ طرف‌حساب) و تعاملاتِ طرف‌حساب‌ها که این مخاطب در آن‌ها انتخاب شده
            'interactions' => $this->parties->listInteractions(null, $personId),
            // پچِ ۱۳۶ — تبِ «پروژه‌ها»: از راهِ طرف‌حساب‌هایِ این فرد یا عضویتِ کاربرِ متصل؛ فقط پروژه‌هایِ قابلِ دیدن + تعدادِ بقیه
            'personProjects' => $this->parties->listPersonProjects($personId, $this->actorId()),
            'interactionTypes' => $this->masterData->listInteractionTypes(null, true),
            'users' => collect(DB::select('EXEC sp_GetUsers @SearchText = NULL, @IsActive = 1'))
                ->map(fn ($u) => ['UserID' => (int) $u->UserID, 'FullName' => $u->FullName])->values()->all(),
            'addressTitles' => $this->masterData->listAddressTitles(null, true),
            'provinces' => $this->masterData->listProvinces(null, true),
            'contactTypes' => $this->masterData->listContactTypes(null, true),
            'titles' => $this->masterData->listTitles(null, true),
            'canManage' => $this->userCan(self::PERM_MANAGE),
            'canDelete' => $this->userCan(CrmDeleteController::PERM_DELETE),
        ]);
    }

    /** GET crm/persons?search= — جست‌وجویِ سراسریِ اشخاص، برایِ انتخاب/جلوگیری از تکرار هنگامِ افزودنِ مخاطب. */
    public function index(Request $request)
    {
        $this->authorizeCrm('CRM_VIEW');
        $validated = $request->validate(['search' => 'nullable|string|max:200', 'isActive' => 'nullable|boolean']);

        return $this->runCrm(fn () => ['items' => $this->parties->listPersons(
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function store(Request $request)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'personId' => 'nullable|integer|exists:CrmPersons,PersonID',
            'firstName' => 'nullable|string|max:100',
            'lastName' => 'required|string|max:100',
            'titleId' => 'required|integer|exists:CrmTitles,TitleID',
            'identifierNumber' => 'nullable|string|max:20',
            'identifierDate' => 'nullable|date',
            'description' => 'nullable|string',
            'allowDuplicateName' => 'sometimes|boolean', // تأییدِ ثبت با وجودِ نامِ تکراری (پچِ ۱۱۴)
            'cooperationEnded' => 'sometimes|nullable|boolean', // قطعِ همکاری (پچِ ۱۱۹)
            'cooperationEndedAt' => 'nullable|date', // الزامی‌بودن با قطعِ همکاری در سرویس (پیامِ فارسی)
        ], [
            'lastName.required' => 'نامِ خانوادگی الزامی است.',
            'titleId.required' => 'عنوان الزامی است.',
            'titleId.exists' => 'عنوانِ انتخاب‌شده معتبر نیست.',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->parties->savePerson($validated, $this->actorId());

            return ['message' => $res->Message ?? 'شخص ذخیره شد.', 'personId' => (int) $res->PersonID];
        });
    }

    /** POST crm/persons/{personId}/user — تعیین/برداشتنِ کاربرِ این مخاطب (پچِ ۱۲۱) */
    public function setUser(Request $request, int $personId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        // userType (پچِ ۱۲۲): کاربرِ داخلی‌ای که این مخاطب را برایِ آدرس/تلفن دارد، یا کاربرِ از نوعِ مخاطب
        $validated = $request->validate(['userId' => 'nullable|integer', 'userType' => 'nullable|in:INTERNAL,PERSON']);

        return $this->runCrm(function () use ($validated, $personId) {
            $res = $this->parties->setEntityUser('PERSON', $personId, isset($validated['userId']) ? (int) $validated['userId'] : null, $this->actorId(), $validated['userType'] ?? null);

            return ['message' => $res->Message ?? 'ذخیره شد.'];
        });
    }

    /** POST crm/persons/{personId}/cooperation — ثبت/برداشتنِ قطعِ همکاری از صفحهٔ اصلی (پچِ ۱۲۰) */
    public function setCooperation(Request $request, int $personId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $validated = $request->validate(['cooperationEnded' => 'required|boolean', 'cooperationEndedAt' => 'nullable|date']);

        return $this->runCrm(function () use ($validated, $personId) {
            $res = $this->parties->setCooperationEnded('PERSON', $personId, $validated, $this->actorId());

            return ['message' => $res->Message ?? 'ذخیره شد.', 'cooperationEndedAt' => $res->CooperationEndedAt ?? null];
        });
    }

    public function toggleActive(int $personId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($personId) {
            $res = $this->parties->togglePersonActive($personId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ شخص تغییر کرد.'];
        });
    }

    /* ---------- رابطهٔ طرف‌حساب ↔ شخص ---------- */

    public function partyOptions(Request $request, int $personId, PersianNormalizer $normalizer)
    {
        $this->authorizeCrm(self::PERM_VIEW);
        $input = $request->validate(['search' => 'nullable|string|max:200']);
        $search = $normalizer->normalize($input['search'] ?? '');

        return $this->runCrm(function () use ($personId, $normalizer, $search) {
            $items = [];
            $limit = $search === '' ? 5 : 50;
            foreach ($this->parties->listRelationsForPerson($personId) as $relation) {
                if (!$relation->IsActive || isset($items[$relation->PartyID])) {
                    continue;
                }
                if ($search !== '' && !str_contains($normalizer->normalize($relation->PartyDisplayName), $search)
                    && !str_contains((string) $relation->PartyID, $search)) {
                    continue;
                }
                $items[$relation->PartyID] = [
                    'PartyID' => (int) $relation->PartyID,
                    'DisplayName' => $relation->PartyDisplayName,
                ];
                if (count($items) >= $limit) {
                    break;
                }
            }

            return ['items' => array_values($items)];
        });
    }

    /** GET crm/relations?partyId= */
    public function relationsIndex(Request $request)
    {
        $this->authorizeCrm('CRM_VIEW');
        $validated = $request->validate(['partyId' => 'required|integer']);

        return $this->runCrm(fn () => ['items' => $this->parties->listRelations($validated['partyId'])]);
    }

    /** GET crm/relations/{relationId}/roles — نقش‌ها و سمت‌هایِ فعلی، برایِ پیش‌پرکردنِ فرمِ ویرایش. */
    public function relationRoles(int $relationId)
    {
        $this->authorizeCrm('CRM_VIEW');

        return $this->runCrm(fn () => [
            'roleIds' => $this->parties->getRelationRoleIds($relationId),
            'positionIds' => $this->parties->getRelationPositionIds($relationId),
        ]);
    }

    /** POST crm/relations — ایجاد/ویرایشِ رابطه + جایگزینیِ کاملِ نقش‌ها، در یک تراکنش. */
    public function relationsStore(Request $request)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate([
            'relationId' => 'nullable|integer|exists:CrmPartyPersonRelations,RelationID',
            'partyId' => 'required|integer|exists:CrmParties,PartyID',
            'personId' => 'required|integer|exists:CrmPersons,PersonID',
            'positionId' => 'nullable|integer|exists:CrmPositions,PositionID',
            'isPrimaryContact' => 'nullable|boolean',
            'roleIds' => 'nullable|array',
            'roleIds.*' => 'integer|exists:CrmContactRoles,ContactRoleID',
            'positionIds' => 'sometimes|nullable|array',
            'positionIds.*' => 'integer|distinct|exists:CrmPositions,PositionID',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->parties->saveRelationWithRoles($validated, $validated['roleIds'] ?? [], $this->actorId());

            return ['message' => $res->Message ?? 'رابطه ذخیره شد.', 'relationId' => (int) $res->RelationID];
        });
    }

    public function relationsToggle(int $relationId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($relationId) {
            $res = $this->parties->toggleRelationActive($relationId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ رابطه تغییر کرد.'];
        });
    }
}
