<?php

namespace App\Services\Crm\Support;

use App\Services\Crm\Exceptions\CrmDuplicateNameException;
use App\Services\Crm\Exceptions\CrmException;
use Illuminate\Support\Facades\DB;

/**
 * تنها نقطهٔ تماسِ ماژولِ CRM با پایگاه‌داده.
 *
 * همهٔ فراخوانی‌ها از طریقِ رویه‌های dbo.sp_Crm_* انجام می‌شود (طبقِ معماریِ
 * SP-Driven پروژه، هم‌الگو با WorkflowStore). قراردادِ خروجیِ رویه‌های نوشتنی
 * «SELECT ... AS Success, ... AS Message» است؛ این کلاس آن را به آرایه/استثنا
 * ترجمه می‌کند.
 */
class CrmStore
{
    /* ---------- دپارتمان (CrmDepartments) ---------- */

    public function getDepartments(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetDepartments @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveDepartment(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveDepartment @DepartmentID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['departmentId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleDepartmentActive(int $departmentId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleDepartmentActive @DepartmentID = ?, @UserID = ?', [$departmentId, $userId]);
    }

    /* ---------- نوع (CrmPartyTypes) ---------- */

    public function getPartyTypes(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyTypes @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function savePartyType(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartyType @PartyTypeID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['partyTypeId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function togglePartyTypeActive(int $partyTypeId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePartyTypeActive @PartyTypeID = ?, @UserID = ?', [$partyTypeId, $userId]);
    }

    /* ---------- فعالیت (CrmActivities) — زیرمجموعهٔ نوع ---------- */

    public function getActivities(?int $partyTypeId = null, ?string $search = null, ?bool $isActive = null): array
    {
        return DB::select(
            'EXEC dbo.sp_Crm_GetActivities @PartyTypeID = ?, @SearchText = ?, @IsActive = ?',
            [$partyTypeId, $search, $isActive]
        );
    }

    public function saveActivity(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveActivity @ActivityID = ?, @PartyTypeID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['activityId'] ?? null, $p['partyTypeId'], $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleActivityActive(int $activityId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleActivityActive @ActivityID = ?, @UserID = ?', [$activityId, $userId]);
    }

    /* ---------- عنوانِ فرد (CrmTitles) ---------- */

    public function getTitles(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetTitles @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveTitle(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveTitle @TitleID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['titleId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleTitleActive(int $titleId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleTitleActive @TitleID = ?, @UserID = ?', [$titleId, $userId]);
    }

    /* ---------- سمت (CrmPositions) ---------- */

    public function getPositions(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPositions @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function savePosition(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePosition @PositionID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['positionId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function togglePositionActive(int $positionId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePositionActive @PositionID = ?, @UserID = ?', [$positionId, $userId]);
    }

    /* ---------- نقش (CrmContactRoles) ---------- */

    public function getContactRoles(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetContactRoles @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveContactRole(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveContactRole @ContactRoleID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['contactRoleId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleContactRoleActive(int $contactRoleId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleContactRoleActive @ContactRoleID = ?, @UserID = ?', [$contactRoleId, $userId]);
    }

    /* ---------- نوعِ تماس (CrmContactTypes) ---------- */

    public function getContactTypes(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetContactTypes @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveContactType(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveContactType @ContactTypeID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['contactTypeId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleContactTypeActive(int $contactTypeId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleContactTypeActive @ContactTypeID = ?, @UserID = ?', [$contactTypeId, $userId]);
    }

    /* ---------- عنوانِ آدرس (CrmAddressTitles) ---------- */

    public function getAddressTitles(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetAddressTitles @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveAddressTitle(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveAddressTitle @AddressTitleID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['addressTitleId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleAddressTitleActive(int $addressTitleId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleAddressTitleActive @AddressTitleID = ?, @UserID = ?', [$addressTitleId, $userId]);
    }

    /* ---------- استان (CrmProvinces) ---------- */

    public function getProvinces(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetProvinces @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveProvince(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveProvince @ProvinceID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['provinceId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleProvinceActive(int $provinceId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleProvinceActive @ProvinceID = ?, @UserID = ?', [$provinceId, $userId]);
    }

    /* ---------- شهرستان (CrmCounties) — زیرمجموعهٔ استان ---------- */

    public function getCounties(?int $provinceId = null, ?string $search = null, ?bool $isActive = null): array
    {
        return DB::select(
            'EXEC dbo.sp_Crm_GetCounties @ProvinceID = ?, @SearchText = ?, @IsActive = ?',
            [$provinceId, $search, $isActive]
        );
    }

    public function saveCounty(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveCounty @CountyID = ?, @ProvinceID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['countyId'] ?? null, $p['provinceId'], $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleCountyActive(int $countyId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleCountyActive @CountyID = ?, @UserID = ?', [$countyId, $userId]);
    }

    /* ---------- شهر (CrmCities) — زیرمجموعهٔ شهرستان ---------- */

    public function getCities(?int $countyId = null, ?string $search = null, ?bool $isActive = null): array
    {
        return DB::select(
            'EXEC dbo.sp_Crm_GetCities @CountyID = ?, @SearchText = ?, @IsActive = ?',
            [$countyId, $search, $isActive]
        );
    }

    public function saveCity(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveCity @CityID = ?, @CountyID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?, @Population = ?',
            [$p['cityId'] ?? null, $p['countyId'], $p['displayName'], $p['sortOrder'] ?? 0, $p['userId'], $p['population'] ?? null]
        );
    }

    public function toggleCityActive(int $cityId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleCityActive @CityID = ?, @UserID = ?', [$cityId, $userId]);
    }

    /* ---------- محله (CrmNeighborhoods) — زیرمجموعهٔ شهر ---------- */

    public function getNeighborhoods(?int $cityId = null, ?string $search = null, ?bool $isActive = null): array
    {
        return DB::select(
            'EXEC dbo.sp_Crm_GetNeighborhoods @CityID = ?, @SearchText = ?, @IsActive = ?',
            [$cityId, $search, $isActive]
        );
    }

    public function saveNeighborhood(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveNeighborhood @NeighborhoodID = ?, @CityID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['neighborhoodId'] ?? null, $p['cityId'], $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleNeighborhoodActive(int $neighborhoodId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleNeighborhoodActive @NeighborhoodID = ?, @UserID = ?', [$neighborhoodId, $userId]);
    }

    /* ---------- منطقهٔ شهرداری (CrmMunicipalZones) ---------- */

    public function getMunicipalZones(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetMunicipalZones @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveMunicipalZone(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveMunicipalZone @MunicipalZoneID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['municipalZoneId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleMunicipalZoneActive(int $municipalZoneId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleMunicipalZoneActive @MunicipalZoneID = ?, @UserID = ?', [$municipalZoneId, $userId]);
    }

    /* ---------- طرف‌حساب (CrmParties) ---------- */

    public function getParties(
        ?string $search = null,
        ?bool $isActive = null,
        ?int $departmentId = null,
        ?string $partyNature = null,
        ?bool $cooperationEnded = null,
    ): array {
        return DB::select(
            'EXEC dbo.sp_Crm_GetParties @SearchText = ?, @IsActive = ?, @DepartmentID = ?, @PartyNature = ?, @CooperationEnded = ?',
            [$search, $isActive, $departmentId, $partyNature, $cooperationEnded]
        );
    }

    public function getParty(int $partyId): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [$partyId]);
    }

    public function saveParty(array $p): object
    {
        $setCommercialRole = $p['setCommercialRole'] ?? false;

        return $this->write(
            'EXEC dbo.sp_Crm_SaveParty @PartyID = ?, @PartyNature = ?, @OfficialName = ?, @TradeName = ?, @RegistrationNumber = ?, '
            . '@EconomicCode = ?, @IdentifierNumber = ?, @IdentifierDate = ?, @Description = ?, '
            . '@DepartmentID = ?, @PartyTypeID = ?, @ActivityID = ?, @UserID = ?, @Identifier1 = ?, @Identifier2 = ?'
            . (! empty($p['allowDuplicateName']) ? ', @AllowDuplicateName = 1' : '')
            . $this->cooperationSql($p)
            . ($setCommercialRole ? ', @SetCommercialRole = 1, @CommercialRole = ?, @ExpectedCommercialRole = ?' : ''),
            [
                $p['partyId'] ?? null, $p['partyNature'], $p['officialName'], $p['tradeName'] ?? null, $p['registrationNumber'] ?? null,
                $p['economicCode'] ?? null, $p['identifierNumber'] ?? null, $p['identifierDate'] ?? null, $p['description'] ?? null,
                $p['departmentId'] ?? null, $p['partyTypeId'] ?? null, $p['activityId'] ?? null, $p['userId'],
                $p['identifier1'] ?? null, $p['identifier2'] ?? null, // پچِ ۱۲۴
                ...$this->cooperationBindings($p),
                ...($setCommercialRole ? [$p['commercialRole'] ?? null, $p['expectedCommercialRole'] ?? null] : []),
            ]
        );
    }

    /** پارامترهایِ «قطعِ همکاری» (پچِ ۱۱۹) فقط وقتی ارسال شده‌اند؛ در غیرِ این صورت SP مقدارِ فعلی را نگه می‌دارد */
    private function cooperationSql(array $p): string
    {
        return ($p['cooperationEnded'] ?? null) === null ? '' : ', @CooperationEnded = ?, @CooperationEndedAt = ?';
    }

    private function cooperationBindings(array $p): array
    {
        return ($p['cooperationEnded'] ?? null) === null ? [] : [$p['cooperationEnded'] ? 1 : 0, $p['cooperationEndedAt'] ?? null];
    }

    /** تعیین/برداشتنِ کاربرِ متصل به طرف‌حساب/مخاطب (پچِ ۱۲۱) — $userId = null یعنی برداشتنِ اتصال */
    public function setEntityUser(string $entityType, int $entityId, ?int $userId, int $actorId, ?string $userType = null): object
    {
        // $userType (پچِ ۱۲۲) فقط برایِ مخاطب: INTERNAL یا PERSON
        return $this->write(
            'EXEC dbo.sp_Crm_SetEntityUser @EntityType = ?, @EntityID = ?, @UserID = ?, @ModifyUser = ?, @UserType = ?',
            [$entityType, $entityId, $userId, $actorId, $userType]
        );
    }

    /** کاربرانِ فعال برایِ انتخاب در صفحهٔ طرف‌حساب/مخاطب، همراهِ نوع و اتصالِ فعلی (sp_GetUsers، پچِ ۱۲۱) */
    public function linkableUsers(): array
    {
        return DB::select('EXEC dbo.sp_GetUsers @SearchText = NULL, @IsActive = 1');
    }

    /** فقط «قطعِ همکاری» (پچِ ۱۲۰) — $entityType: PARTY | PERSON */
    public function setCooperationEnded(string $entityType, int $entityId, bool $ended, ?string $endedAt, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SetCooperationEnded @EntityType = ?, @EntityID = ?, @CooperationEnded = ?, @CooperationEndedAt = ?, @UserID = ?',
            [$entityType, $entityId, $ended ? 1 : 0, $endedAt, $userId]
        );
    }

    public function togglePartyActive(int $partyId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePartyActive @PartyID = ?, @UserID = ?', [$partyId, $userId]);
    }

    /* ---------- نقش‌ها و سمت‌هایِ خودِ طرف‌حساب (CrmPartyRoles / CrmPartyPositions) — جدا از رابطهٔ مخاطب ---------- */

    public function getPartyRoles(int $partyId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyRoles @PartyID = ?', [$partyId]);
    }

    public function getPartyPositions(int $partyId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyPositions @PartyID = ?', [$partyId]);
    }

    /**
     * جایگزینیِ کاملِ مجموعهٔ نقش‌هایِ طرف‌حساب (Sync) — هم‌الگو با saveRelationRoles.
     *
     * @param  int[]  $roleIds
     */
    public function savePartyRoles(int $partyId, array $roleIds, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartyRoles @PartyID = ?, @RoleIDsCsv = ?, @UserID = ?',
            [$partyId, implode(',', $roleIds), $userId]
        );
    }

    /**
     * جایگزینیِ کاملِ مجموعهٔ سمت‌هایِ طرف‌حساب (Sync).
     *
     * @param  int[]  $positionIds
     */
    public function savePartyPositions(int $partyId, array $positionIds, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartyPositions @PartyID = ?, @PositionIDsCsv = ?, @UserID = ?',
            [$partyId, implode(',', $positionIds), $userId]
        );
    }

    /* ---------- دسته‌بندیِ طرف‌حساب (CrmPartyClassifications) — چندگانه ---------- */

    public function getPartyClassifications(int $partyId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyClassifications @PartyID = ?', [$partyId]);
    }

    public function savePartyClassification(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartyClassification @ClassificationID = ?, @PartyID = ?, @DepartmentID = ?, @PartyTypeID = ?, @ActivityID = ?, @UserID = ?',
            [$p['classificationId'] ?? null, $p['partyId'], $p['departmentId'] ?? null, $p['partyTypeId'] ?? null, $p['activityId'] ?? null, $p['userId']]
        );
    }

    public function togglePartyClassificationActive(int $classificationId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePartyClassificationActive @ClassificationID = ?, @UserID = ?', [$classificationId, $userId]);
    }

    /* ---------- تعاملات (CrmInteractions) ---------- */

    public function getInteractions(?int $partyId = null, ?int $personId = null, ?int $interactionTypeId = null, ?string $status = null, ?int $projectId = null): array
    {
        return DB::select(
            'EXEC dbo.sp_Crm_GetInteractions @PartyID = ?, @PersonID = ?, @InteractionTypeID = ?, @Status = ?, @ProjectID = ?',
            [$partyId, $personId, $interactionTypeId, $status, $projectId]
        );
    }

    public function saveInteraction(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveInteraction @InteractionID = ?, @InteractionTypeID = ?, @PartyID = ?, @PersonID = ?, @ProjectID = ?, @Subject = ?, '
            . '@Description = ?, @Outcome = ?, @InteractionDate = ?, @Status = ?, @FollowUpOfID = ?, @OwnerUserID = ?, @UserID = ?, @RequestID = ?, @ExpectedVersion = ?, '
            . '@ProvidedFields = ?, @ProjectContractorCreate = ?',
            [
                $p['interactionId'] ?? null, $p['interactionTypeId'], $p['partyId'], $p['personId'] ?? null, $p['projectId'] ?? null, $p['subject'],
                $p['description'] ?? null, $p['outcome'] ?? null, $p['interactionDate'], $p['status'] ?? null,
                $p['followUpOfId'] ?? null, $p['ownerUserId'] ?? null, $p['userId'], $p['requestId'] ?? null, $p['expectedVersion'] ?? null,
                $p['providedFields'] ?? null, $p['projectContractorCreate'] ?? 0,
            ]
        );
    }

    /** پروژه‌هایی که این Party در آن‌ها پیمانکارِ فعال است (برایِ Selectorِ Project در فرمِ Interaction) */
    public function getProjectsForParty(int $partyId): array
    {
        return DB::select('EXEC dbo.sp_GetProjectsForParty @PartyID = ?', [$partyId]);
    }

    /** پچِ ۱۳۵ — همهٔ پروژه‌هایِ مرتبط (مالک یا پیمانکارِ فعال) با CanView برایِ کاربرِ جاری */
    public function getPartyProjects(int $partyId, int $userId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyProjects @PartyID = ?, @UserID = ?', [$partyId, $userId]);
    }

    /** پچِ ۱۳۶ — پروژه‌هایِ مرتبط با فرد (از راهِ طرف‌حساب‌هایش یا عضویتِ کاربرِ متصل) با CanView */
    public function getPersonProjects(int $personId, int $userId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPersonProjects @PersonID = ?, @UserID = ?', [$personId, $userId]);
    }

    public function setInteractionStatus(int $interactionId, string $status, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_SetInteractionStatus @InteractionID = ?, @Status = ?, @UserID = ?', [$interactionId, $status, $userId]);
    }

    public function toggleInteractionActive(int $interactionId, int $userId, ?bool $isActive = null): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleInteractionActive @InteractionID = ?, @UserID = ?, @IsActive = ?', [$interactionId, $userId, $isActive]);
    }

    /* ---------- نوعِ تعامل (CrmInteractionTypes) ---------- */

    public function getInteractionTypes(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetInteractionTypes @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveInteractionType(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveInteractionType @InteractionTypeID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['interactionTypeId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleInteractionTypeActive(int $interactionTypeId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleInteractionTypeActive @InteractionTypeID = ?, @UserID = ?', [$interactionTypeId, $userId]);
    }

    /* ---------- نوعِ مالکیت (CrmOwnershipTypes) ---------- */

    public function getOwnershipTypes(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetOwnershipTypes @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveOwnershipType(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveOwnershipType @OwnershipTypeID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?',
            [$p['ownershipTypeId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId']]
        );
    }

    public function toggleOwnershipTypeActive(int $ownershipTypeId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleOwnershipTypeActive @OwnershipTypeID = ?, @UserID = ?', [$ownershipTypeId, $userId]);
    }

    /* ---------- اطلاعاتِ تکمیلیِ طرف‌حساب (CrmPartySupplementaryInfo — ۱:۱ با CrmParties) ---------- */

    public function getPartySupplementaryInfo(int $partyId): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetPartySupplementaryInfo @PartyID = ?', [$partyId]);
    }

    public function savePartySupplementaryInfo(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartySupplementaryInfo @PartyID = ?, @OwnershipTypeID = ?, @AreaSqm = ?, @UserID = ?',
            [$p['partyId'], $p['ownershipTypeId'] ?? null, $p['areaSqm'] ?? null, $p['userId']]
        );
    }

    /* ---------- تصاویرِ طرف‌حساب (CrmPartyImages) ---------- */

    /** شاملِ ImagePath (فقط برایِ لایهٔ PHP — به Frontend نمی‌رود) */
    public function getPartyImages(?int $partyId = null, ?int $partyImageId = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyImages @PartyID = ?, @PartyImageID = ?', [$partyId, $partyImageId]);
    }

    public function addPartyImage(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_AddPartyImage @PartyID = ?, @ImagePath = ?, @ImageMimeType = ?, @Description = ?, @SortOrder = ?, @UserID = ?',
            [$p['partyId'], $p['imagePath'], $p['imageMimeType'], $p['description'] ?? null, $p['sortOrder'] ?? null, $p['userId']]
        );
    }

    public function deletePartyImage(int $partyImageId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_DeletePartyImage @PartyImageID = ?, @UserID = ?', [$partyImageId, $userId]);
    }

    public function updatePartyImageDescription(int $partyImageId, ?string $description, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_UpdatePartyImageDescription @PartyImageID = ?, @Description = ?, @UserID = ?',
            [$partyImageId, $description, $userId]
        );
    }

    /* ---------- فایل‌هایِ پیوستِ طرف‌حساب (CrmPartyAttachments) ---------- */

    /** شاملِ FilePath (فقط برایِ لایهٔ PHP — به Frontend نمی‌رود) */
    public function getPartyAttachments(?int $partyId = null, ?int $partyAttachmentId = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyAttachments @PartyID = ?, @PartyAttachmentID = ?', [$partyId, $partyAttachmentId]);
    }

    public function addPartyAttachment(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_AddPartyAttachment @PartyID = ?, @FileName = ?, @FileExtension = ?, @FileSize = ?, @FilePath = ?, @Description = ?, @UserID = ?',
            [$p['partyId'], $p['fileName'], $p['fileExtension'] ?? null, $p['fileSize'], $p['filePath'], $p['description'] ?? null, $p['userId']]
        );
    }

    public function deletePartyAttachment(int $partyAttachmentId, int $userId, ?int $partyId): object
    {
        return $this->write('EXEC dbo.sp_Crm_DeletePartyAttachment @PartyAttachmentID = ?, @UserID = ?, @PartyID = ?', [$partyAttachmentId, $userId, $partyId]);
    }

    public function updatePartyAttachmentDescription(int $partyAttachmentId, ?string $description, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_UpdatePartyAttachmentDescription @PartyAttachmentID = ?, @Description = ?, @UserID = ?',
            [$partyAttachmentId, $description, $userId]
        );
    }

    /* ---------- پیوستِ تعاملات (CrmInteractionAttachments) ---------- */

    /** شاملِ FilePath (فقط برایِ لایهٔ PHP — به Frontend نمی‌رود) */
    public function getInteractionAttachments(?int $interactionId = null, ?int $partyId = null, ?int $personId = null, ?int $attachmentId = null, ?int $projectId = null): array
    {
        $sql = 'EXEC dbo.sp_Crm_GetInteractionAttachments @InteractionID = ?, @PartyID = ?, @PersonID = ?, @InteractionAttachmentID = ?';
        $parameters = [$interactionId, $partyId, $personId, $attachmentId];
        if ($projectId !== null) {
            $sql .= ', @ProjectID = ?';
            $parameters[] = $projectId;
        }

        return DB::select($sql, $parameters);
    }

    public function addInteractionAttachment(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_AddInteractionAttachment @InteractionID = ?, @FileName = ?, @FileExtension = ?, @FileSize = ?, @FilePath = ?, @Description = ?, @UserID = ?',
            [$p['interactionId'], $p['fileName'], $p['fileExtension'] ?? null, $p['fileSize'], $p['filePath'], $p['description'] ?? null, $p['userId']]
        );
    }

    /** FilePath در پاسخ برمی‌گردد تا فایل فقط بعد از حذفِ موفقِ ردیف پاک شود. */
    public function deleteInteractionAttachment(int $attachmentId, int $userId, ?int $interactionId): object
    {
        return $this->write('EXEC dbo.sp_Crm_DeleteInteractionAttachment @InteractionAttachmentID = ?, @UserID = ?, @InteractionID = ?', [$attachmentId, $userId, $interactionId]);
    }

    /* ---------- برند (CrmBrands) — موجودیتِ مستقل ---------- */

    public function getBrands(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetBrands @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function getBrand(int $brandId): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetBrand @BrandID = ?', [$brandId]);
    }

    /** setLogo=true → logoPath/logoMimeType جایگزین می‌شوند (null = حذفِ لوگو)؛ OldLogoPath در پاسخ برمی‌گردد. */
    public function saveBrand(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveBrand @BrandID = ?, @Name = ?, @Description = ?, @UserID = ?, @SetLogo = ?, @LogoPath = ?, @LogoMimeType = ?',
            [
                $p['brandId'] ?? null, $p['name'], $p['description'] ?? null, $p['userId'],
                ! empty($p['setLogo']) ? 1 : 0, $p['logoPath'] ?? null, $p['logoMimeType'] ?? null,
            ]
        );
    }

    public function toggleBrandActive(int $brandId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleBrandActive @BrandID = ?, @UserID = ?', [$brandId, $userId]);
    }

    /* ---------- طرف‌حساب‌هایِ یک برند (بر اساسِ ردیف‌هایِ فعالِ CrmPartyBrandCategories) ---------- */

    public function getBrandParties(int $brandId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetBrandParties @BrandID = ?', [$brandId]);
    }

    /* ---------- دسته‌بندیِ محصولات (CrmProductCategories) — درختِ نامحدود ---------- */

    public function getProductCategories(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetProductCategories @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function saveProductCategory(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveProductCategory @ProductCategoryID = ?, @ParentCategoryID = ?, @DisplayName = ?, @SortOrder = ?, @UserID = ?, @ShowInShopAndVisitor = ?, @ExpectedVersion = ?',
            [$p['productCategoryId'] ?? null, $p['parentCategoryId'] ?? null, $p['displayName'], $p['sortOrder'] ?? 0, $p['userId'],
                $p['showInShopAndVisitor'] ?? null, $p['expectedVersion'] ?? null]
        );
    }

    public function toggleProductCategoryActive(int $productCategoryId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleProductCategoryActive @ProductCategoryID = ?, @UserID = ?', [$productCategoryId, $userId]);
    }

    /* ---------- دسته/تاریخ/درصدِ ارتباطِ Party↔Brand (CrmPartyBrandCategories) ---------- */

    public function getPartyBrandCategories(?int $partyId = null, ?int $brandId = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyBrandCategories @PartyID = ?, @BrandID = ?', [$partyId, $brandId]);
    }

    public function getCommercialBrands(int $partyId, int $actor): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetCommercialBrands @PartyID = ?, @Actor = ?', [$partyId, $actor]);
    }

    public function getCustomerMarketAssociations(int $partyId, int $actor): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetCustomerMarketAssociations @PartyID=?, @Actor=?', [$partyId, $actor]);
    }

    public function getCommercialAgentCategoryPolicy(int $partyId, int $actor): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetCommercialAgentCategoryPolicy @Actor=?,@PartyID=?', [$actor, $partyId]);
    }

    public function getSupplierCategoryPolicy(int $partyId, int $actor, ?array $preview): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetSupplierCategoryPolicy @Actor=?,@PartyID=?,@PreviewCategoryIDs=?', [
            $actor, $partyId, $preview === null ? null : json_encode(array_map('intval', $preview), JSON_THROW_ON_ERROR),
        ]);
    }

    public function saveSupplierCategoryPolicy(int $partyId, int $actor, array $categories, ?string $version): object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_SaveSupplierCategoryPolicy @Actor=?,@PartyID=?,@CategoryIDs=?,@ExpectedVersion=?', [
            $actor, $partyId, json_encode(array_map('intval', $categories), JSON_THROW_ON_ERROR), $version,
        ]);
    }

    public function saveCommercialAgentCategoryPolicy(int $partyId, array $input, int $actor): object
    {
        return $this->write('EXEC dbo.sp_Crm_SaveCommercialAgentCategoryPolicy @Actor=?,@PartyID=?,@CategoryIDs=?,@ExpectedVersion=?', [
            $actor, $partyId, isset($input['categories']) ? json_encode(array_map('intval', $input['categories']), JSON_THROW_ON_ERROR) : null,
            $input['version'] ?? null,
        ]);
    }

    public function saveCustomerMarketAssociations(int $partyId, array $input, int $actor): object
    {
        return $this->write('EXEC dbo.sp_Crm_SaveCustomerMarketAssociations @PartyID=?,@Actor=?,@Brands=?,@Categories=?,@ExpectedBrands=?,@ExpectedCategories=?', [
            $partyId, $actor, ...array_map(fn ($key) => json_encode(array_map('intval', $input[$key]), JSON_THROW_ON_ERROR),
                ['brands', 'categories', 'expectedBrands', 'expectedCategories']),
        ]);
    }

    public function getCustomerPurchasePolicy(int $partyId): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetCustomerPurchasePolicy @PartyID=?', [$partyId]);
    }

    public function saveCustomerPurchasePolicy(int $partyId, array $input, int $actor): object
    {
        return $this->write('DECLARE @Version binary(8)=CONVERT(binary(8),CONVERT(varchar(18),?),1); '
            .'EXEC dbo.sp_Crm_SaveCustomerPurchasePolicy @PartyID=?,@Actor=?,@RestrictBrands=?,@RestrictCategories=?,@Brands=?,@Categories=?,@ExpectedVersion=@Version', [
                $input['version'] ?? null, $partyId, $actor, (int) $input['restrictBrands'], (int) $input['restrictCategories'],
                json_encode(array_map('intval', $input['brands']), JSON_THROW_ON_ERROR), json_encode(array_map('intval', $input['categories']), JSON_THROW_ON_ERROR),
            ]);
    }

    public function saveCommercialBrand(int $partyId, array $input, int $actor): object
    {
        return $this->write(
            'DECLARE @Version binary(8) = CONVERT(binary(8), CONVERT(varchar(18), ?), 1); '
            . 'EXEC dbo.sp_Crm_SaveCommercialBrand @PartyID = ?, @BrandID = ?, @Relationship = ?, '
            . '@Actor = ?, @ExpectedVersion = @Version, @DirectSales = ?, @Areas = ?, @Active = ?',
            [$input['version'] ?? null, $partyId, $input['brandId'], $input['relationship'], $actor,
                (int) ($input['directSales'] ?? false), json_encode($input['areas'] ?? [], JSON_THROW_ON_ERROR),
                isset($input['active']) ? (int) $input['active'] : null]
        );
    }

    public function resolveLegacyCommercialBrands(int $partyId, array $input, int $actor): array
    {
        return DB::select('EXEC dbo.sp_Crm_ResolveLegacyCommercialBrands @Actor=?,@PartyID=?,@Selection=?,@Mode=?,@ExpectedRole=?', [
            $actor, $partyId, json_encode($input['selection'], JSON_THROW_ON_ERROR), $input['mode'], $input['expectedRole'] ?? null,
        ]);
    }

    public function deleteCommercialBrand(int $partyId, int $partyBrandId, string $version, int $actor): object
    {
        return $this->write(
            'DECLARE @Version binary(8) = CONVERT(binary(8), CONVERT(varchar(18), ?), 1); '
            .'EXEC dbo.sp_Crm_DeleteCommercialBrand @PartyID=?, @PartyBrandID=?, @Actor=?, @ExpectedVersion=@Version',
            [$version, $partyId, $partyBrandId, $actor]
        );
    }

    public function savePartyBrandCategory(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePartyBrandCategory @PartyBrandCategoryID = ?, @PartyID = ?, @BrandID = ?, @ProductCategoryID = ?, '
            . '@EntryDate = ?, @ExitDate = ?, @SharePercent = ?, @UserID = ?',
            [
                $p['partyBrandCategoryId'] ?? null, $p['partyId'] ?? null, $p['brandId'] ?? null, $p['productCategoryId'] ?? null,
                $p['entryDate'] ?? null, $p['exitDate'] ?? null, $p['sharePercent'] ?? 0, $p['userId'],
            ]
        );
    }

    public function togglePartyBrandCategoryActive(int $partyBrandCategoryId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePartyBrandCategoryActive @PartyBrandCategoryID = ?, @UserID = ?', [$partyBrandCategoryId, $userId]);
    }

    /* ---------- آدرس (CrmAddresses) ---------- */

    public function getAddresses(?int $partyId = null, ?int $personId = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetAddresses @PartyID = ?, @PersonID = ?', [$partyId, $personId]);
    }

    public function saveAddress(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveAddress @AddressID = ?, @PartyID = ?, @PersonID = ?, @AddressTitleID = ?, @ProvinceID = ?, @CountyID = ?, '
            . '@CityID = ?, @NeighborhoodID = ?, @MunicipalZoneID = ?, @PostalCode = ?, @AddressText = ?, @PlateNumber = ?, @Unit = ?, @UserID = ?, '
            . '@Latitude = ?, @Longitude = ?',
            [
                $p['addressId'] ?? null, $p['partyId'] ?? null, $p['personId'] ?? null, $p['addressTitleId'], $p['provinceId'], $p['countyId'],
                $p['cityId'], $p['neighborhoodId'] ?? null, $p['municipalZoneId'] ?? null, $p['postalCode'] ?? null, $p['addressText'],
                $p['plateNumber'] ?? null, $p['unit'] ?? null, $p['userId'],
                $p['latitude'] ?? null, $p['longitude'] ?? null,
            ]
        );
    }

    public function toggleAddressActive(int $addressId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleAddressActive @AddressID = ?, @UserID = ?', [$addressId, $userId]);
    }

    /* ---------- اطلاعاتِ تماس (CrmContacts) ---------- */

    public function getContacts(?int $partyId = null, ?int $personId = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetContacts @PartyID = ?, @PersonID = ?', [$partyId, $personId]);
    }

    public function saveContact(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveContact @ContactID = ?, @PartyID = ?, @PersonID = ?, @ContactTypeID = ?, @ContactValue = ?, '
            . '@Extension = ?, @Description = ?, @IsPrimary = ?, @RelatedPersonID = ?, @UserID = ?'
            . (! empty($p['allowDuplicateLandline']) ? ', @AllowDuplicateLandline = 1' : ''),
            [
                $p['contactId'] ?? null, $p['partyId'] ?? null, $p['personId'] ?? null, $p['contactTypeId'], $p['contactValue'],
                $p['extension'] ?? null, $p['description'] ?? null, $p['isPrimary'] ?? 0, $p['relatedPersonId'] ?? null, $p['userId'],
            ]
        );
    }

    public function toggleContactActive(int $contactId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleContactActive @ContactID = ?, @UserID = ?', [$contactId, $userId]);
    }

    /* ---------- شخص (CrmPersons) ---------- */

    public function getPersons(?string $search = null, ?bool $isActive = null): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPersons @SearchText = ?, @IsActive = ?', [$search, $isActive]);
    }

    public function getPerson(int $personId): ?object
    {
        return DB::selectOne('EXEC dbo.sp_Crm_GetPerson @PersonID = ?', [$personId]);
    }

    public function savePerson(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SavePerson @PersonID = ?, @FirstName = ?, @LastName = ?, @TitleID = ?, '
            . '@IdentifierNumber = ?, @IdentifierDate = ?, @Description = ?, @UserID = ?'
            . (! empty($p['allowDuplicateName']) ? ', @AllowDuplicateName = 1' : '')
            . $this->cooperationSql($p),
            [
                $p['personId'] ?? null, $p['firstName'], $p['lastName'], $p['titleId'] ?? null,
                $p['identifierNumber'] ?? null, $p['identifierDate'] ?? null, $p['description'] ?? null, $p['userId'],
                ...$this->cooperationBindings($p),
            ]
        );
    }

    public function togglePersonActive(int $personId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_TogglePersonActive @PersonID = ?, @UserID = ?', [$personId, $userId]);
    }

    /* ---------- رابطهٔ طرف‌حساب↔شخص (CrmPartyPersonRelations) ---------- */

    public function getPartyRelations(int $partyId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPartyRelations @PartyID = ?', [$partyId]);
    }

    /** رابطه‌هایِ یک شخص، از سمتِ مخاطب — نمایشِ دوطرفهٔ Party ↔ Person. */
    public function getPersonRelations(int $personId): array
    {
        return DB::select('EXEC dbo.sp_Crm_GetPersonRelations @PersonID = ?', [$personId]);
    }

    /** @return int[] */
    public function getRelationRoleIds(int $relationId): array
    {
        return collect(DB::select('EXEC dbo.sp_Crm_GetRelationRoleIds @RelationID = ?', [$relationId]))
            ->pluck('RoleID')->map(fn ($v) => (int) $v)->all();
    }

    /** @return int[] */
    public function getRelationPositionIds(int $relationId): array
    {
        return collect(DB::select('EXEC dbo.sp_Crm_GetRelationPositionIds @RelationID = ?', [$relationId]))
            ->pluck('PositionID')->map(fn ($v) => (int) $v)->all();
    }

    public function saveRelation(array $p): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveRelation @RelationID = ?, @PartyID = ?, @PersonID = ?, @PositionID = ?, @IsPrimaryContact = ?, @UserID = ?',
            [$p['relationId'] ?? null, $p['partyId'], $p['personId'], $p['positionId'] ?? null, $p['isPrimaryContact'] ?? 0, $p['userId']]
        );
    }

    public function toggleRelationActive(int $relationId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_ToggleRelationActive @RelationID = ?, @UserID = ?', [$relationId, $userId]);
    }

    /**
     * جایگزینیِ کاملِ مجموعهٔ نقش‌هایِ یک رابطه (Sync، نه Add/Remove جداگانه) —
     * چون UI یک Multi-Select است، نه یک لیستِ Toggleپذیرِ ردیف‌به‌ردیف.
     *
     * @param  int[]  $roleIds
     */
    public function saveRelationRoles(int $relationId, array $roleIds, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveRelationRoles @RelationID = ?, @RoleIDsCsv = ?, @UserID = ?',
            [$relationId, implode(',', $roleIds), $userId]
        );
    }

    /**
     * جایگزینیِ کاملِ مجموعهٔ سمت‌هایِ یک رابطه (Sync) — هم‌شکلِ saveRelationRoles.
     *
     * @param  int[]  $positionIds
     */
    public function saveRelationPositions(int $relationId, array $positionIds, int $userId): object
    {
        return $this->write(
            'EXEC dbo.sp_Crm_SaveRelationPositions @RelationID = ?, @PositionIDsCsv = ?, @UserID = ?',
            [$relationId, implode(',', $positionIds), $userId]
        );
    }

    /* ---------- حذفِ عمومی (CRM_DELETE) ---------- */

    /** حذفِ یک رکورد؛ اگر جایی استفاده شده باشد SP با Success=0 و فهرستِ وابستگی‌ها رد می‌کند. */
    public function deleteRecord(string $entityCode, int $recordId, int $userId): object
    {
        return $this->write('EXEC dbo.sp_Crm_DeleteRecord @EntityCode = ?, @RecordID = ?, @UserID = ?', [$entityCode, $recordId, $userId]);
    }

    /* ================================================================== */

    /** اجرای رویهٔ نوشتنی و بازگرداندنِ ردیفِ اول؛ Success=0 → استثنا. */
    private function write(string $sql, array $bindings): object
    {
        try {
            $row = DB::selectOne($sql, $bindings);
        } catch (\Illuminate\Database\QueryException $e) {
            if ((int) ($e->errorInfo[1] ?? 0) === 51061) {
                throw new \App\Services\Crm\Exceptions\CrmValidationException('مسئول پیگیری باید فعال و دارای مجوز مشاهده طرف‌حساب و تقویم باشد.');
            }
            throw $e;
        }

        if (! $row) {
            throw new CrmException('رویه هیچ نتیجه‌ای برنگرداند.');
        }

        if (property_exists($row, 'Success') && (int) $row->Success !== 1) {
            // پچِ ۱۱۴: نامِ تکراری = هشدار (چیزی ثبت نشده)؛ کاربر می‌تواند تأیید کند و دوباره بفرستد
            if (($row->ErrorCode ?? null) === 'DUPLICATE_NAME') {
                throw new CrmDuplicateNameException(
                    (string) $row->Message,
                    json_decode((string) ($row->Duplicates ?? '[]'), true) ?: [],
                    (int) ($row->DuplicateCount ?? 0)
                );
            }
            if (($row->ErrorCode ?? null) === 'DUPLICATE_LANDLINE') {
                throw new \App\Services\Crm\Exceptions\CrmValidationException($row->Message, ['DUPLICATE_LANDLINE']);
            }
            throw new CrmException($row->Message ?? 'عملیاتِ پایگاه‌داده ناموفق بود.');
        }

        return $row;
    }
}
