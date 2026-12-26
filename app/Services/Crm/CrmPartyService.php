<?php

namespace App\Services\Crm;

use App\Services\AttachmentBatch;

use App\Services\Crm\Exceptions\CrmValidationException;
use App\Services\Crm\Support\CrmBrandLogo;
use App\Services\Crm\Support\CrmInteractionAttachmentFiles;
use App\Services\Crm\Support\CrmPartyAttachmentFiles;
use App\Services\Crm\Support\CrmPartyImageFiles;
use App\Services\Crm\Support\CrmStore;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;

/**
 * منطقِ کسب‌وکارِ طرف‌حساب و موجودیت‌هایِ وابسته (برند/آدرس/تماس/شخص/رابطه).
 *
 * طرف‌حساب یک نهادِ حقیقی یا حقوقی است که رابطهٔ کاری/تجاری با ما دارد —
 * ماهیت (PartyNature) همان تفکیکِ سطحِ اول است: INDIVIDUAL (فروشگاه/مغازه/
 * صاحبِ‌کسب‌وکارِحقیقی) یا LEGAL (شرکت/سازمان/مؤسسه). دپارتمان/نوع/فعالیت
 * دسته‌بندیِ Master-Dataیِ اضافی‌اند، نه جایگزینِ ماهیت. «مخاطب» (CrmPersons)
 * مفهومی کاملاً جداست: هویتِ افرادِ حقیقی هرگز در طرف‌حساب نگهداری نمی‌شود،
 * فقط از طریقِ رابطهٔ CrmPartyPersonRelations به یک یا چند طرف‌حساب وصل می‌شود.
 */
class CrmPartyService
{
    private const NATURES = ['INDIVIDUAL', 'LEGAL'];

    public function __construct(
        private CrmStore $store,
        private CrmBrandLogo $logos,
        private CrmInteractionAttachmentFiles $attachmentFiles,
        private CrmPartyImageFiles $partyImageFiles,
        private CrmPartyAttachmentFiles $partyAttachmentFiles,
    ) {
    }

    /**
     * آدرس/اطلاعاتِ تماس همیشه دقیقاً به یکی از طرف‌حساب یا مخاطب متعلق‌اند
     * (نه هیچ‌کدام، نه هردو) — این قید در PHP بررسی می‌شود تا پیامِ خطا واضح
     * باشد، هرچند سطحِ داده هم با CHECK Constraint محافظت شده است.
     */
    private function assertExactlyOneOwner(array $input): void
    {
        $hasParty = ! empty($input['partyId']);
        $hasPerson = ! empty($input['personId']);
        if ($hasParty === $hasPerson) {
            throw new CrmValidationException('دقیقاً یکی از طرف‌حساب یا فرد مرتبط باید مشخص باشد.');
        }
    }

    /* ---------- طرف‌حساب ---------- */

    public function listParties(
        ?string $search = null,
        ?bool $isActive = null,
        ?int $departmentId = null,
        ?string $partyNature = null,
        ?bool $cooperationEnded = null,
    ): array {
        return $this->store->getParties($search, $isActive, $departmentId, $partyNature, $cooperationEnded);
    }

    public function getParty(int $partyId): ?object
    {
        return $this->store->getParty($partyId);
    }

    public function saveParty(array $input, int $userId): object
    {
        $nature = strtoupper(trim($input['partyNature'] ?? ''));
        if (! in_array($nature, self::NATURES, true)) {
            throw new CrmValidationException('ماهیتِ طرف‌حساب نامعتبر است.');
        }

        if (trim($input['officialName'] ?? '') === '') {
            throw new CrmValidationException('نام الزامی است.');
        }

        $identifierNumber = null;
        if ($nature === 'LEGAL') {
            $identifierNumber = trim((string) ($input['identifierNumber'] ?? ''));
            if ($identifierNumber !== '' && !preg_match('/\A[0-9]{11}\z/', $identifierNumber)) {
                throw new CrmValidationException('شناسه ملی باید دقیقاً ۱۱ رقم باشد.');
            }
            $identifierNumber = $identifierNumber === '' ? null : $identifierNumber;
        } else {
            // حقیقی (پچِ ۱۲۳): کدِ ملیِ اختیاری، ۱۰ رقم
            $identifierNumber = preg_replace('/\D/', '', (string) ($input['identifierNumber'] ?? '')) ?: null;
            if ($identifierNumber !== null && strlen($identifierNumber) !== 10) {
                throw new CrmValidationException('کد ملی باید دقیقاً ۱۰ رقم باشد.');
            }
        }

        // گروه/زیرگروهِ اختیاری هنگامِ تعریفِ طرف‌حسابِ جدید → یک ردیفِ طبقه‌بندی (همان تبِ «گروه و زیرگروه»)
        $groupId = ! empty($input['groupId']) ? (int) $input['groupId'] : null;
        $subGroupId = ! empty($input['subGroupId']) ? (int) $input['subGroupId'] : null;
        if ($subGroupId !== null && $groupId === null) {
            throw new CrmValidationException('برایِ انتخابِ زیرگروه، ابتدا گروه را انتخاب کنید.');
        }

        // برندِ طرف‌حساب اینجا ثبت نمی‌شود؛ فقط از تبِ «برندها»ی جزئیاتِ طرف‌حساب (savePartyBrandCategory).
        // نقش‌ها/سمت‌هایِ خودِ طرف‌حساب در همان تراکنشِ ذخیره Sync می‌شوند — فقط اگر کلیدشان ارسال شده باشد،
        // تا مسیرهایِ دیگری که همین ذخیره را صدا می‌زنند (بدونِ این دو کلید) انتخاب‌هایِ قبلی را پاک نکنند.
        return DB::transaction(function () use ($input, $nature, $identifierNumber, $userId, $groupId, $subGroupId) {
            $res = $this->store->saveParty([
                'partyId' => $input['partyId'] ?? null,
                'partyNature' => $nature,
                'officialName' => trim($input['officialName']),
                'tradeName' => trim($input['tradeName'] ?? '') ?: null,
                'registrationNumber' => trim($input['registrationNumber'] ?? '') ?: null,
                'economicCode' => trim($input['economicCode'] ?? '') ?: null,
                // شناسه ۱ و ۲ (متنی، پچِ ۱۲۴) — فقط طرف‌حسابِ حقیقی
                'identifier1' => $nature === 'INDIVIDUAL' ? (trim((string) ($input['identifier1'] ?? '')) ?: null) : null,
                'identifier2' => $nature === 'INDIVIDUAL' ? (trim((string) ($input['identifier2'] ?? '')) ?: null) : null,
                'identifierNumber' => $identifierNumber,
                'identifierDate' => $input['identifierDate'] ?? null,
                'description' => $input['description'] ?? null,
                'departmentId' => $input['departmentId'] ?? null,
                'partyTypeId' => $input['partyTypeId'] ?? null,
                'activityId' => $input['activityId'] ?? null,
                'userId' => $userId,
                'allowDuplicateName' => ! empty($input['allowDuplicateName']), // کاربر هشدارِ نامِ تکراری را تأیید کرده
                'setCommercialRole' => array_key_exists('commercialRole', $input),
                'commercialRole' => $input['commercialRole'] ?? null,
                'expectedCommercialRole' => $input['expectedCommercialRole'] ?? null,
                ...$this->cooperationInput($input),
            ]);

            $partyId = (int) $res->PartyID;
            if (array_key_exists('roleIds', $input)) {
                $this->store->savePartyRoles($partyId, array_map('intval', $input['roleIds'] ?? []), $userId);
            }
            if (array_key_exists('positionIds', $input)) {
                $this->store->savePartyPositions($partyId, array_map('intval', $input['positionIds'] ?? []), $userId);
            }
            if ($groupId !== null && empty($input['partyId'])) {
                $this->store->savePartyClassification(['partyId' => $partyId, 'partyTypeId' => $groupId, 'activityId' => $subGroupId, 'userId' => $userId]);
            }

            return $res;
        });
    }

    /* ---------- نقش‌ها و سمت‌هایِ خودِ طرف‌حساب (چندگانه) — مستقل از نقش/سمتِ مخاطب در رابطه ---------- */

    public function listPartyRoles(int $partyId): array
    {
        return $this->store->getPartyRoles($partyId);
    }

    public function listPartyPositions(int $partyId): array
    {
        return $this->store->getPartyPositions($partyId);
    }

    public function togglePartyActive(int $partyId, int $userId): object
    {
        return $this->store->togglePartyActive($partyId, $userId);
    }

    /* ---------- دسته‌بندیِ طرف‌حساب (چندگانه: دپارتمان/نوع/فعالیت) ---------- */

    public function listClassifications(int $partyId): array
    {
        return $this->store->getPartyClassifications($partyId);
    }

    public function saveClassification(array $input, int $userId): object
    {
        return $this->store->savePartyClassification([
            'classificationId' => $input['classificationId'] ?? null,
            'partyId' => $input['partyId'],
            'departmentId' => $input['departmentId'] ?? null,
            'partyTypeId' => $input['partyTypeId'] ?? null,
            'activityId' => $input['activityId'] ?? null,
            'userId' => $userId,
        ]);
    }

    public function toggleClassificationActive(int $classificationId, int $userId): object
    {
        return $this->store->togglePartyClassificationActive($classificationId, $userId);
    }

    /* ---------- تعاملات (تماس/جلسه/یادداشت/پیگیری) ---------- */

    public function listInteractions(?int $partyId = null, ?int $personId = null, ?int $interactionTypeId = null, ?string $status = null, ?int $projectId = null): array
    {
        $items = $this->store->getInteractions($partyId, $personId, $interactionTypeId, $status, $projectId);

        // پیوست‌های دامنهٔ همین فهرست در یک فراخوانی دریافت می‌شوند.
        $byInteraction = [];
        if ($items) {
            foreach ($this->store->getInteractionAttachments(null, $partyId, $personId, projectId: $projectId) as $att) {
                $byInteraction[(int) $att->InteractionID][] = $this->attachmentFiles->present($att);
            }
        }
        foreach ($items as $item) {
            $item->Attachments = $byInteraction[(int) $item->InteractionID] ?? [];
        }

        return $items;
    }

    /**
     * افزودنِ یک یا چند پیوست به تعامل: اول همهٔ فایل‌ها بررسی می‌شوند، بعد رویِ دیسک ذخیره و
     * ردیف‌ها در یک تراکنش ثبت می‌شوند؛ هر خطا → Rollbackِ همهٔ ردیف‌ها و حذفِ همهٔ فایل‌هایِ همین درخواست.
     *
     * @param  array<int, mixed>  $files
     * @param  array<int, mixed>  $descriptions  هم‌اندیس با $files
     */
    public function addInteractionAttachments(int $interactionId, array $files, array $descriptions, int $userId): int
    {
        $stored = $this->prepareInteractionAttachments($files, $descriptions, $interactionId);
        try {
            DB::transaction(fn () => $this->savePreparedInteractionAttachments($interactionId, $stored, $userId));
        } catch (\Throwable $error) {
            AttachmentBatch::discard($stored);
            throw $error;
        }

        return count($stored);
    }

    public function prepareInteractionAttachments(array $files, array $descriptions, ?int $interactionId = null): array
    {
        $this->validateInteractionAttachments($files, $descriptions);
        $descriptions = AttachmentBatch::descriptionsFor($files, $descriptions);
        $stored = [];
        try {
            foreach ($files as $index => $file) {
                $stored[] = $this->attachmentFiles->store($file, $interactionId) + [
                    'description' => $descriptions[$index] ?? null,
                ];
            }
        } catch (\Throwable $error) {
            AttachmentBatch::discard($stored);
            throw $error;
        }

        return $stored;
    }

    public function savePreparedInteractionAttachments(int $interactionId, array $stored, int $userId): void
    {
        foreach ($stored as $file) {
            $this->store->addInteractionAttachment([
                'interactionId' => $interactionId,
                'fileName' => $file['name'],
                'fileExtension' => $file['extension'],
                'fileSize' => $file['size'],
                'filePath' => $file['path'],
                'description' => $file['description'],
                'userId' => $userId,
            ]);
            AttachmentBatch::commit($file['uploadId']);
        }
    }

    /**
     * بررسیِ تعداد/نوع/حجم/توضیحاتِ پیوست‌ها بدونِ ذخیره — تا مسیری که تعامل و پیوست را با هم می‌گیرد
     * (ثبتِ تعامل از پروژه) پیش از ثبتِ خودِ تعامل خطا بدهد.
     */
    public function validateInteractionAttachments(array $files, array $descriptions): void
    {
        if (! $files) {
            throw new CrmValidationException('هیچ فایلی برایِ پیوست انتخاب نشده است.');
        }
        if (count($files) > CrmInteractionAttachmentFiles::MAX_FILES) {
            throw new CrmValidationException('در هر بار حداکثر ۱۰ فایل قابلِ پیوست است.');
        }
        foreach ($files as $i => $file) {
            $this->attachmentFiles->validate($file);
            $desc = $descriptions[$i] ?? null;
            if ($desc !== null && ! is_string($desc)) {
                throw new CrmValidationException('توضیحاتِ پیوست نامعتبر است.');
            }
            if ($desc !== null && mb_strlen(trim($desc)) > CrmInteractionAttachmentFiles::MAX_DESCRIPTION) {
                throw new CrmValidationException('توضیحاتِ هر پیوست حداکثر ۱۰۰۰ کاراکتر است.');
            }
        }
    }

    public function applyInteractionAttachmentChanges(int $interactionId, int $userId, array $removed, array $edited): void
    {
        $attachments = collect($this->store->getInteractionAttachments($interactionId))->keyBy('InteractionAttachmentID');
        foreach ($edited as $change) {
            $id = (int) $change['id'];
            $file = $attachments->get($id);
            if (!$file || in_array($id, $removed, true)) {
                throw new CrmValidationException('پیوست متعلق به این تعامل نیست.');
            }
            if ($file->Description !== $change['expected']) {
                throw new CrmValidationException('توضیح پیوست تغییر کرده است. صفحه را تازه‌سازی کنید.');
            }
            $result = DB::selectOne('EXEC dbo.sp_Crm_UpdateInteractionAttachmentDescription ?, ?, ?, ?', [
                $interactionId, $id, $change['description'], $userId,
            ]);
            if ((int) ($result->Updated ?? 0) !== 1) {
                throw new CrmValidationException('ذخیرهٔ توضیح پیوست انجام نشد.');
            }
        }
        foreach ($removed as $id) {
            if (!$attachments->has($id)) {
                throw new CrmValidationException('پیوست متعلق به این تعامل نیست.');
            }
            $this->deleteInteractionAttachment($id, $userId, $interactionId);
        }
    }

    /** حذفِ قطعی: اول ردیف (SP)، بعد فایلِ فیزیکی. */
    public function deleteInteractionAttachment(int $attachmentId, int $userId, ?int $interactionId = null): object
    {
        return DB::transaction(function () use ($attachmentId, $userId, $interactionId) {
            $result = $this->store->deleteInteractionAttachment($attachmentId, $userId, $interactionId);
            AttachmentBatch::afterDeletion('crm-interaction', $userId, (int) $result->InteractionID, [$attachmentId],
                CrmInteractionAttachmentFiles::DISK, $result->FilePath ?? null);
            unset($result->FilePath);

            return $result;
        });
    }

    /** مسیرِ داخلی فقط برایِ Routeِ دانلود. @return array{path: string, name: string}|null */
    public function getInteractionAttachmentFile(int $attachmentId): ?array
    {
        $row = $this->store->getInteractionAttachments(null, null, null, $attachmentId)[0] ?? null;
        if (! $row || ! $this->attachmentFiles->exists($row->FilePath)) {
            return null;
        }

        return ['path' => $row->FilePath, 'name' => $row->FileName];
    }

    /* ---------- تصاویرِ طرف‌حساب (CrmPartyImages — Gallery؛ بدونِ ارتباط با پیوستِ تعاملات/لوگویِ برند) ---------- */

    public function listPartyImages(int $partyId): array
    {
        return array_map(fn (object $row) => $this->partyImageFiles->present($row), $this->store->getPartyImages($partyId));
    }

    /**
     * افزودنِ یک یا چند تصویر: اول همهٔ فایل‌ها بررسی می‌شوند (فرمت/حجم/MIMEِ واقعی/ابعاد)،
     * بعد رویِ دیسک ذخیره و ردیف‌ها در یک تراکنش ثبت می‌شوند؛ هر خطا → Rollbackِ همهٔ ردیف‌ها
     * و حذفِ همهٔ فایل‌هایِ همین درخواست (هم‌الگو با addInteractionAttachments).
     *
     * @param  array<int, mixed>  $files
     * @param  array<int, mixed>  $descriptions  هم‌اندیس با $files — هر توضیح دقیقاً به همان تصویر متصل می‌شود
     */
    public function addPartyImages(int $partyId, array $files, array $descriptions, int $userId): int
    {
        if (! $files) {
            throw new CrmValidationException('هیچ تصویری برایِ افزودن انتخاب نشده است.');
        }
        if (count($files) > CrmPartyImageFiles::MAX_FILES) {
            throw new CrmValidationException('در هر بار حداکثر ۱۰ تصویر قابلِ افزودن است.');
        }
        foreach ($files as $i => $file) {
            $this->partyImageFiles->validate($file);
            $desc = $descriptions[$i] ?? null;
            if ($desc !== null && ! is_string($desc)) {
                throw new CrmValidationException('توضیحاتِ تصویر نامعتبر است.');
            }
            if ($desc !== null && mb_strlen(trim($desc)) > CrmPartyImageFiles::MAX_DESCRIPTION) {
                throw new CrmValidationException('توضیحاتِ هر تصویر حداکثر ۵۰۰ کاراکتر است.');
            }
        }

        $descriptions = AttachmentBatch::descriptionsFor($files, $descriptions);
        $stored = [];
        try {
            foreach ($files as $index => $file) {
                $stored[$index] = $this->partyImageFiles->store($file, $partyId);
            }

            DB::transaction(function () use ($stored, $descriptions, $partyId, $userId) {
                foreach ($stored as $i => $s) {
                    $this->store->addPartyImage([
                        'partyId' => $partyId,
                        'imagePath' => $s['path'],
                        'imageMimeType' => $s['mime'],
                        'description' => $descriptions[$i] ?? null,
                        'userId' => $userId,
                    ]);
                    AttachmentBatch::commit($s['uploadId']);
                }
            });
        } catch (\Throwable $e) {
            AttachmentBatch::discard($stored);
            throw $e;
        }

        return count($files);
    }

    /** حذفِ منطقی (IsActive=0 در SP) — فایلِ فیزیکی رویِ دیسک دست‌نخورده می‌ماند. */
    public function deletePartyImage(int $partyImageId, int $userId): object
    {
        return $this->store->deletePartyImage($partyImageId, $userId);
    }

    /**
     * ویرایشِ توضیحِ یک تصویر — فقط همین فیلد؛ هیچ ورودیِ دیگری (از جمله PartyID) از
     * درخواست پذیرفته نمی‌شود، پس تصویرِ هدف همیشه دقیقاً همان PartyImageIDِ داده‌شده است
     * (بدونِ امکانِ دستکاری برایِ رسیدن به تصویرِ طرف‌حسابِ دیگر).
     */
    public function updatePartyImageDescription(int $partyImageId, ?string $description, int $userId): object
    {
        if ($description !== null && mb_strlen(trim($description)) > CrmPartyImageFiles::MAX_DESCRIPTION) {
            throw new CrmValidationException('توضیحاتِ تصویر حداکثر ۵۰۰ کاراکتر است.');
        }

        return $this->store->updatePartyImageDescription($partyImageId, $description !== null ? (trim($description) ?: null) : null, $userId);
    }

    /* ---------- اطلاعاتِ تکمیلیِ طرف‌حساب (CrmPartySupplementaryInfo — ۱:۱؛ محلِ فیلدهایِ تکمیلیِ فعلی و آینده) ---------- */

    /** null یعنی هنوز هیچ اطلاعاتِ تکمیلی‌ای برایِ این طرف‌حساب ثبت نشده است. */
    public function getSupplementaryInfo(int $partyId): ?object
    {
        return $this->store->getPartySupplementaryInfo($partyId);
    }

    /**
     * Upsert (یک ردیف برایِ هر طرف‌حساب). قواعدِ «متراژ ≥ ۰» و «نوعِ مالکیتِ غیرفعال فقط اگر
     * همین حالا رویِ همین طرف‌حساب ثبت باشد» در SP بررسی می‌شوند؛ PartyID همیشه از Route می‌آید.
     */
    public function saveSupplementaryInfo(int $partyId, array $input, int $userId): object
    {
        return $this->store->savePartySupplementaryInfo([
            'partyId'         => $partyId,
            'ownershipTypeId' => $input['ownershipTypeId'] ?? null,
            'areaSqm'         => $input['areaSqm'] ?? null,
            'userId'          => $userId,
        ]);
    }

    /** مسیرِ داخلی فقط برایِ Routeِ نمایشِ تصویر؛ فقط تصویرِ فعال. @return array{path: string, mime: string}|null */
    public function getPartyImageFile(int $partyImageId): ?array
    {
        $rows = $this->store->getPartyImages(null, $partyImageId);
        $row = $rows[0] ?? null;
        if (! $row || ! $this->partyImageFiles->exists($row->ImagePath)) {
            return null;
        }

        return ['path' => $row->ImagePath, 'mime' => $row->ImageMimeType];
    }

    /* ---------- فایل‌هایِ پیوستِ طرف‌حساب (CrmPartyAttachments — غیر از تصاویر) ---------- */

    public function listPartyAttachments(int $partyId): array
    {
        return array_map(fn (object $row) => $this->partyAttachmentFiles->present($row), $this->store->getPartyAttachments($partyId));
    }

    /**
     * افزودنِ یک یا چند فایل: اول همهٔ فایل‌ها بررسی می‌شوند، بعد رویِ دیسک ذخیره و ردیف‌ها در یک
     * تراکنش ثبت می‌شوند؛ هر خطا → Rollbackِ همهٔ ردیف‌ها و حذفِ فایل‌هایِ همین درخواست (هم‌الگو با addPartyImages).
     *
     * @param  array<int, mixed>  $files
     */
    public function addPartyAttachments(int $partyId, array $files, int $userId, array $descriptions = []): int
    {
        $descriptions = AttachmentBatch::descriptionsFor($files, $descriptions);
        if (! $files) {
            throw new CrmValidationException('هیچ فایلی برایِ افزودن انتخاب نشده است.');
        }
        if (count($files) > CrmPartyAttachmentFiles::MAX_FILES) {
            throw new CrmValidationException('در هر بار حداکثر ۱۰ فایل قابلِ افزودن است.');
        }
        foreach ($files as $file) {
            $this->partyAttachmentFiles->validate($file);
        }

        $stored = [];
        try {
            foreach ($files as $key => $file) {
                $stored[] = $this->partyAttachmentFiles->store($file, $partyId) + ['description' => $descriptions[$key] ?? null];
            }

            DB::transaction(function () use ($stored, $partyId, $userId) {
                foreach ($stored as $s) {
                    $this->store->addPartyAttachment([
                        'partyId' => $partyId,
                        'fileName' => $s['name'],
                        'fileExtension' => $s['extension'],
                        'fileSize' => $s['size'],
                        'filePath' => $s['path'],
                        'description' => $s['description'],
                        'userId' => $userId,
                    ]);
                    AttachmentBatch::commit($s['uploadId']);
                }
            });
        } catch (\Throwable $e) {
            AttachmentBatch::discard($stored);
            throw $e;
        }

        return count($files);
    }

    /** حذفِ منطقی (IsActive=0 در SP) — فایلِ فیزیکی رویِ دیسک دست‌نخورده می‌ماند. */
    public function deletePartyAttachment(int $partyAttachmentId, int $userId, ?int $partyId = null): object
    {
        return DB::transaction(function () use ($partyAttachmentId, $userId, $partyId) {
            $result = $this->store->deletePartyAttachment($partyAttachmentId, $userId, $partyId);
            AttachmentBatch::afterDeletion('crm-party', $userId, (int) $result->PartyID, [$partyAttachmentId]);

            return $result;
        });
    }

    /** ویرایشِ فقط توضیحِ یک فایل؛ فایلِ هدف همیشه دقیقاً همان PartyAttachmentIDِ داده‌شده است. */
    public function updatePartyAttachmentDescription(int $partyAttachmentId, ?string $description, int $userId): object
    {
        if ($description !== null && mb_strlen(trim($description)) > CrmPartyAttachmentFiles::MAX_DESCRIPTION) {
            throw new CrmValidationException('توضیحاتِ فایل حداکثر ۵۰۰ کاراکتر است.');
        }

        return $this->store->updatePartyAttachmentDescription($partyAttachmentId, $description !== null ? (trim($description) ?: null) : null, $userId);
    }

    /** مسیرِ داخلی و نامِ اصلی فقط برایِ Routeِ دانلود؛ فقط فایلِ فعال. @return array{path: string, name: string}|null */
    public function getPartyAttachmentFile(int $partyAttachmentId): ?array
    {
        $rows = $this->store->getPartyAttachments(null, $partyAttachmentId);
        $row = $rows[0] ?? null;
        if (! $row || ! $this->partyAttachmentFiles->exists($row->FilePath)) {
            return null;
        }

        return ['path' => $row->FilePath, 'name' => $row->FileName];
    }

    /**
     * قواعدِ وضعیت هنگامِ ایجاد (NOTE همیشه DONE، FOLLOWUP همیشه PLANNED، CALL/MEETING فقط
     * PLANNED یا DONE) و اعتبارسنجیِ خودِ نوعِ تعامل، هر دو در sp_Crm_SaveInteraction انجام
     * می‌شود — نوعِ تعامل اکنون Master Data است (CrmInteractionTypes)، نه یک Enumِ ثابتِ PHP،
     * پس SP تنها مرجعِ معتبرِ بررسیِ Code/IsActive است (بدونِ تکرارِ لیست در این لایه).
     * وضعیتِ یک تعاملِ موجود از این مسیر تغییر نمی‌کند (فقط setInteractionStatus).
     */
    public function saveInteraction(array $input, int $userId, bool $projectContractorCreate = false): object
    {
        $status = isset($input['status']) ? strtoupper(trim($input['status'])) : null;
        if (! empty($input['interactionId'])) {
            $status = null;
        }

        return $this->store->saveInteraction([
            'interactionId' => $input['interactionId'] ?? null,
            'interactionTypeId' => $input['interactionTypeId'],
            'partyId' => $input['partyId'] ?? null,
            'personId' => $input['personId'] ?? null,
            'projectId' => $input['projectId'] ?? null,
            'subject' => trim($input['subject'] ?? ''),
            'description' => $input['description'] ?? null,
            'outcome' => $input['outcome'] ?? null,
            'interactionDate' => $input['interactionDate'] ?? null,
            'status' => $status,
            'followUpOfId' => $input['followUpOfId'] ?? null,
            'ownerUserId' => $input['ownerUserId'] ?? null,
            'requestId' => $input['requestId'] ?? null,
            'expectedVersion' => $input['expectedVersion'] ?? null,
            'providedFields' => !empty($input['interactionId']) ? json_encode(array_keys($input), JSON_THROW_ON_ERROR) : null,
            'projectContractorCreate' => (int) $projectContractorCreate,
            'userId' => $userId,
        ]);
    }

    /** پروژه‌هایی که این Party پیمانکارِ فعالِ آن‌هاست — برایِ Selectorِ «مرتبط با پروژه» در فرمِ Interaction */
    public function listProjectsForParty(int $partyId): array
    {
        return $this->store->getProjectsForParty($partyId);
    }

    /**
     * تبِ «پروژه‌ها»ی طرف‌حساب: فقط پروژه‌هایی که کاربر اجازهٔ دیدنشان را دارد (سازنده یا عضو — همان قاعدهٔ فهرستِ پروژه‌ها)؛
     * از بقیه فقط تعداد (بدونِ عنوان یا کد).
     *
     * @return array{items: array, hiddenCount: int}
     */
    public function listPartyProjects(int $partyId, int $userId): array
    {
        return self::visibleProjects($this->store->getPartyProjects($partyId, $userId));
    }

    /** تبِ «پروژه‌ها»ی فردِ مرتبط (پچِ ۱۳۶) — همان قاعدهٔ دیدن؛ از بقیه فقط تعداد */
    public function listPersonProjects(int $personId, int $userId): array
    {
        return self::visibleProjects($this->store->getPersonProjects($personId, $userId));
    }

    /** @return array{items: array, hiddenCount: int} */
    private static function visibleProjects(array $rows): array
    {
        $visible = array_values(array_filter($rows, fn ($r) => (int) $r->CanView === 1));

        return ['items' => $visible, 'hiddenCount' => count($rows) - count($visible)];
    }

    public function setInteractionStatus(int $interactionId, string $status, int $userId): object
    {
        $status = strtoupper(trim($status));
        if (! in_array($status, ['DONE', 'CANCELED'], true)) {
            throw new CrmValidationException('وضعیتِ مقصد فقط می‌تواند «انجام‌شده» یا «لغوشده» باشد.');
        }

        return $this->store->setInteractionStatus($interactionId, $status, $userId);
    }

    public function toggleInteractionActive(int $interactionId, int $userId, ?bool $isActive = null): object
    {
        return $this->store->toggleInteractionActive($interactionId, $userId, $isActive);
    }

    /* ---------- برند (موجودیتِ مستقل) ---------- */

    public function listBrands(?string $search = null, ?bool $isActive = null): array
    {
        return array_map(fn (object $row) => $this->logos->present($row), $this->store->getBrands($search, $isActive));
    }

    public function getBrand(int $brandId): ?object
    {
        $brand = $this->store->getBrand($brandId);

        return $brand ? $this->logos->present($brand) : null;
    }

    /** مسیرِ داخلیِ لوگو فقط برایِ Routeِ استریم — هرگز به Frontend داده نمی‌شود. @return array{path: string, mime: string}|null */
    public function getBrandLogoFile(int $brandId): ?array
    {
        $brand = $this->store->getBrand($brandId);
        if (! $brand || empty($brand->LogoPath) || ! $this->logos->exists($brand->LogoPath)) {
            return null;
        }

        return ['path' => $brand->LogoPath, 'mime' => $brand->LogoMimeType];
    }

    /**
     * لوگو: فایلِ جدید اول رویِ دیسک ذخیره می‌شود، بعد SP؛ اگر SP خطا بدهد فایلِ جدید پاک
     * و فایلِ قبلی دست‌نخورده می‌ماند. بعد از ذخیرهٔ موفق، فایلِ قبلی (OldLogoPath) حذف می‌شود.
     */
    public function saveBrand(array $input, int $userId, ?UploadedFile $logo = null, bool $removeLogo = false): object
    {
        $name = trim($input['name'] ?? '');
        if ($name === '') {
            throw new CrmValidationException('نامِ برند الزامی است.');
        }

        $stored = $logo ? $this->logos->store($logo) : null;
        $setLogo = $stored !== null || $removeLogo;

        try {
            [$result, $retired] = DB::transaction(function () use ($input, $name, $userId, $setLogo, $stored) {
                $result = $this->store->saveBrand([
                    'brandId' => $input['brandId'] ?? null,
                    'name' => $name,
                    'description' => trim($input['description'] ?? '') ?: null,
                    'userId' => $userId,
                    'setLogo' => $setLogo,
                    'logoPath' => $stored['path'] ?? null,
                    'logoMimeType' => $stored['mime'] ?? null,
                ]);
                if ($stored !== null) {
                    AttachmentBatch::commit($stored['uploadId']);
                }

                $oldPath = $result->OldLogoPath ?? null;
                $retired = $setLogo && $oldPath !== ($stored['path'] ?? null)
                    ? AttachmentBatch::retire(CrmBrandLogo::DISK, $oldPath)
                    : null;

                return [$result, $retired];
            });
        } catch (\Throwable $e) {
            AttachmentBatch::discard($stored === null ? [] : [$stored]);
            throw $e;
        }

        if ($retired !== null) {
            DB::afterCommit(fn () => AttachmentBatch::cleanup($retired));
        }
        unset($result->OldLogoPath);

        return $result;
    }

    public function toggleBrandActive(int $brandId, int $userId): object
    {
        return $this->store->toggleBrandActive($brandId, $userId);
    }

    /** طرف‌حساب‌هایی که حداقل یک ردیفِ فعال با این برند دارند (صفحهٔ برند — فقط نمایش). */
    public function listBrandParties(int $brandId): array
    {
        return $this->store->getBrandParties($brandId);
    }

    /* ---------- تعریفِ برند برایِ طرف‌حساب (CrmPartyBrandCategories؛ ارتباطِ داخلیِ CrmPartyBrands خودکار) ---------- */

    public function listPartyBrandCategories(int $partyId): array
    {
        return $this->store->getPartyBrandCategories($partyId, null);
    }

    public function listCommercialBrands(int $partyId, int $actor): array
    {
        return $this->store->getCommercialBrands($partyId, $actor);
    }

    public function customerMarketAssociations(int $partyId, int $actor): ?object
    {
        return $this->store->getCustomerMarketAssociations($partyId, $actor);
    }

    public function commercialAgentCategoryPolicy(int $partyId, int $actor): ?object
    {
        return $this->store->getCommercialAgentCategoryPolicy($partyId, $actor);
    }

    public function supplierCategoryPolicy(int $partyId, int $actor, ?array $preview = null): ?object
    {
        return $this->store->getSupplierCategoryPolicy($partyId, $actor, $preview);
    }

    public function saveSupplierCategoryPolicy(int $partyId, int $actor, array $categories, ?string $version): object
    {
        return $this->store->saveSupplierCategoryPolicy($partyId, $actor, $categories, $version);
    }

    public function saveCommercialAgentCategoryPolicy(int $partyId, array $input, int $actor): object
    {
        return $this->store->saveCommercialAgentCategoryPolicy($partyId, $input, $actor);
    }

    public function saveCustomerMarketAssociations(int $partyId, array $input, int $actor): object
    {
        return $this->store->saveCustomerMarketAssociations($partyId, $input, $actor);
    }

    public function customerPurchasePolicy(int $partyId): ?object
    {
        return $this->store->getCustomerPurchasePolicy($partyId);
    }

    public function saveCustomerPurchasePolicy(int $partyId, array $input, int $actor): object
    {
        return $this->store->saveCustomerPurchasePolicy($partyId, $input, $actor);
    }

    public function saveCommercialBrand(int $partyId, array $input, int $actor): object
    {
        return $this->store->saveCommercialBrand($partyId, $input, $actor);
    }

    public function resolveLegacyCommercialBrands(int $partyId, array $input, int $actor): array
    {
        return $this->store->resolveLegacyCommercialBrands($partyId, $input, $actor);
    }

    public function deleteCommercialBrand(int $partyId, int $partyBrandId, string $version, int $actor): object
    {
        return $this->store->deleteCommercialBrand($partyId, $partyBrandId, $version, $actor);
    }

    /**
     * برند اجباری؛ دسته و تاریخ‌ها اختیاری؛ درصد اجباری با پیش‌فرض ۰. در ویرایش هر پنج مقدار قابلِ تغییر است.
     * اعتبارسنجیِ خوانا در PHP؛ یکتاییِ فعال (Party+Brand+Category، با NULL) و سقفِ ۱۰۰٪ مرجعشان SP است
     * (با sp_getapplock در سطحِ طرف‌حساب، تا درخواست‌هایِ هم‌زمان نتوانند از قواعد عبور کنند).
     */
    public function savePartyBrandCategory(array $input, int $userId): object
    {
        $isEdit = ! empty($input['partyBrandCategoryId']);

        if (! $isEdit && empty($input['partyId'])) {
            throw new CrmValidationException('طرف‌حساب الزامی است.');
        }
        if (empty($input['brandId'])) {
            throw new CrmValidationException('برند الزامی است.');
        }

        $entryDate = ($input['entryDate'] ?? null) ?: null;
        $exitDate = ($input['exitDate'] ?? null) ?: null;
        if ($entryDate && $exitDate && strtotime($exitDate) < strtotime($entryDate)) {
            throw new CrmValidationException('تاریخِ خروج نمی‌تواند قبل از تاریخِ ورود باشد.');
        }

        $percent = $input['sharePercent'] ?? null;
        if ($percent === null || $percent === '') {
            $percent = 0;
        }
        if (! is_numeric($percent)) {
            throw new CrmValidationException('درصد باید عدد باشد.');
        }
        $percent = round((float) $percent, 2);
        if ($percent < 0 || $percent > 100) {
            throw new CrmValidationException('درصد باید بین ۰ تا ۱۰۰ باشد.');
        }

        return $this->store->savePartyBrandCategory([
            'partyBrandCategoryId' => $input['partyBrandCategoryId'] ?? null,
            'partyId' => $isEdit ? null : $input['partyId'],
            'brandId' => (int) $input['brandId'],
            'productCategoryId' => ($input['productCategoryId'] ?? null) ?: null,
            'entryDate' => $entryDate,
            'exitDate' => $exitDate,
            'sharePercent' => $percent,
            'userId' => $userId,
        ]);
    }

    public function togglePartyBrandCategoryActive(int $partyBrandCategoryId, int $userId): object
    {
        return $this->store->togglePartyBrandCategoryActive($partyBrandCategoryId, $userId);
    }

    /* ---------- آدرس ---------- */

    public function listAddresses(?int $partyId = null, ?int $personId = null): array
    {
        return $this->store->getAddresses($partyId, $personId);
    }

    public function saveAddress(array $input, int $userId): object
    {
        $this->assertExactlyOneOwner($input);
        [$latitude, $longitude] = $this->normalizeCoordinates($input['latitude'] ?? null, $input['longitude'] ?? null);

        return $this->store->saveAddress([
            'addressId' => $input['addressId'] ?? null,
            'partyId' => $input['partyId'] ?? null,
            'personId' => $input['personId'] ?? null,
            'addressTitleId' => $input['addressTitleId'],
            'provinceId' => $input['provinceId'],
            'countyId' => $input['countyId'],
            'cityId' => $input['cityId'],
            'neighborhoodId' => $input['neighborhoodId'] ?? null,
            'municipalZoneId' => $input['municipalZoneId'] ?? null,
            'postalCode' => $input['postalCode'] ?? null,
            'addressText' => trim($input['addressText'] ?? ''),
            'plateNumber' => $input['plateNumber'] ?? null,
            'unit' => $input['unit'] ?? null,
            'latitude' => $latitude,
            'longitude' => $longitude,
            'userId' => $userId,
        ]);
    }

    /**
     * مختصاتِ WGS84 آدرس: هر دو خالی یا هر دو مقدار؛ عرض -90..90 و طول -180..180؛ ۶ رقمِ اعشار (DECIMAL(9,6)).
     * همین قواعد در SP و CHECKهایِ جدول هم هست؛ اینجا فقط برایِ پیامِ خوانا.
     *
     * @return array{0: ?float, 1: ?float}
     */
    private function normalizeCoordinates($latitude, $longitude): array
    {
        $latitude = ($latitude === '' ? null : $latitude);
        $longitude = ($longitude === '' ? null : $longitude);

        if ($latitude === null && $longitude === null) {
            return [null, null];
        }
        if ($latitude === null || $longitude === null) {
            throw new CrmValidationException('عرض و طولِ جغرافیایی باید با هم ثبت یا با هم حذف شوند.');
        }
        if (! is_numeric($latitude) || ! is_numeric($longitude)) {
            throw new CrmValidationException('مختصاتِ جغرافیایی باید عددی باشد.');
        }

        $latitude = round((float) $latitude, 6);
        $longitude = round((float) $longitude, 6);
        if ($latitude < -90 || $latitude > 90 || $longitude < -180 || $longitude > 180) {
            throw new CrmValidationException('مختصاتِ جغرافیایی خارج از محدودهٔ معتبر است.');
        }

        return [$latitude, $longitude];
    }

    public function toggleAddressActive(int $addressId, int $userId): object
    {
        return $this->store->toggleAddressActive($addressId, $userId);
    }

    /* ---------- اطلاعاتِ تماس ---------- */

    public function listContacts(?int $partyId = null, ?int $personId = null): array
    {
        return $this->store->getContacts($partyId, $personId);
    }

    public function saveContact(array $input, int $userId): object
    {
        $this->assertExactlyOneOwner($input);

        $value = trim($input['contactValue'] ?? '');
        $type = collect($this->store->getContactTypes())->first(
            fn ($row) => (int) $row->ContactTypeID === (int) $input['contactTypeId'],
        );
        $code = strtoupper(trim((string) ($type->Code ?? '')));
        $name = preg_replace('/[\s\x{200C}]+/u', '', (string) ($type->DisplayName ?? ''));

        if (($code === 'EMAIL' || $name === 'ایمیل') && ! filter_var($value, FILTER_VALIDATE_EMAIL)) {
            throw new CrmValidationException('آدرس ایمیل معتبر نیست. نمونه: name@example.com');
        }

        if ($code === 'WEBSITE' || $name === 'وبسایت') {
            $url = preg_match('~^https?://~i', $value) ? $value : 'https://'.$value;
            $parts = parse_url($url);
            if (! filter_var($url, FILTER_VALIDATE_URL) || ! isset($parts['host'])
                || ! str_contains($parts['host'], '.') || isset($parts['user']) || isset($parts['pass'])) {
                throw new CrmValidationException('آدرس وب‌سایت معتبر نیست. نمونه: example.com یا https://example.com');
            }
        }

        return $this->store->saveContact([
            'contactId' => $input['contactId'] ?? null,
            'partyId' => $input['partyId'] ?? null,
            'personId' => $input['personId'] ?? null,
            'contactTypeId' => $input['contactTypeId'],
            'contactValue' => $value,
            'extension' => $input['extension'] ?? null,
            'description' => $input['description'] ?? null,
            'isPrimary' => (int) ($input['isPrimary'] ?? 0),
            'relatedPersonId' => $input['relatedPersonId'] ?? null,
            'allowDuplicateLandline' => $input['allowDuplicateLandline'] ?? false,
            'userId' => $userId,
        ]);
    }

    public function toggleContactActive(int $contactId, int $userId): object
    {
        return $this->store->toggleContactActive($contactId, $userId);
    }

    /* ---------- شخص ---------- */

    public function listPersons(?string $search = null, ?bool $isActive = null): array
    {
        return $this->store->getPersons($search, $isActive);
    }

    public function getPerson(int $personId): ?object
    {
        return $this->store->getPerson($personId);
    }

    public function savePerson(array $input, int $userId): object
    {
        $identifierNumber = trim($input['identifierNumber'] ?? '') !== ''
            ? preg_replace('/\D/', '', (string) $input['identifierNumber'])
            : null;
        if ($identifierNumber !== null && ! preg_match('/^\d{10}$/', $identifierNumber)) {
            throw new CrmValidationException('کد ملی باید دقیقاً ۱۰ رقم باشد.');
        }

        return $this->store->savePerson([
            'personId' => $input['personId'] ?? null,
            'firstName' => trim($input['firstName'] ?? ''),
            'lastName' => trim($input['lastName'] ?? ''),
            'titleId' => $input['titleId'] ?? null,
            'identifierNumber' => $identifierNumber,
            'identifierDate' => $input['identifierDate'] ?? null,
            'description' => $input['description'] ?? null,
            'userId' => $userId,
            'allowDuplicateName' => ! empty($input['allowDuplicateName']), // کاربر هشدارِ نامِ تکراری را تأیید کرده
            ...$this->cooperationInput($input),
        ]);
    }

    /** کاربرِ متصل به طرف‌حساب/مخاطب (پچِ ۱۲۱) */
    public function setEntityUser(string $entityType, int $entityId, ?int $userId, int $actorId, ?string $userType = null): object
    {
        return $this->store->setEntityUser($entityType, $entityId, $userId, $actorId, $userType);
    }

    /** @return array<int, array{UserID: int, Name: string, UserName: string, UserType: string, CrmLinkName: ?string}> */
    public function linkableUsers(): array
    {
        return array_map(fn ($u) => [
            'UserID' => (int) $u->UserID,
            'Name' => trim((string) ($u->FullName ?? '')) ?: (string) $u->UserName,
            'UserName' => (string) $u->UserName,
            'UserType' => (string) ($u->UserType ?? 'INTERNAL'),
            'CrmLinkName' => $u->CrmLinkName ?? null,
        ], $this->store->linkableUsers());
    }

    /** ثبت/برداشتنِ «قطعِ همکاری» از صفحهٔ اصلیِ طرف‌حساب/مخاطب، بدونِ دست‌زدن به بقیهٔ فیلدها (پچِ ۱۲۰) */
    public function setCooperationEnded(string $entityType, int $entityId, array $input, int $userId): object
    {
        $c = $this->cooperationInput(['cooperationEnded' => (bool) ($input['cooperationEnded'] ?? false)] + $input);

        return $this->store->setCooperationEnded($entityType, $entityId, (bool) $c['cooperationEnded'], $c['cooperationEndedAt'], $userId);
    }

    /**
     * «قطعِ همکاری» (پچِ ۱۱۹) برایِ طرف‌حساب و مخاطب: ارسال‌نشده = بدونِ تغییر؛ true = قطعِ همکاری در تاریخ/ساعتِ داده‌شده؛ false = برقراریِ دوباره.
     *
     * @return array{cooperationEnded: ?bool, cooperationEndedAt: ?string}
     */
    private function cooperationInput(array $input): array
    {
        if (! array_key_exists('cooperationEnded', $input) || $input['cooperationEnded'] === null) {
            return ['cooperationEnded' => null, 'cooperationEndedAt' => null];
        }
        $ended = (bool) $input['cooperationEnded'];
        $at = $ended ? trim((string) ($input['cooperationEndedAt'] ?? '')) : '';
        if ($ended && $at === '') {
            throw new CrmValidationException('تاریخ و ساعتِ قطعِ همکاری الزامی است.');
        }

        return ['cooperationEnded' => $ended, 'cooperationEndedAt' => $ended ? date('Y-m-d H:i:s', strtotime($at)) : null];
    }

    public function togglePersonActive(int $personId, int $userId): object
    {
        return $this->store->togglePersonActive($personId, $userId);
    }

    /* ---------- رابطهٔ طرف‌حساب↔شخص ---------- */

    public function listRelations(int $partyId): array
    {
        return $this->store->getPartyRelations($partyId);
    }

    /** رابطه‌هایِ یک شخص با طرف‌حساب‌ها — نمایشِ دوطرفه از صفحهٔ جزئیاتِ مخاطب. */
    public function listRelationsForPerson(int $personId): array
    {
        return $this->store->getPersonRelations($personId);
    }

    /** @return int[] */
    public function getRelationRoleIds(int $relationId): array
    {
        return $this->store->getRelationRoleIds($relationId);
    }

    /** @return int[] */
    public function getRelationPositionIds(int $relationId): array
    {
        return $this->store->getRelationPositionIds($relationId);
    }

    /**
     * ذخیرهٔ رابطه + جایگزینیِ کاملِ نقش‌ها (و سمت‌ها، اگر positionIds ارسال شده باشد) در یک تراکنش — چون UI این دو را
     * یک عملیاتِ واحد می‌بیند (فرمِ «مخاطب» با چندین نقشِ هم‌زمان).
     *
     * @param  int[]  $roleIds
     */
    public function saveRelationWithRoles(array $input, array $roleIds, int $userId): object
    {
        return DB::transaction(function () use ($input, $roleIds, $userId) {
            $res = $this->store->saveRelation([
                'relationId' => $input['relationId'] ?? null,
                'partyId' => $input['partyId'],
                'personId' => $input['personId'],
                // ستونِ قدیمیِ تک‌مقداری: اولین سمتِ انتخاب‌شده (منبعِ اصلی جدولِ CrmPartyPersonRelationPositions است)
                'positionId' => array_key_exists('positionIds', $input)
                    ? ($input['positionIds'][0] ?? null)
                    : ($input['positionId'] ?? null),
                'isPrimaryContact' => (int) ($input['isPrimaryContact'] ?? 0),
                'userId' => $userId,
            ]);

            $this->store->saveRelationRoles((int) $res->RelationID, $roleIds, $userId);

            if (array_key_exists('positionIds', $input)) {
                $this->store->saveRelationPositions((int) $res->RelationID, array_values($input['positionIds'] ?? []), $userId);
            } elseif (! empty($input['positionId'])) {
                $this->store->saveRelationPositions((int) $res->RelationID, [(int) $input['positionId']], $userId);
            }

            return $res;
        });
    }

    public function toggleRelationActive(int $relationId, int $userId): object
    {
        return $this->store->toggleRelationActive($relationId, $userId);
    }
}
