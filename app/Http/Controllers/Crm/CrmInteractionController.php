<?php

namespace App\Http\Controllers\Crm;

use App\Services\AttachmentDownload;
use App\Services\AttachmentBatch;

use App\Services\Crm\CrmPartyService;
use App\Services\Crm\CrmPersonLabel;
use App\Services\Crm\Exceptions\CrmValidationException;
use App\Services\Crm\Support\CrmInteractionAttachmentFiles;
use App\Services\GlobalSearch\PersianNormalizer;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;

/**
 * ثبت و ویرایش تعامل برای طرف‌حساب و فرد مرتبط؛ سوابق قدیمی در هر دو صفحه قابل مشاهده‌اند.
 * (CrmInteractionAttachments؛ مشاهده/دانلود با CRM_VIEW، افزودن/حذف با CRM_MANAGE_PARTIES).
 */
class CrmInteractionController extends CrmApiController
{
    private const PERM_MANAGE = 'CRM_MANAGE_PARTIES';

    public function updateAttachmentDescription(Request $request, int $interactionId, int $attachmentId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $input = $request->validate(['description' => 'nullable|string|max:1000']);
        $result = DB::selectOne('EXEC dbo.sp_Crm_UpdateInteractionAttachmentDescription ?, ?, ?, ?', [
            $interactionId, $attachmentId, $input['description'] ?? null, $this->actorId(),
        ]);
        $updated = (int) ($result->Updated ?? 0) === 1;

        return response()->json([
            'success' => $updated,
            'message' => $updated ? 'توضیح پیوست ویرایش شد.' : 'پیوست این تعامل یافت نشد.',
        ], $updated ? 200 : 404);
    }

    public function __construct(private CrmPartyService $parties)
    {
    }

    public function index(Request $request)
    {
        $this->authorizeCrm('CRM_VIEW');
        $validated = $request->validate([
            'partyId' => 'nullable|integer',
            'personId' => 'nullable|integer',
            'interactionTypeId' => 'nullable|integer',
            'status' => 'nullable|string|max:20',
            'projectId' => 'nullable|integer|min:1',
        ]);
        if (isset($validated['projectId'])) {
            $projects = DB::select('EXEC dbo.sp_GetProjects @UserID = ?', [$this->actorId()]);
            abort_unless(collect($projects)->contains(fn ($project) => (int) $project->ProjectID === (int) $validated['projectId']), 403);
        }

        return $this->runCrm(fn () => ['items' => $this->parties->listInteractions(
            $validated['partyId'] ?? null,
            $validated['personId'] ?? null,
            $validated['interactionTypeId'] ?? null,
            $validated['status'] ?? null,
            $validated['projectId'] ?? null,
        )]);
    }

    public function store(Request $request)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $multipart = null;
        if ($request->has('interaction')) {
            $multipart = $request->validate([
                'interaction' => 'required|json',
                'attachments' => 'sometimes|array|max:10',
                'attachments.*' => 'required|file',
                'descriptions' => 'sometimes|array|max:10',
                'descriptions.*' => 'nullable|string|max:1000',
                'removedAttachmentIds' => 'sometimes|array|max:100',
                'removedAttachmentIds.*' => 'required|integer|min:1|distinct',
                'editedAttachments' => 'sometimes|array|max:100',
                'editedAttachments.*' => 'required|array:id,description,expected',
                'editedAttachments.*.id' => 'required|integer|min:1|distinct',
                'editedAttachments.*.description' => 'present|nullable|string|max:1000',
                'editedAttachments.*.expected' => 'present|nullable|string|max:1000',
            ]);
            $payload = json_decode($multipart['interaction'], true, flags: JSON_THROW_ON_ERROR);
            abort_unless(is_array($payload) && !array_is_list($payload), 422, 'اطلاعات تعامل معتبر نیست.');
            $request->merge($payload);
        }

        $validated = $request->validate([
            'interactionId' => 'nullable|integer|exists:CrmInteractions,InteractionID',
            'interactionTypeId' => 'required|integer|exists:CrmInteractionTypes,InteractionTypeID',
            'partyId' => 'required|integer|min:1',
            'personId' => 'required|integer|min:1',
            'projectId' => 'nullable|integer|exists:Projects,ProjectID',
            'subject' => 'nullable|string|max:200',
            'description' => 'nullable|string',
            'outcome' => 'nullable|string',
            'interactionDate' => 'nullable|date',
            'status' => 'nullable|string|max:20',
            'followUpOfId' => 'nullable|integer|exists:CrmInteractions,InteractionID',
            'ownerUserId' => 'nullable|integer|exists:Users,UserID',
            'requestId' => 'nullable|uuid',
            'expectedVersion' => 'nullable|date',
            'followUp' => 'sometimes|array:interactionTypeId,subject,description,interactionDate,requestId',
            'followUp.interactionTypeId' => 'required_with:followUp|integer',
            'followUp.subject' => 'required_with:followUp|string|max:200',
            'followUp.description' => 'nullable|string',
            'followUp.interactionDate' => 'required_with:followUp|date',
            'followUp.requestId' => 'required_with:followUp|uuid|different:requestId',
        ], [
            'partyId.required' => 'انتخاب طرف‌حساب الزامی است.',
            'personId.required' => 'انتخاب فرد مرتبط الزامی است.',
            'partyId.integer' => 'طرف‌حساب انتخاب‌شده معتبر نیست.',
            'partyId.min' => 'طرف‌حساب انتخاب‌شده معتبر نیست.',
            'personId.integer' => 'فرد مرتبط انتخاب‌شده معتبر نیست.',
            'personId.min' => 'فرد مرتبط انتخاب‌شده معتبر نیست.',
        ]);

        return $this->runCrm(function () use ($request, $validated, $multipart) {
            $actor = $this->actorId();
            $partyId = (int) $validated['partyId'];
            $personId = (int) $validated['personId'];
            $related = collect($this->parties->listRelations($partyId))->contains(
                fn ($relation) => (int) $relation->IsActive === 1 && (int) $relation->PersonID === $personId
            );
            if (!$related) {
                throw new CrmValidationException('فرد انتخاب‌شده با این طرف‌حساب ارتباط معتبر ندارد.');
            }
            if (!isset($validated['followUp']) && $multipart === null) {
                $res = $this->parties->saveInteraction($validated, $actor);

                return ['message' => $res->Message ?? 'تعامل ذخیره شد.', 'interactionId' => (int) $res->InteractionID];
            }
            if (isset($validated['followUp']) && (isset($validated['interactionId']) || !isset($validated['requestId']))) {
                throw new CrmValidationException('پیگیری همراه باید در درخواست ثبت تعامل جدید ارسال شود.');
            }
            $files = $multipart['attachments'] ?? [];
            $descriptions = AttachmentBatch::descriptionsFor($files, $multipart['descriptions'] ?? []);
            $removed = array_map('intval', $multipart['removedAttachmentIds'] ?? []);
            if ($removed) {
                AttachmentBatch::authorizeDeletion($request->user());
            }
            $edited = $multipart['editedAttachments'] ?? [];
            if (($removed || $edited) && empty($validated['interactionId'])) {
                throw new CrmValidationException('تغییر پیوست قبلی فقط هنگام ویرایش تعامل مجاز است.');
            }
            if ($files && empty($validated['interactionId']) && empty($validated['requestId'])) {
                throw new CrmValidationException('شناسهٔ درخواست برای ثبت تعامل همراه پیوست لازم است.');
            }
            $prepared = $files ? $this->parties->prepareInteractionAttachments($files, $descriptions) : [];
            try {
                $res = DB::transaction(function () use ($validated, $actor, $prepared, $removed, $edited) {
                    $interaction = $this->parties->saveInteraction($validated, $actor);
                    $interactionId = (int) $interaction->InteractionID;
                    if (isset($validated['followUp'])) {
                        $this->parties->saveInteraction($validated['followUp'] + [
                            ...array_intersect_key($validated, array_flip(['partyId', 'personId', 'projectId', 'ownerUserId'])),
                            'followUpOfId' => $interactionId,
                        ], $actor);
                    }
                    // The save procedure identifies a replay by its existing success message.
                    if ($prepared && ($interaction->Message ?? '') === 'تعامل قبلاً ثبت شده است.') {
                        AttachmentBatch::scheduleDiscard($prepared);
                        DB::afterCommit(fn () => AttachmentBatch::discard($prepared, alreadyScheduled: true));
                    } else {
                        $this->parties->savePreparedInteractionAttachments($interactionId, $prepared, $actor);
                    }
                    if ($removed || $edited) {
                        $this->parties->applyInteractionAttachmentChanges($interactionId, $actor, $removed, $edited);
                    }

                    return $interaction;
                });
            } catch (\Throwable $error) {
                AttachmentBatch::discard($prepared);
                throw $error;
            }

            return ['message' => $res->Message ?? 'تعامل ذخیره شد.', 'interactionId' => (int) $res->InteractionID];
        });
    }

    public function relatedPersonOptions(Request $request, int $partyId, PersianNormalizer $normalizer)
    {
        $this->authorizeCrm('CRM_VIEW');
        $input = $request->validate(['search' => 'nullable|string|max:200']);
        $search = $normalizer->normalize($input['search'] ?? '');

        return $this->runCrm(function () use ($partyId, $normalizer, $search) {
            $items = [];
            $limit = $search === '' ? 5 : 50;
            foreach ($this->parties->listRelations($partyId) as $relation) {
                if ((int) $relation->IsActive !== 1 || isset($items[$relation->PersonID])) {
                    continue;
                }
                $label = CrmPersonLabel::format($relation->PersonName, $relation->PersonTitleName ?? null);
                if ($search !== '' && !str_contains($normalizer->normalize($label), $search)
                    && !str_contains($normalizer->normalize($relation->PersonName), $search)
                    && !str_contains((string) $relation->PersonID, $search)) {
                    continue;
                }
                $items[$relation->PersonID] = ['value' => (int) $relation->PersonID, 'label' => $label];
                if (count($items) >= $limit) {
                    break;
                }
            }

            return ['items' => array_values($items)];
        });
    }

    /**
     * GET crm/parties/{partyId}/projects — پروژه‌های قابل انتخاب برای تعامل، بر اساس پیمانکاری فعال طرف‌حساب.
     */
    public function projectsForParty(int $partyId)
    {
        $this->authorizeCrm('CRM_VIEW');

        return $this->runCrm(fn () => ['items' => $this->parties->listProjectsForParty($partyId)]);
    }

    public function setStatus(Request $request, int $interactionId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        $validated = $request->validate(['status' => 'nullable|string|max:20']);

        return $this->runCrm(function () use ($interactionId, $validated) {
            $res = $this->parties->setInteractionStatus($interactionId, $validated['status'] ?? '', $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ تعامل تغییر کرد.'];
        });
    }

    public function toggleActive(Request $request, int $interactionId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        $validated = $request->validate(['isActive' => 'sometimes|boolean']);

        return $this->runCrm(function () use ($interactionId, $validated) {
            $res = $this->parties->toggleInteractionActive($interactionId, $this->actorId(), $validated['isActive'] ?? null);

            return ['message' => $res->Message ?? 'وضعیتِ تعامل تغییر کرد.'];
        });
    }

    /**
     * POST crm/interactions/{interactionId}/attachments — multipart: attachments[] + descriptions[] (هم‌اندیس).
     * بررسیِ کامل (تعداد/حجم/نوع) با پیامِ فارسی در سرویس انجام می‌شود.
     */
    public function storeAttachments(Request $request, int $interactionId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);

        return $this->runCrm(function () use ($request, $interactionId) {
            $files = $request->file('attachments');
            $descriptions = $request->input('descriptions', []);
            if (! is_array($files)) {
                throw new CrmValidationException('هیچ فایلی برایِ پیوست انتخاب نشده است.');
            }
            if (! is_array($descriptions)) {
                throw new CrmValidationException('توضیحاتِ پیوست نامعتبر است.');
            }

            $count = $this->parties->addInteractionAttachments($interactionId, $files, $descriptions, $this->actorId());

            return ['message' => $count > 1 ? "{$count} پیوست ثبت شد." : 'پیوست ثبت شد.'];
        });
    }

    /** POST crm/interaction-attachments/{attachmentId}/delete — حذفِ قطعیِ ردیف و فایل. */
    public function destroyAttachment(Request $request, int $attachmentId)
    {
        $this->authorizeCrm(self::PERM_MANAGE);
        AttachmentBatch::authorizeDeletion($request->user());
        $parent = $request->validate(['interactionId' => 'sometimes|integer|min:1|max:2147483647'])['interactionId'] ?? null;

        return $this->runCrm(function () use ($attachmentId, $parent) {
            $res = $this->parties->deleteInteractionAttachment($attachmentId, $this->actorId(), $parent);

            return ['message' => $res->Message ?? 'پیوست حذف شد.'];
        });
    }

    /** GET crm/interaction-attachments/{attachmentId}/download — استریم از Private Disk با نامِ اصلیِ فایل (همیشه attachment). */
    public function downloadAttachment(int $attachmentId)
    {
        $this->authorizeCrm('CRM_VIEW');

        $file = $this->parties->getInteractionAttachmentFile($attachmentId);
        abort_if(! $file, 404, 'پیوست یافت نشد.');

        return AttachmentDownload::open(CrmInteractionAttachmentFiles::DISK, $file['path'], $file['name'], [
            'Content-Type' => 'application/octet-stream',
            'X-Content-Type-Options' => 'nosniff',
            'Cache-Control' => 'private, no-store',
            'Content-Security-Policy' => "default-src 'none'",
        ], 'attachment');
    }
}
