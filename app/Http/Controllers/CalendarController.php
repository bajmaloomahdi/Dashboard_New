<?php

namespace App\Http\Controllers;

use App\Services\RequestPermissions;

use App\Services\AttachmentBatch;
use App\Services\AttachmentDownload;

use App\Services\Calendar\CalendarAttachmentFiles;
use App\Services\Calendar\CalendarOccurrenceStatuses;
use App\Services\Calendar\CalendarReminderRoller;
use App\Services\Calendar\JalaliRecurrence;
use App\Services\Calendar\ReminderContent;
use App\Services\Crm\CrmPersonLabel;
use App\Services\Crm\CrmPartyService;
use App\Services\GlobalSearch\PersianNormalizer;
use Carbon\Carbon;
use Illuminate\Http\Exceptions\HttpResponseException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

class CalendarController extends Controller
{
    private const ENTITY_TYPE = 'CALENDAR_EVENT';
    private const REMINDER_OFFSETS = [0, 5, 10, 15, 30, 60, 1440];
    private const UNRELATED_REMINDER_MESSAGE = 'یادآوری فقط برایِ مالک و شرکت‌کنندگانِ همین رویداد قابلِ تنظیم است.';
    private const UNIT_FORBIDDEN_MESSAGE = 'اجازهٔ ثبتِ رویداد در تقویمِ این واحد را ندارید.';
    private const RECURRENCE_END_MESSAGE = 'پایانِ تکرار نمی‌تواند پیش از تاریخِ شروعِ رویداد باشد.';
    /** وضعیت‌هایِ رویداد: ثبت شده، لغو شده، انجام شده (پچِ ۱۱۶)؛ TENTATIVE فقط برایِ سازگاریِ داده‌هایِ قدیمی */
    private const EVENT_STATUSES = 'CONFIRMED,TENTATIVE,CANCELLED,DONE';
    private const UNIT_PRIVATE_MESSAGE = 'رویدادِ تقویمِ واحد نمی‌تواند خصوصی باشد.';

    /**
     * کش‌هایِ درخواستی بر اساسِ UserID (نه یک مقدارِ واحد): Laravel ممکن است همین نمونهٔ Controller را برایِ
     * درخواست‌هایِ بعدی هم به کار ببرد (مثلاً در آزمون‌ها)؛ کشِ بی‌کلید دسترسیِ کاربرِ قبلی را برمی‌گرداند.
     *
     * @var array<int, array>
     */
    private array $unitsCache = [];

    // ================= صفحات و لیست‌ها =================

    /**
     * صفحه‌ی اصلی تقویم (Inertia). با ?userId=... تقویمِ کاربرِ دیگر به‌صورتِ فقط‌خواندنی دیده می‌شود:
     * با CALENDAR_VIEW_OTHERS یا اشتراکِ READ (جزئیات) / FREEBUSY (فقط مشغول) — سطح از sp_Calendar_GetAccess.
     */
    public function index(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $selfId = Auth::id();
        $targetUserId = (int) ($request->input('userId') ?: $selfId);
        $isOther = $targetUserId !== $selfId;
        $access = $isOther ? $this->calendarAccess($targetUserId) : 'OWNER';

        if ($access === 'NONE') {
            abort(403, 'شما اجازه‌ی مشاهده‌ی تقویم این کاربر را ندارید.');
        }

        $from = Carbon::now()->startOfMonth()->subDays(7);
        $to = Carbon::now()->endOfMonth()->addDays(7);

        $events = $this->forViewer($this->fetchOccurrences($targetUserId, $from, $to), $access);
        $users = DB::select('EXEC sp_GetUsers @SearchText = NULL, @IsActive = 1');
        $newEventProject = filter_var($request->query('newEventProject'), FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
        if ($newEventProject && !$isOther && $this->userCan('CALENDAR_CREATE')) {
            $projects = DB::select('EXEC dbo.sp_GetProjects @UserID = ?', [$selfId]);
            $newEventProject = collect($projects)->contains(fn ($project) => (int) $project->ProjectID === $newEventProject)
                ? $newEventProject : null;
        } else {
            $newEventProject = null;
        }

        $canViewOthers = $this->userCan('CALENDAR_VIEW_OTHERS');
        $targetUser = collect($users)->firstWhere('UserID', $targetUserId);

        return Inertia::render('Calendar/Index', [
            'initialEvents'   => $this->withAttendeeNames($events),
            'initialFrom'     => $from->toDateString(),
            'initialTo'       => $to->toDateString(),
            'users'           => $users,
            'reminderOptions' => $this->reminderOptionsList(),
            'permissions'     => $this->calendarPermissions(),
            'viewingUserId'   => $targetUserId,
            'viewingUserName' => $targetUser->FullName ?? null,
            'viewingAccess'   => $access,
            'isReadOnly'      => $isOther,
            'viewableUsers'   => $canViewOthers ? $users : [],
            'currentUserId'   => $selfId,
            'colorPalette'    => json_decode(DB::selectOne(
                'EXEC dbo.sp_UserCalendarColorPreferences_Get @UserID = ?', [$selfId]
            )->Palette ?? '{}'),
            // پچِ ۱۳۸ — وصل کردنِ طرف‌حساب/فردِ مرتبط به رویداد فقط با CRM_VIEW
            'canLinkCrm'      => $this->userCan('CRM_VIEW'),
            'newEventProject' => $newEventProject,
        ]);
    }

    public function saveColorPalette(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $validated = $request->validate([
            'customColors' => ['present', 'array', 'max:16'],
            'customColors.*' => ['required', 'string', 'distinct', 'regex:/^#[0-9a-f]{6}$/D'],
            'colorNames' => ['present', 'array', 'max:64'],
            'colorNames.*' => ['required', 'string', 'max:30'],
        ]);
        foreach (array_keys($validated['colorNames']) as $color) {
            abort_unless(preg_match('/^#[0-9a-f]{6}$/D', (string) $color), 422);
        }
        $palette = json_encode([
            'customColors' => array_values($validated['customColors']),
            'colorNames' => (object) $validated['colorNames'],
        ], JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
        abort_if(strlen(mb_convert_encoding($palette, 'UTF-16LE', 'UTF-8')) > 8000, 422);
        DB::statement('EXEC dbo.sp_UserCalendarColorPreferences_Save @UserID = ?, @Palette = ?', [Auth::id(), $palette]);

        return response()->json(['success' => true]);
    }

    /**
     * لیست رویدادهای یک بازه (JSON). تقویمِ دیگری فقط با سطحِ دسترسیِ مجاز؛
     * FREEBUSY = پنهان‌سازیِ کاملِ جزئیات در همین سرور (هیچ عنوان/توضیح/نام/شناسه‌ای به مرورگر نمی‌رسد).
     */
    public function events(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $validated = $request->validate([
            'from'   => 'required|date',
            'to'     => 'required|date',
            'userId' => 'nullable|integer',
        ]);

        $selfId = Auth::id();
        $targetUserId = (int) ($validated['userId'] ?? $selfId);
        $access = $targetUserId === $selfId ? 'OWNER' : $this->calendarAccess($targetUserId);
        if ($access === 'NONE') {
            return response()->json(['message' => 'دسترسی مجاز نیست.'], 403);
        }

        $from = Carbon::parse($validated['from'])->startOfDay();
        $to = Carbon::parse($validated['to'])->endOfDay();
        $events = $this->fetchOccurrences($targetUserId, $from, $to);

        return response()->json([
            'events' => $this->withAttendeeNames($this->forViewer($events, $access)),
            'access' => $access,
        ]);
    }

    /** رویدادهایِ تقویمِ یک واحد (فقط عضوِ مستقیمِ فعال یا دارندهٔ CALENDAR_VIEW_OTHERS؛ SP هم دوباره بررسی می‌کند) */
    public function unitEvents(Request $request, int $unitId)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $validated = $request->validate(['from' => 'required|date', 'to' => 'required|date']);

        $isMember = collect($this->myUnits())->contains(fn ($u) => (int) $u->UnitID === $unitId);
        if (!$isMember && !$this->userCan('CALENDAR_VIEW_OTHERS')) {
            return response()->json(['message' => 'دسترسی مجاز نیست.'], 403);
        }

        $from = Carbon::parse($validated['from'])->startOfDay();
        $to = Carbon::parse($validated['to'])->endOfDay();
        try {
            $rows = DB::select(
                'EXEC sp_GetUnitCalendarEvents @UnitID = ?, @UserID = ?, @FromDate = ?, @ToDate = ?',
                [$unitId, Auth::id(), $from->toDateTimeString(), $to->toDateTimeString()]
            );
        } catch (\Illuminate\Database\QueryException $e) {
            // SP در صورتِ نبودِ دسترسی (لایهٔ دوم) هیچ مجموعهٔ نتیجه‌ای برنمی‌گرداند
            if (!str_contains($e->getMessage(), 'contains no fields')) {
                throw $e;
            }
            return response()->json(['message' => 'دسترسی مجاز نیست.'], 403);
        }

        return response()->json(['events' => $this->withAttendeeNames($this->expandRows($rows, $from, $to))]);
    }

    /** منابعِ تقویم برایِ پنلِ «تقویم‌ها»: اشتراک‌گذاشته‌شده با من + واحدهایِ من (عضویتِ مستقیم) */
    public function sources()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json([
            'shared'   => DB::select('EXEC sp_Calendar_GetSharedWithMe @UserID = ?', [Auth::id()]),
            'units'    => $this->myUnits(),
            'canShare' => $this->userCan('CALENDAR_SHARE'),
        ]);
    }

    // ================= اشتراکِ تقویمِ شخصی =================

    public function shares()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json(['shares' => DB::select('EXEC sp_Calendar_GetShares @OwnerUserID = ?', [Auth::id()])]);
    }

    public function storeShare(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_SHARE');
        $validated = $request->validate([
            'SharedWithUserID' => 'required|integer',
            'AccessLevel'      => 'required|in:FREEBUSY,READ', // ویرایشِ به نمایندگی عمداً نیست
        ]);

        $r = DB::selectOne(
            'EXEC sp_Calendar_SaveShare @OwnerUserID = ?, @SharedWithUserID = ?, @AccessLevel = ?, @ByUserID = ?',
            [Auth::id(), (int) $validated['SharedWithUserID'], $validated['AccessLevel'], Auth::id()]
        );
        $ok = (int) ($r->Success ?? 0) === 1;

        return response()->json([
            'success' => $ok,
            'message' => (string) ($r->Message ?? ''),
            'shareId' => isset($r->CalendarShareID) ? (int) $r->CalendarShareID : null,
        ], $ok ? 200 : 422);
    }

    public function destroyShare(int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $r = DB::selectOne('EXEC sp_Calendar_RemoveShare @OwnerUserID = ?, @CalendarShareID = ?, @ByUserID = ?', [Auth::id(), $id, Auth::id()]);
        $ok = (int) ($r->Success ?? 0) === 1;

        return response()->json(['success' => $ok, 'message' => (string) ($r->Message ?? '')], $ok ? 200 : 404);
    }

    /** جزئیات یک رویداد (JSON) */
    public function show(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $occurrenceStart = $request->validate(['occurrence' => 'nullable|date'])['occurrence'] ?? null;

        $rows = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
        $event = $rows[0] ?? null;

        // رویدادِ خصوصی فقط برایِ سازنده/مالک/شرکت‌کنندهٔ فعال (SP هم برایِ بقیه ردیفی برنمی‌گرداند)
        if (!$event || ((int) ($event->IsPrivate ?? 0) === 1 && !in_array($event->MyRelation ?? 'NONE', ['CREATOR', 'OWNER', 'ATTENDEE'], true))) {
            return response()->json(['message' => 'رویداد یافت نشد.'], 404);
        }

        $links = collect(DB::select('EXEC dbo.sp_Calendar_GetEventLinks @EventID = ?', [$id]));
        $managedByCrm = $links->contains('LinkType', 'CRM_INTERACTION');
        abort_if($managedByCrm && !$this->canViewCrmFollowUps(), 404, 'رویداد یافت نشد.');
        $attendees = DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$id]);
        if (!$this->hasEventDetailAccess($event, $attendees, $managedByCrm)) {
            return response()->json(['message' => 'دسترسی مجاز نیست.'], 403);
        }
        $reminder = $this->getMyReminder($id);

        // یادآوریِ هر شرکت‌کننده شخصی است؛ فقط مدیرِ رویداد (برایِ فرمِ ویرایش) یا خودِ آن کاربر آن را می‌بیند.
        if ((int) ($event->CanManage ?? 0) !== 1) {
            foreach ($attendees as $attendee) {
                if ((int) $attendee->UserID !== (int) Auth::id()) {
                    $attendee->ReminderOffsetMinutes = null;
                }
            }
        }

        $seriesStart = $event->StartDateTime;
        $seriesSchedule = [
            'start' => $event->StartDateTime,
            'end' => $event->EndDateTime,
            'allDay' => (bool) $event->IsAllDay,
            'color' => $event->Color,
        ];
        $activityStart = $this->activityOccurrence($request, $id, $event);
        if ($activityStart !== null) {
            $occurrenceStart = $activityStart;
            $original = Carbon::parse($occurrenceStart);
            $edit = $this->occurrenceEdits([$id])[$id][$original->toDateTimeString()] ?? null;
            if ($edit) {
                $this->applyOccurrenceEdit($event, $edit);
            } else {
                $duration = Carbon::parse($event->EndDateTime)->diffInSeconds(Carbon::parse($event->StartDateTime), true);
                $event->StartDateTime = $original->toDateTimeString();
                $event->EndDateTime = $original->copy()->addSeconds($duration)->toDateTimeString();
            }
        }

        // پچِ ۱۲۷: وضعیتِ همان وقوعی که باز شده (اگر جدا ثبت شده باشد؛ وگرنه وضعیتِ سری)
        $occurrenceStatus = null;
        if (($event->RecurrenceType ?? 'NONE') !== 'NONE') {
            $key = $this->occurrenceKey($occurrenceStart, $event);
            $occurrenceStatus = CalendarOccurrenceStatuses::forEvents([$id])[$id][$key] ?? $event->Status;
        }

        return response()->json([
            'event'                 => $event,
            'attendees'             => $attendees,
            'reminderOffsetMinutes' => $reminder,
            'attachments'           => $this->eventAttachments($id, $activityStart),
            'activityOriginalStart' => $activityStart,
            'sharedSeriesActivity'  => $activityStart !== null ? [
                'attachments' => $this->eventAttachments($id, legacySeriesOnly: true),
                'comments' => $this->userCan('CALENDAR_COMMENT_VIEW') ? $this->eventComments($id, legacySeriesOnly: true) : [],
            ] : null,
            'links'                 => $this->eventLinks($links),
            'managedByCrm'          => $managedByCrm,
            'canDeleteEventAttachments' => !$managedByCrm && $this->canDeleteEventAttachments($request, $event),
            'occurrenceStatus'      => $occurrenceStatus,
            'seriesStart'           => $seriesStart,
            'seriesSchedule'        => $seriesSchedule,
            'projectDeadlineID'     => $this->deadlineProjectId($id),
        ]);
    }

    // ================= ضمیمه‌هایِ رویداد (پچِ ۱۱۷) =================

    /** ضمیمه‌هایِ فعالِ رویداد با آدرسِ دانلود (مسیرِ فیزیکی هرگز به مرورگر نمی‌رود) */
    private function activityOccurrence(Request $request, int $id, ?object $event = null, bool $required = false, string $field = 'occurrence'): ?string
    {
        $start = $request->validate([$field => 'nullable|date'])[$field] ?? null;
        $event ??= DB::selectOne('EXEC dbo.sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
        abort_unless($event, 404, 'رویداد یافت نشد.');
        if (($event->RecurrenceType ?? 'NONE') === 'NONE') {
            abort_if($required && $start !== null, 422, 'این رویداد تکرارشونده نیست.');
            return null;
        }

        abort_if($required && $start === null, 422, 'کلید وقوع رویداد الزامی است.');
        if ($start === null) {
            $master = Carbon::parse($event->StartDateTime);
            $first = JalaliRecurrence::next($master, $event->RecurrenceType, (int) $event->RecurrenceInterval,
                $master, $event->RecurrenceEndDate ? Carbon::parse($event->RecurrenceEndDate)->endOfDay() : null,
                true, JalaliRecurrence::parseWeekDays($event->RecurrenceWeekDays ?? null));
            abort_unless($first, 422, 'این سری وقوع قابل انتخاب ندارد.');

            return $first->toDateTimeString();
        }

        $key = Carbon::parse($start);
        $originalStart = $key->toDateTimeString();
        abort_unless(collect($this->expandRecurrence($event, $key, $key))
            ->contains(fn ($row) => $row->StartDateTime === $originalStart), 422, 'نوبت انتخاب‌شده در این سری وجود ندارد.');

        return $originalStart;
    }

    private function eventAttachments(int $eventId, ?string $originalStart = null, bool $legacySeriesOnly = false): array
    {
        $files = app(CalendarAttachmentFiles::class);

        return array_map(fn ($row) => $files->present($row), DB::select(
            'EXEC dbo.sp_Calendar_GetEventAttachments @EventID = ?, @OriginalStart = ?, @LegacySeriesOnly = ?',
            [$eventId, $originalStart, (int) $legacySeriesOnly],
        ));
    }

    private function eventComments(int $eventId, ?string $originalStart = null, bool $legacySeriesOnly = false): array
    {
        return DB::select('EXEC dbo.sp_Calendar_GetEventComments @EventID = ?, @OriginalStart = ?, @LegacySeriesOnly = ?',
            [$eventId, $originalStart, (int) $legacySeriesOnly]);
    }

    private function canViewEventDetails(int $eventId): bool
    {
        $event = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$eventId, Auth::id()])[0] ?? null;
        if (!$event || ((int) ($event->IsPrivate ?? 0) === 1 && !in_array($event->MyRelation ?? 'NONE', ['CREATOR', 'OWNER', 'ATTENDEE'], true))) {
            return false;
        }
        return $this->hasEventDetailAccess($event);
    }

    private function hasEventDetailAccess(object $event, ?array $attendees = null, ?bool $managedByCrm = null): bool
    {
        if (!$this->canViewCrmFollowUps() && ($managedByCrm ?? collect(DB::select(
            'EXEC dbo.sp_Calendar_GetEventLinks @EventID = ?', [(int) $event->EventID],
        ))->contains('LinkType', 'CRM_INTERACTION'))) {
            return false;
        }
        if (($event->MyRelation ?? 'NONE') !== 'NONE' || $this->userCan('CALENDAR_VIEW_OTHERS')) {
            return true;
        }
        // پچِ ۱۳۸: رویدادِ وصل به پروژه‌ای که کاربر سازنده یا عضوِ فعالِ آن است
        if ($this->isProjectEventFor((int) $event->EventID, (int) Auth::id())) {
            return true;
        }

        return $this->hasReadShareFor($event, $attendees ?? DB::select(
            'EXEC sp_GetCalendarEventAttendees @EventID = ?', [(int) $event->EventID],
        ));
    }

    private function canViewCrmFollowUps(): bool
    {
        return (bool) Auth::user()?->IsActive && $this->userCan('CRM_VIEW');
    }

    private function isProjectEventFor(int $eventId, int $userId): bool
    {
        return (bool) DB::selectOne(
            "SELECT CASE WHEN EXISTS (
                SELECT 1 FROM dbo.CalendarEventLinks l INNER JOIN dbo.Projects p ON p.ProjectID = l.EntityID
                WHERE l.EventID = ? AND l.LinkType = 'PROJECT' AND l.IsActive = 1
                  AND (p.UserID_InsertFirst = ? OR EXISTS (SELECT 1 FROM dbo.ProjectMembers pm WHERE pm.ProjectID = p.ProjectID AND pm.UserID = ? AND pm.IsActive = 1))
             ) THEN 1 ELSE 0 END AS ok",
            [$eventId, $userId, $userId],
        )->ok;
    }

    /** پچِ ۱۳۸ — ثبتِ ارتباط‌ها اگر در درخواست آمده؛ طرف‌حساب/فرد فقط با CRM_VIEW (وگرنه همان قبلی) */
    private function saveEventLinks(int $eventId, Request $request, bool $creating = false): void
    {
        $csv = function (string $key) use ($request, $creating): ?string {
            $ids = $request->input($key);
            if (!is_array($ids) || ($creating && $ids === [])) {
                return null;
            }

            return implode(',', array_map('intval', $ids));
        };
        $crm = $this->userCan('CRM_VIEW');
        $projects = $csv('LinkedProjectIDs');
        $parties = $crm ? $csv('LinkedPartyIDs') : null;
        $persons = $crm ? $csv('LinkedPersonIDs') : null;
        if ($projects === null && $parties === null && $persons === null) {
            return;
        }
        $result = DB::selectOne('EXEC dbo.sp_Calendar_SetEventLinks @EventID = ?, @UserID = ?, @PartyIDs = ?, @PersonIDs = ?, @ProjectIDs = ?',
            [$eventId, (int) Auth::id(), $parties, $persons, $projects]);
        if (empty($result->Success)) {
            throw \Illuminate\Validation\ValidationException::withMessages([
                'LinkedPartyIDs' => $result->Message ?? 'ثبت ارتباط‌های رویداد انجام نشد.',
            ]);
        }
    }

    /**
     * پچِ ۱۳۸ — ارتباط‌هایِ رویداد برایِ نمایش: طرف‌حساب/فرد فقط با CRM_VIEW؛ وظیفه فقط برایِ طرفِ همان نامه؛
     * پروژه برایِ همه (عنوان و کد).
     */
    private function eventLinks(iterable $rows): array
    {
        $userId = (int) Auth::id();
        $crm = $this->userCan('CRM_VIEW');
        $out = [];
        foreach ($rows as $r) {
            if (in_array($r->LinkType, ['PARTY', 'PERSON', 'CRM_INTERACTION'], true) && !$crm) {
                continue;
            }
            if ($r->LinkType === 'MESSAGE' && !DB::selectOne(
                'SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.Messages WHERE MessageID = ? AND SenderUserID = ?)
                              OR EXISTS (SELECT 1 FROM dbo.MessageDetails WHERE MessageID = ? AND (ToUserID = ? OR FromUserID = ?))
                              OR EXISTS (SELECT 1 FROM dbo.MessageCopies WHERE MessageID = ? AND UserID = ?) THEN 1 ELSE 0 END AS ok',
                [$r->EntityID, $userId, $r->EntityID, $userId, $userId, $r->EntityID, $userId],
            )->ok) {
                continue;
            }
            $name = $r->LinkType === 'PERSON'
                ? CrmPersonLabel::format($r->DisplayName, $r->PersonTitleName ?? null)
                : $r->DisplayName;
            $out[] = ['LinkType' => $r->LinkType, 'EntityID' => (int) $r->EntityID, 'DisplayName' => $name]
                + ($r->LinkType === 'CRM_INTERACTION' ? ['PartyID' => (int) $r->PartyID] : []);
        }

        return $out;
    }

    /** GET /calendar/link-projects — پروژه‌هایی که کاربر می‌تواند به رویداد وصل کند (سازنده یا عضو) */
    public function linkProjects()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $rows = DB::select('EXEC sp_GetProjects @SearchText = NULL, @IsActive = NULL, @ProjectStatusID = NULL, @UserID = ?', [Auth::id()]);

        return response()->json(['projects' => array_map(fn ($p) => [
            'ProjectID' => (int) $p->ProjectID, 'ProjectCode' => $p->ProjectCode, 'ProjectTitle' => $p->ProjectTitle, 'IsActive' => (int) $p->IsActive === 1,
        ], $rows)]);
    }

    /**
     * GET /projects/{id}/events — تبِ «رویدادها»ی پروژه (دستورکار): فقط برایِ سازنده/عضوِ پروژه (همان قاعدهٔ صفحهٔ پروژه)؛
     * تکرارها مثلِ تقویم بسط داده می‌شوند.
     */
    public function relatedAttachments(string $kind, int $id)
    {
        if ($kind !== 'project') {
            return response()->json([]);
        }

        $actor = (int) Auth::id();
        $projects = DB::select('EXEC dbo.sp_GetProjects @SearchText=NULL, @IsActive=NULL, @ProjectStatusID=NULL, @UserID=?', [$actor]);
        abort_unless(collect($projects)->contains(fn ($project) => (int) $project->ProjectID === $id), 403);

        $files = [];
        if ($this->userCan('CALENDAR_VIEW')) {
            $events = DB::select('EXEC dbo.sp_Calendar_GetProjectEvents ?,?,?,?', [$id, '0001-01-01', '9999-12-31 23:59:59', $actor]);
            foreach (collect($events)->unique('EventID') as $event) {
                $eventId = (int) $event->EventID;
                if (!$this->canViewEventDetails($eventId)) continue;
                $title = 'رویداد · '.$event->Title;
                $files[] = ['name' => $title, 'description' => $event->Description, 'source' => 'رویداد'];
                if ($this->userCan('CALENDAR_COMMENT_VIEW')) {
                    foreach ($this->eventComments($eventId) as $comment) {
                        $files[] = ['name' => $title, 'description' => $comment->CommentText, 'source' => 'توضیح رویداد'];
                    }
                }
                foreach (DB::select('EXEC dbo.sp_Calendar_GetSharedAttachmentMetadata ?', [$eventId]) as $file) {
                    if (($event->RecurrenceType ?? 'NONE') !== 'NONE' && $file->OriginalStart === null) {
                        continue;
                    }
                    $files[] = [
                        'name' => $file->FileName, 'description' => $file->Description, 'source' => $title,
                        'occurrence' => $file->OriginalStart,
                        'url' => route('calendar.event-attachments.download', $file->CalendarEventAttachmentID, false),
                    ];
                }
            }
        }

        $members = DB::select('EXEC dbo.sp_GetProjectMembers @ProjectID=?', [$id]);
        $isMember = collect($members)->contains(fn ($member) => (int) $member->UserID === $actor && (bool) $member->IsActive);
        $tasks = $isMember ? DB::select('EXEC dbo.sp_GetProjectTasks ?,?', [$id, $actor]) : [];
        foreach (collect($tasks)->unique('MessageID') as $task) {
            $taskId = (int) $task->MessageID;
            $title = 'وظیفه · '.$task->Subject;
            $files[] = ['name' => $title, 'description' => $task->MessageText ?? null, 'source' => 'وظیفه'];
            foreach (DB::select('EXEC dbo.sp_GetMessageAttachmentsList ?', [$taskId]) as $file) {
                $files[] = ['name' => $file->FileName, 'description' => $file->Description ?? null, 'source' => $title,
                    'url' => route('messages.attachments.show', [$taskId, $file->MessageAttachmentID], false)];
            }
            foreach (DB::select('EXEC dbo.sp_GetMessageComments ?', [$taskId]) as $comment) {
                $files[] = ['name' => $title, 'description' => $comment->Comment, 'source' => 'توضیح وظیفه'];
                foreach (DB::select('EXEC dbo.sp_GetMessageCommentAttachments ?', [$comment->MessageCommentID]) as $file) {
                    $files[] = ['name' => $file->FileName, 'source' => $title,
                        'url' => route('messages.comment-attachments.show', [$taskId, $comment->MessageCommentID, $file->MessageCommentAttachmentID], false)];
                }
            }
        }

        if ($this->userCan('CRM_VIEW')) {
            $service = app(\App\Services\Crm\CrmPartyService::class);
            foreach ($service->listInteractions(projectId: $id) as $interaction) {
                $title = 'تعامل · '.$interaction->Subject;
                $files[] = ['name' => $title, 'description' => $interaction->Description, 'source' => 'تعامل'];
                foreach ($interaction->Attachments as $file) {
                    $files[] = ['name' => $file->OriginalFileName ?? $file->FileName ?? 'ضمیمه', 'source' => $title,
                        'description' => $file->Description ?? null, 'url' => $file->DownloadUrl];
                }
            }
        }

        $files = array_values(array_filter($files, fn ($item) => !empty($item['url']) || filled($item['description'] ?? null)));

        return response()->json($files)->header('Cache-Control', 'private, no-store');
    }

    public function crmEvents(Request $request, string $kind, int $id)
    {
        $permissions = collect(RequestPermissions::rows(Auth::id()))
            ->pluck('PermissionCode');
        abort_unless($permissions->contains('CRM_VIEW') && $permissions->contains('CALENDAR_VIEW'), 403);
        $range = $request->validate(['from' => 'required|date', 'to' => 'required|date|after_or_equal:from']);
        $from = Carbon::parse($range['from'])->startOfDay();
        $to = Carbon::parse($range['to'])->endOfDay();
        abort_if($from->diffInDays($to) > 550, 422);

        $actor = (int) Auth::id();
        $rows = DB::select('EXEC dbo.sp_Calendar_GetCrmEvents @EntityID = ?, @LinkType = ?, @FromDate = ?, @ToDate = ?, @ViewerID = ?',
            [$id, strtoupper($kind), $from->toDateTimeString(), $to->toDateTimeString(), $actor]);
        $canViewOthers = $permissions->contains('CALENDAR_VIEW_OTHERS');
        $shareCandidates = $canViewOthers ? [] : collect($rows)
            ->filter(fn ($row) => (int) $row->IsBusyOnly !== 1 && $row->MyRelation === 'NONE')
            ->pluck('EventID')->map(fn ($id) => (int) $id)->unique()->values()->all();
        $shareAttendees = $shareCandidates === [] ? collect() : collect(DB::select(
            'EXEC dbo.sp_GetCalendarEventAttendeesBatch ?',
            [json_encode($shareCandidates, JSON_THROW_ON_ERROR)]
        ))->groupBy('EventID');
        $visible = array_filter($rows, fn ($row) => (int) $row->IsBusyOnly !== 1
            && ($row->MyRelation !== 'NONE' || $canViewOthers
                || $this->hasReadShareFor($row, $shareAttendees->get($row->EventID, collect())->all())));

        return response()->json([
            'events' => array_values($this->withAttendeeNames($this->expandRows($visible, $from, $to))),
            'permissions' => $permissions->filter(fn ($code) => str_starts_with((string) $code, 'CALENDAR_'))->values()->all(),
            'currentUserId' => $actor,
        ]);
    }

    public function projectEvents(Request $request, int $id)
    {
        $validated = $request->validate([
            'from' => 'required|date', 'to' => 'required|date', 'includeInteractions' => 'sometimes|boolean',
        ]);
        $includeInteractions = (bool) ($validated['includeInteractions'] ?? false);
        $visible = collect(DB::select('EXEC sp_GetProjects @SearchText = NULL, @IsActive = NULL, @ProjectStatusID = NULL, @UserID = ?', [Auth::id()]))
            ->contains(fn ($p) => (int) $p->ProjectID === $id);
        if (!$visible) {
            return response()->json(['message' => 'پروژه یافت نشد یا به آن دسترسی ندارید.'], 403);
        }
        $from = Carbon::parse($validated['from'])->startOfDay();
        $to = Carbon::parse($validated['to'])->endOfDay();
        $rows = DB::select('EXEC dbo.sp_Calendar_GetProjectEvents @ProjectID = ?, @FromDate = ?, @ToDate = ?, @ViewerID = ?',
            [$id, $from->toDateTimeString(), $to->toDateTimeString(), Auth::id()]);

        $events = $this->expandRows($rows, $from, $to);
        foreach ($events as $event) {
            if ((int) $event->IsBusyOnly === 1) {
                // Encounters with a recurrence override must still expose only availability.
                $event->Title = 'مشغول';
                $event->Description = null;
            }
        }
        if ($includeInteractions) {
            $this->sortProjectActivity($events, 'StartDateTime', 'EventID');
        }
        $commentCounts = null;
        if ($this->userCan('CALENDAR_COMMENT_VIEW')) {
            $occurrences = [];
            foreach ($events as $event) {
                if ((int) ($event->IsBusyOnly ?? 0) === 1) {
                    continue;
                }
                $occurrences[] = [
                    'EventID' => (int) $event->EventID,
                    'OriginalStart' => ($event->RecurrenceType ?? 'NONE') !== 'NONE'
                        ? ($event->OriginalOccurrenceStart ?? $event->StartDateTime) : null,
                ];
            }
            $commentCounts = [];
            foreach ($this->occurrenceCommentActivity($occurrences) as $row) {
                $commentCounts[$this->commentOccurrenceKey((int) $row->EventID, $row->OriginalStart)] = (int) $row->CommentCount;
            }
        }

        $visibleEvents = $this->withAttendeeNames($events);
        $payload = [
            'events' => $visibleEvents,
            'eventCount' => count($visibleEvents),
            'commentCounts' => $commentCounts,
        ];
        if ($includeInteractions) {
            $interactions = $this->userCan('CRM_VIEW')
                ? app(CrmPartyService::class)->listInteractions(projectId: $id) : null;
            if ($interactions !== null) {
                $this->sortProjectActivity($interactions, 'InteractionDate', 'InteractionID');
            }
            $payload['interactions'] = $interactions;
            $payload['canManageInteractions'] = $interactions !== null && $this->userCan('CRM_MANAGE_PARTIES');
            $payload['canDeleteInteractions'] = $interactions !== null && $this->userCan('CRM_DELETE');
        }

        return response()->json($payload)->header('Cache-Control', 'private, no-store');
    }

    private function sortProjectActivity(array &$rows, string $dateField, string $idField): void
    {
        usort($rows, static fn ($a, $b) =>
            strcmp((string) $b->$dateField, (string) $a->$dateField)
            ?: strcmp((string) ($b->Date_InsertFirst ?? ''), (string) ($a->Date_InsertFirst ?? ''))
            ?: ((int) $b->$idField <=> (int) $a->$idField)
        );
    }

    // ================= اطلاعِ فعالیتِ رویداد (پچِ ۱۳۰) =================

    /**
     * اطلاعِ فعالیت به طرف‌هایِ رویداد به‌جز خودِ کاربر (اعلانِ داخلِ برنامه + Push از همان ردیف‌ها).
     * $kind: COMMENT | ATTACHMENT | STATUS | RESPONSE — گیرندگان و مجوزها در SP. خطا مانعِ کارِ اصلی نمی‌شود.
     */
    private function notifyActivity(int $eventId, string $kind, ?string $detail = null): void
    {
        try {
            DB::select('EXEC dbo.sp_Calendar_NotifyEventActivity @EventID = ?, @Kind = ?, @ActorUserID = ?, @Detail = ?', [$eventId, $kind, Auth::id(), $detail]);
        } catch (\Throwable $e) {
            report($e);
        }
    }

    /** GET /calendar/activity — اطلاع‌هایِ فعالیتِ رویدادهایِ کاربر (۷ روزِ اخیر) برایِ اعلانِ داخلِ برنامه */
    public function activity()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json(['notices' => DB::select('EXEC dbo.sp_Calendar_GetEventNotices @UserID = ?', [Auth::id()])]);
    }

    // ================= توضیحاتِ رویداد (پچِ ۱۲۹) =================

    /** GET /calendar/events/{id}/comments — CALENDAR_COMMENT_VIEW + دسترسی به جزئیاتِ همان رویداد */
    public function comments(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_COMMENT_VIEW');
        if (!$this->canViewEventDetails($id)) {
            return response()->json(['success' => false, 'message' => 'دسترسی مجاز نیست.'], 403);
        }

        return response()->json(['success' => true, 'comments' => $this->eventComments($id, $this->activityOccurrence($request, $id))]);
    }

    private function commentOccurrenceKey(int $eventId, ?string $originalStart): string
    {
        return $eventId.'|'.($originalStart ?? '');
    }

    private function occurrenceCommentActivity(array $occurrences, bool $includeText = false): array
    {
        return $occurrences ? DB::select(
            'EXEC dbo.sp_Calendar_GetOccurrenceCommentActivity @UserID = ?, @Occurrences = ?, @IncludeText = ?',
            [Auth::id(), json_encode($occurrences, JSON_THROW_ON_ERROR), (int) $includeText],
        ) : [];
    }

    /** Search comments only in the event occurrences displayed by the caller. */
    public function searchComments(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $validated = $request->validate([
            'q' => 'required|string|max:200',
            'occurrences' => 'required_without:ids|array|max:3000',
            'ids' => 'required_without:occurrences|array|max:3000',
            'ids.*' => 'integer|min:1',
            'occurrences.*.EventID' => 'required|integer|min:1',
            'occurrences.*.OriginalStart' => 'nullable|date',
        ]);
        $legacyRequest = !isset($validated['occurrences']);
        if (!$this->userCan('CALENDAR_COMMENT_VIEW')) {
            return response()->json($legacyRequest ? ['ids' => []] : ['matches' => []]);
        }

        $normalizer = new PersianNormalizer();
        $tokens = $normalizer->tokenize($normalizer->normalize($validated['q']));
        $occurrences = array_map(static fn ($row) => [
            'EventID' => (int) $row['EventID'],
            'OriginalStart' => isset($row['OriginalStart']) ? Carbon::parse($row['OriginalStart'])->toDateTimeString() : null,
        ], $validated['occurrences'] ?? array_map(
            // Clients without original occurrence keys can search only non-recurring events.
            static fn ($id) => ['EventID' => $id],
            $validated['ids'],
        ));
        $texts = [];
        foreach ($this->occurrenceCommentActivity($occurrences, includeText: true) as $row) {
            $key = $this->commentOccurrenceKey((int) $row->EventID, $row->OriginalStart);
            $texts[$key] ??= [(string) $row->Title, (string) ($row->Description ?? '')];
            $texts[$key][] = (string) $row->CommentText;
        }

        $matched = [];
        foreach ($texts as $key => $parts) {
            $haystack = $normalizer->normalize(implode(' ', $parts));
            foreach ($tokens as $token) {
                if (!str_contains($haystack, $token)) {
                    continue 2;
                }
            }
            $matched[] = $key;
        }

        return response()->json($legacyRequest
            ? ['ids' => array_map(static fn ($key) => (int) strstr($key, '|', true), $matched)]
            : ['matches' => $matched]);
    }

    /** POST /calendar/events/{id}/comments — CALENDAR_COMMENT_ADD + دسترسی به جزئیاتِ همان رویداد؛ نویسنده و زمان خودکار */
    public function storeComment(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_COMMENT_ADD');
        $validated = $request->validate(['Text' => 'required|string|max:2000'], [
            'Text.required' => 'متنِ توضیح را بنویسید.',
            'Text.max' => 'توضیح حداکثر ۲۰۰۰ کاراکتر است.',
        ]);
        if (!$this->canViewEventDetails($id)) {
            return response()->json(['success' => false, 'message' => 'دسترسی مجاز نیست.'], 403);
        }

        $occurrence = $this->activityOccurrence($request, $id, required: true);
        $res = (array) (DB::select('EXEC dbo.sp_Calendar_AddEventComment @EventID = ?, @CommentText = ?, @UserID = ?, @OriginalStart = ?', [$id, $validated['Text'], Auth::id(), $occurrence])[0] ?? []);
        if (empty($res['Success'])) {
            return response()->json(['success' => false, 'message' => $res['Message'] ?? 'خطا در ثبتِ توضیح'], 422);
        }
        $this->notifyActivity($id, 'COMMENT');

        return response()->json([
            'success'  => true,
            'message'  => $res['Message'],
            'comments' => $this->eventComments($id, $occurrence),
        ]);
    }

    /**
     * POST /calendar/events/{id}/attachments — multipart: files[] (هم پس از ثبتِ رویدادِ تازه، هم در ویرایش).
     * فقط سازنده/مالک/مدیرِ رویدادِ واحد (در SP هم کنترل می‌شود). همه یا هیچ: خطا → Rollbackِ ردیف‌ها و حذفِ فایل‌هایِ همین درخواست.
     */
    /** POST /calendar/events/{id}/attachments/{attachmentId}/description — توضیحِ یک ضمیمه؛ همان قاعدهٔ افزودنِ ضمیمه (پچِ ۱۳۷) */
    public function attachmentDescription(Request $request, int $id, int $attachmentId)
    {
        if (!$this->userCan('CALENDAR_CREATE') && !$this->userCan('CALENDAR_EDIT')) {
            abort(403, 'شما دسترسیِ لازم را ندارید.');
        }
        $validated = $request->validate(['Description' => 'nullable|string|max:500'], ['Description.max' => 'توضیحِ ضمیمه حداکثر ۵۰۰ کاراکتر است.']);
        $occurrence = $this->activityOccurrence($request, $id, required: true);
        $res = (array) (DB::select(
            'EXEC dbo.sp_Calendar_UpdateEventAttachmentDescription @CalendarEventAttachmentID = ?, @EventID = ?, @Description = ?, @UserID = ?, @OriginalStart = ?',
            [$attachmentId, $id, $validated['Description'] ?? null, Auth::id(), $occurrence],
        )[0] ?? []);
        if (empty($res['Success'])) {
            return response()->json(['success' => false, 'message' => $res['Message'] ?? 'ثبتِ توضیحِ ضمیمه ناموفق بود.'], 422);
        }

        return response()->json(['success' => true, 'message' => $res['Message'], 'attachments' => $this->eventAttachments($id, $occurrence)]);
    }

    /**
     * POST /calendar/events/{id}/content — ویرایشِ موضوع و متنِ رویداد (پچِ ۱۳۷): مجوزِ CALENDAR_EDIT_CONTENT و فقط سازنده،
     * مالک یا مدیرِ رویدادِ واحد (SP). طرف‌هایِ رویداد اطلاع می‌گیرند.
     */
    private function deadlineProjectId(int $eventId): ?int
    {
        $project = DB::selectOne('EXEC dbo.sp_GetProjectByDeadlineEvent @EventID = ?', [$eventId]);

        return $project ? (int) $project->ProjectID : null;
    }

    private function requireCalendarControlledSchedule(int $eventId): void
    {
        $this->requireCalendarManagedEvent($eventId);
        abort_if($this->deadlineProjectId($eventId), 422, 'موضوع و زمان موعد پایان فقط از طریق ویرایش پروژه تغییر می‌کند.');
    }

    private function requireCalendarManagedEvent(int $eventId): void
    {
        $links = DB::select('EXEC dbo.sp_Calendar_GetEventLinks @EventID = ?', [$eventId]);
        if (collect($links)->contains('LinkType', 'CRM_INTERACTION')) {
            $event = DB::selectOne('EXEC dbo.sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$eventId, Auth::id()]);
            abort_if(!$event || !$this->canViewCrmFollowUps(), 404, 'رویداد یافت نشد.');
            abort(422, 'زمان، وضعیت و یادآوری این رویداد از بخش تعاملات طرف‌حساب مدیریت می‌شود.');
        }
    }

    public function updateContent(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_EDIT_CONTENT');
        $this->requireCalendarControlledSchedule($id);
        $validated = $request->validate([
            'Title' => 'required|string|max:250',
            'Description' => 'nullable|string|max:4000',
        ], [
            'Title.required' => 'موضوعِ رویداد الزامی است.',
            'Title.max' => 'موضوع حداکثر ۲۵۰ کاراکتر است.',
            'Description.max' => 'متن حداکثر ۴۰۰۰ کاراکتر است.',
        ]);
        $res = (array) (DB::select(
            'EXEC dbo.sp_Calendar_UpdateEventContent @EventID = ?, @Title = ?, @Description = ?, @UserID = ?',
            [$id, $validated['Title'], $validated['Description'] ?? null, Auth::id()],
        )[0] ?? []);
        if (empty($res['Success'])) {
            return response()->json(['success' => false, 'message' => $res['Message'] ?? 'ویرایشِ رویداد ناموفق بود.'], 422);
        }
        $this->notifyActivity($id, 'STATUS', 'موضوع یا متن ویرایش شد');

        return response()->json(['success' => true, 'message' => $res['Message']]);
    }

    /** PUT /calendar/events/{id}/comments/{commentId} — ویرایشِ متنِ توضیح (پچِ ۱۳۷): CALENDAR_COMMENT_EDIT + دسترسیِ جزئیاتِ رویداد */
    public function updateComment(Request $request, int $id, int $commentId)
    {
        $this->authorizeCalendar('CALENDAR_COMMENT_EDIT');
        $validated = $request->validate(['Text' => 'required|string|max:2000'], [
            'Text.required' => 'متنِ توضیح را بنویسید.',
            'Text.max' => 'توضیح حداکثر ۲۰۰۰ کاراکتر است.',
        ]);
        if (!$this->canViewEventDetails($id)) {
            return response()->json(['success' => false, 'message' => 'دسترسی مجاز نیست.'], 403);
        }
        $occurrence = $this->activityOccurrence($request, $id, required: true);
        $res = (array) (DB::select(
            'EXEC dbo.sp_Calendar_UpdateEventComment @CommentID = ?, @EventID = ?, @CommentText = ?, @UserID = ?, @OriginalStart = ?',
            [$commentId, $id, $validated['Text'], Auth::id(), $occurrence],
        )[0] ?? []);
        if (empty($res['Success'])) {
            return response()->json(['success' => false, 'message' => $res['Message'] ?? 'ویرایشِ توضیح ناموفق بود.'], 422);
        }

        return response()->json(['success' => true, 'message' => $res['Message'], 'comments' => $this->eventComments($id, $occurrence)]);
    }

    public function destroyComment(Request $request, int $id, int $commentId)
    {
        $this->authorizeCalendar('CALENDAR_COMMENT_EDIT');
        abort_unless($this->canViewEventDetails($id), 403, 'دسترسی مجاز نیست.');
        $occurrence = $this->activityOccurrence($request, $id, required: true);
        $result = DB::selectOne(
            'EXEC dbo.sp_Calendar_DeleteEventComment @CommentID = ?, @EventID = ?, @UserID = ?, @OriginalStart = ?',
            [$commentId, $id, Auth::id(), $occurrence],
        );
        abort_unless($result?->Success, 422, $result?->Message ?? 'حذف توضیح ممکن نشد.');

        return response()->json([
            'success' => true, 'message' => $result->Message, 'comments' => $this->eventComments($id, $occurrence),
        ]);
    }

    public function storeAttachments(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_EDIT');
        $files = $request->file('files');
        $files = is_array($files) ? $files : ($files ? [$files] : []);
        if (!$files) {
            return response()->json(['success' => false, 'message' => 'هیچ فایلی انتخاب نشده است.'], 422);
        }
        if (count($files) > CalendarAttachmentFiles::MAX_FILES) {
            return response()->json(['success' => false, 'message' => 'در هر بار حداکثر ۱۰ فایل قابلِ ضمیمه است.'], 422);
        }
        $event = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()])[0] ?? null;
        if (!$event) {
            return response()->json(['success' => false, 'message' => 'رویداد یافت نشد.'], 404);
        }
        if ((int) $event->CanManage !== 1) {
            return response()->json(['success' => false, 'message' => 'فقط ایجادکننده یا مالکِ رویداد می‌تواند فایل ضمیمه کند.'], 403);
        }

        $input = $request->validate([
            'Description' => 'nullable|string|max:500',
            'descriptions' => 'sometimes|array|max:10',
            'descriptions.*' => 'nullable|string|max:500',
        ]);
        $descriptions = AttachmentBatch::descriptionsFor($files, $input['descriptions'] ?? []);

        $store = app(CalendarAttachmentFiles::class);
        foreach ($files as $file) {
            $store->validate($file);
        }
        $originalStart = $this->activityOccurrence($request, $id, $event, required: true);
        $saved = [];
        try {
            foreach ($files as $key => $file) {
                $description = array_key_exists($key, $descriptions) ? $descriptions[$key] : ($input['Description'] ?? null);
                $saved[] = $store->store($file, $id) + ['description' => $description];
            }

            DB::transaction(function () use ($saved, $id, $originalStart) {
                foreach ($saved as $s) {
                    $this->recordEventAttachment($id, $s, $s['description'], $originalStart);
                }
            });
        } catch (\Throwable $e) {
            AttachmentBatch::discard($saved);
            if ($e instanceof \Illuminate\Validation\ValidationException) {
                throw $e;
            }

            return response()->json(['success' => false, 'message' => $e->getMessage()], 422);
        }
        $this->notifyActivity($id, 'ATTACHMENT', count($files) > 1 ? count($files) . ' فایل' : '۱ فایل');

        return response()->json([
            'success' => true,
            'message' => count($files) > 1 ? count($files) . ' فایل ضمیمه شد.' : 'فایل ضمیمه شد.',
            'attachments' => $this->eventAttachments($id, $originalStart),
        ]);
    }

    private function canDeleteEventAttachments(Request $request, object $event): bool
    {
        return (int) ($event->CanManage ?? 0) === 1
            && $this->userCan('CALENDAR_EDIT')
            && AttachmentBatch::canDelete($request->user());
    }

    public function destroyAttachment(Request $request, int $id, int $attachmentId)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $this->authorizeCalendar('CALENDAR_EDIT');
        AttachmentBatch::authorizeDeletion($request->user());
        $this->requireCalendarManagedEvent($id);
        $event = DB::selectOne('EXEC dbo.sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
        abort_unless($event && (int) $event->CanManage === 1 && $this->hasEventDetailAccess($event, managedByCrm: false), 403);

        $occurrence = $this->activityOccurrence($request, $id, $event, required: true);
        $attachments = DB::transaction(function () use ($id, $attachmentId, $occurrence) {
            $attachment = collect($this->eventAttachments($id, $occurrence))
                ->firstWhere('CalendarEventAttachmentID', $attachmentId);
            abort_unless($attachment, 404, 'پیوست در این رویداد یا نوبت یافت نشد.');
            $this->deactivateEventAttachments($id, [$attachmentId], $occurrence);

            return $this->eventAttachments($id, $occurrence);
        });

        return response()->json([
            'success' => true,
            'message' => 'پیوست حذف شد.',
            'attachments' => $attachments,
        ]);
    }

    private function deactivateEventAttachments(int $eventId, array $attachmentIds, ?string $originalStart): array
    {
        $rows = DB::select(
            'EXEC dbo.sp_Calendar_DeactivateEventAttachments @EventID = ?, @UserID = ?, @AttachmentIDs = ?, @OriginalStart = ?',
            [$eventId, Auth::id(), json_encode(array_values($attachmentIds), JSON_THROW_ON_ERROR), $originalStart]
        );
        AttachmentBatch::requireSuccess($rows[0] ?? null);
        AttachmentBatch::afterDeletion('calendar', (int) Auth::id(), $eventId, $attachmentIds);

        return $rows;
    }

    private function recordEventAttachment(int $eventId, array $file, ?string $description, ?string $originalStart): void
    {
        $result = DB::selectOne(
            'EXEC dbo.sp_Calendar_AddEventAttachment @EventID = ?, @FileName = ?, @FileExtension = ?, @FileSize = ?, @FilePath = ?, @UserID = ?, @Description = ?, @OriginalStart = ?',
            [$eventId, $file['name'], $file['extension'], $file['size'], $file['path'], Auth::id(), $description, $originalStart]
        );
        AttachmentBatch::requireSuccess($result);
        AttachmentBatch::commit($file['uploadId']);
    }

    public function saveWithAttachments(Request $request, ?int $id = null)
    {
        $this->authorizeCalendar($id === null ? 'CALENDAR_CREATE' : 'CALENDAR_EDIT');
        if ($id !== null) {
            $this->requireCalendarManagedEvent($id);
            $event = DB::selectOne('EXEC dbo.sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
            abort_unless($event && (int) $event->CanManage === 1, 403);
        }

        $input = $request->validate([
            'event' => 'required|json',
            'attachmentOccurrence' => 'nullable|date',
            'files' => 'sometimes|array|max:' . CalendarAttachmentFiles::MAX_FILES,
            'files.*' => 'required|file',
            'descriptions' => 'sometimes|array|max:10',
            'descriptions.*' => 'nullable|string|max:500',
            'replacementFiles' => 'sometimes|array|max:' . CalendarAttachmentFiles::MAX_FILES,
            'replacementFiles.*' => 'required|file',
            'replacementDescriptions' => 'sometimes|array|max:10',
            'replacementDescriptions.*' => 'nullable|string|max:500',
            'editedDescriptions' => 'sometimes|array|max:100',
            'editedDescriptions.*' => 'nullable|string|max:500',
            'removedAttachmentIds' => 'sometimes|array|max:100',
            'removedAttachmentIds.*' => 'required|integer|between:1,2147483647|distinct',
        ]);
        $files = $input['files'] ?? [];
        $replacements = $input['replacementFiles'] ?? [];
        $newDescriptions = AttachmentBatch::descriptionsFor($files, $input['descriptions'] ?? []);
        $replacementDescriptions = AttachmentBatch::descriptionsFor($replacements, $input['replacementDescriptions'] ?? [], 'replacementDescriptions');
        $editedDescriptions = $input['editedDescriptions'] ?? [];
        $removedIds = array_map('intval', $input['removedAttachmentIds'] ?? []);
        foreach (array_keys($replacements) as $attachmentId) {
            abort_unless(is_int($attachmentId) && $attachmentId > 0 && $attachmentId <= 2147483647, 422, 'شناسهٔ پیوست جایگزین معتبر نیست.');
            abort_if(in_array($attachmentId, $removedIds, true), 422, 'حذف و جایگزینی یک پیوست در یک درخواست ممکن نیست.');
            $removedIds[] = $attachmentId;
        }
        if ($removedIds) {
            AttachmentBatch::authorizeDeletion($request->user());
        }
        foreach (array_keys($editedDescriptions) as $attachmentId) {
            abort_unless(is_int($attachmentId) && $attachmentId > 0 && $attachmentId <= 2147483647 && !in_array($attachmentId, $removedIds, true), 422, 'شناسهٔ پیوست برای ویرایش توضیح معتبر نیست.');
        }
        abort_if($id === null && ($removedIds || $editedDescriptions), 422, 'پیوست‌های قبلی فقط هنگام ویرایش قابل تغییرند.');
        abort_if(count($removedIds) > 100, 422, 'در هر بار حداکثر ۱۰۰ پیوست را می‌توان تغییر داد.');
        abort_if(count($files) + count($replacements) > CalendarAttachmentFiles::MAX_FILES, 422, 'در هر بار حداکثر ۱۰ فایل قابل بارگذاری است.');
        abort_unless($files || $removedIds || $editedDescriptions, 422, 'هیچ تغییری برای پیوست‌ها ارسال نشده است.');
        $payload = json_decode($input['event'], true);
        abort_unless(is_array($payload) && !array_is_list($payload), 422, 'اطلاعات رویداد معتبر نیست.');
        $attachmentStart = $id !== null
            ? $this->activityOccurrence($request, $id, $event, required: true, field: 'attachmentOccurrence') : null;
        $request->merge($payload);
        $scheduleOccurrence = $id !== null && isset($payload['OriginalStart'])
            ? Carbon::parse($request->validate(['OriginalStart' => 'required|date'])['OriginalStart'])->toDateTimeString()
            : null;

        $store = app(CalendarAttachmentFiles::class);
        foreach (array_merge($files, array_values($replacements)) as $file) {
            $store->validate($file);
        }
        $saved = [];
        try {
            foreach ($files as $key => $file) {
                // Event creation has no ID until the transaction starts. Track uploads before that transaction.
                $saved[] = $store->store($file, $id ?? 0) + ['description' => $newDescriptions[$key] ?? null];
            }
            foreach ($replacements as $attachmentId => $file) {
                $saved[] = $store->store($file, $id) + ['replaces' => $attachmentId];
            }
            [$response, $eventId] = DB::transaction(function () use ($request, $id, $scheduleOccurrence, $attachmentStart, $saved, $removedIds, $replacementDescriptions, $editedDescriptions) {
                $response = match (true) {
                    $id === null => $this->store($request),
                    $scheduleOccurrence !== null => $this->updateOccurrence($request, $id),
                    default => $this->update($request, $id),
                };
                $data = $response->getData(true);
                if (!$response->isSuccessful() || empty($data['success'])) {
                    throw new HttpResponseException($response);
                }
                $eventId = $id ?? (int) ($data['eventId'] ?? 0);
                abort_if($eventId < 1, 422, 'رویداد ذخیره نشد.');
                $originalStart = $id === null
                    ? $this->activityOccurrence($request, $eventId, field: 'attachmentOccurrence') : $attachmentStart;
                $descriptions = [];
                if ($removedIds) {
                    $descriptions = array_column($this->deactivateEventAttachments($eventId, $removedIds, $originalStart), 'Description', 'AttachmentID');
                }
                foreach ($saved as $file) {
                    $description = $file['description'] ?? null;
                    if (isset($file['replaces'])) {
                        $replacedId = $file['replaces'];
                        $description = array_key_exists($replacedId, $replacementDescriptions)
                            ? $replacementDescriptions[$replacedId] : ($descriptions[$replacedId] ?? null);
                    }
                    $this->recordEventAttachment($eventId, $file, $description, $originalStart);
                }
                if ($editedDescriptions) {
                    $attachments = collect($this->eventAttachments($eventId, $originalStart))->keyBy('CalendarEventAttachmentID');
                    foreach ($editedDescriptions as $attachmentId => $description) {
                        $attachment = $attachments->get($attachmentId);
                        $attachmentScope = isset($attachment->OriginalStart) ? Carbon::parse($attachment->OriginalStart)->toDateTimeString() : null;
                        abort_unless($attachment && $attachmentScope === $originalStart, 422,
                            'برای ویرایش توضیح، محدودهٔ همان پیوست را انتخاب کنید.');
                        $result = DB::selectOne(
                            'EXEC dbo.sp_Calendar_UpdateEventAttachmentDescription @CalendarEventAttachmentID = ?, @EventID = ?, @Description = ?, @UserID = ?, @OriginalStart = ?',
                            [$attachmentId, $eventId, $description, Auth::id(), $originalStart]
                        );
                        AttachmentBatch::requireSuccess($result, 'editedDescriptions');
                    }
                }

                return [$response, $eventId];
            });
        } catch (\Throwable $error) {
            AttachmentBatch::discard($saved);
            throw $error;
        }

        if ($saved) {
            $this->notifyActivity($eventId, 'ATTACHMENT', count($saved) . ' فایل');
        }

        return $response;
    }

    /** GET /calendar/event-attachments/{attachmentId}/download — فقط با دسترسیِ مشاهدهٔ جزئیاتِ همان رویداد؛ همیشه attachment */
    public function downloadAttachment(int $attachmentId)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');
        $row = DB::select('EXEC sp_Calendar_GetEventAttachment @AttachmentID = ?', [$attachmentId])[0] ?? null;
        abort_if(!$row || !$this->canViewEventDetails((int) $row->EventID), 404, 'فایل یافت نشد.');

        return AttachmentDownload::open(CalendarAttachmentFiles::DISK, $row->FilePath, $row->FileName, [
            'Content-Type' => 'application/octet-stream',
            'X-Content-Type-Options' => 'nosniff',
            'Cache-Control' => 'private, no-store',
            'Content-Security-Policy' => "default-src 'none'",
        ], 'attachment');
    }

    // ================= CRUD رویداد =================

    public function store(Request $request)
    {
        return DB::transaction(fn () => $this->storeEvent($request));
    }

    private function storeEvent(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_CREATE');
        $validated = $this->validateEvent($request);
        $selfId = Auth::id();

        $ownerUserId = (int) ($validated['OwnerUserID'] ?? $selfId);
        $attendeeIds = collect($validated['AttendeeUserIDs'] ?? [])->map(fn ($v) => (int) $v)->all();
        $attendeeReminders = $validated['AttendeeReminders'] ?? [];

        $involvesOthers = $ownerUserId !== $selfId
            || collect($attendeeIds)->contains(fn ($id) => $id !== $selfId)
            || !empty($attendeeReminders);

        if ($involvesOthers && !$this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            return response()->json([
                'success' => false,
                'message' => 'شما اجازه‌ی ایجاد رویداد برای سایر کاربران را ندارید.',
            ], 403);
        }
        if ($this->recurrenceEndIsMissing($validated)) {
            return response()->json(['success' => false, 'message' => 'تاریخ پایان تکرار الزامی است.'], 422);
        }
        if ($this->recurrenceEndsBeforeStart($validated)) {
            return response()->json(['success' => false, 'message' => self::RECURRENCE_END_MESSAGE], 422);
        }
        if ($this->hasUnrelatedReminderUsers($attendeeReminders, $attendeeIds, $ownerUserId)) {
            return response()->json(['success' => false, 'message' => self::UNRELATED_REMINDER_MESSAGE], 422);
        }

        // تقویمِ واحد: فقط عضوِ مستقیمِ همان واحد با CALENDAR_UNIT_MANAGE (SP هم دوباره بررسی می‌کند)
        $unitId = isset($validated['OrganizationalUnitID']) ? (int) $validated['OrganizationalUnitID'] : null;
        if ($unitId !== null && !$this->canManageUnit($unitId)) {
            return response()->json(['success' => false, 'message' => self::UNIT_FORBIDDEN_MESSAGE], 403);
        }
        // خصوصی: پیش‌فرض عمومی؛ رویدادِ واحد خصوصی نمی‌شود (SP و قیدِ دیتابیس هم کنترل می‌کنند)
        $isPrivate = !empty($validated['IsPrivate']);
        if ($isPrivate && $unitId !== null) {
            return response()->json(['success' => false, 'message' => self::UNIT_PRIVATE_MESSAGE], 422);
        }

        $result = DB::select(
            'EXEC sp_InsertCalendarEvent
                @Title = ?, @Description = ?, @StartDateTime = ?, @EndDateTime = ?, @IsAllDay = ?,
                @Color = ?, @Status = ?, @RecurrenceType = ?, @RecurrenceInterval = ?, @RecurrenceEndDate = ?,
                @OwnerUserID = ?, @OrganizationalUnitID = ?, @AttendeeUserIDs = ?, @CreateUser = ?, @IsPrivate = ?,
                @RecurrenceWeekDays = ?',
            [
                $validated['Title'],
                $validated['Description'] ?? null,
                $validated['StartDateTime'],
                $validated['EndDateTime'],
                $validated['IsAllDay'] ?? false,
                $validated['Color'] ?? '#1677ff',
                $validated['Status'] ?? 'CONFIRMED',
                $validated['RecurrenceType'] ?? 'NONE',
                $validated['RecurrenceInterval'] ?? 1,
                $validated['RecurrenceEndDate'] ?? null,
                $ownerUserId,
                $unitId,
                implode(',', $attendeeIds),
                $selfId,
                $isPrivate ? 1 : 0,
                implode(',', $this->weekDaysOf($validated)) ?: null,
            ]
        );

        $response = (array) ($result[0] ?? []);
        if (empty($response['Success'])) {
            return response()->json(['success' => false, 'message' => $response['Message'] ?? 'خطا در ایجاد رویداد'], 422);
        }

        $eventId = (int) ($response['NewEventID'] ?? 0);
        $recurrence = $this->recurrenceContext($validated);

        // یادآوری شخصی سازنده
        $this->saveReminderFor($eventId, $selfId, $validated['StartDateTime'], $validated['ReminderOffsetMinutes'] ?? null, $selfId, $recurrence);

        // یادآوری اختصاصی هر کاربر مرتبط (فقط با دسترسی «برای دیگران»)
        if ($this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            foreach ($attendeeReminders as $uid => $offset) {
                $this->saveReminderFor($eventId, (int) $uid, $validated['StartDateTime'], $offset === null ? null : (int) $offset, $selfId, $recurrence);
            }
        }

        $this->saveEventLinks($eventId, $request, creating: true);

        return response()->json(['success' => true, 'message' => $response['Message'], 'eventId' => $eventId]);
    }

    public function updateOccurrence(Request $request, int $id)
    {
        $canSchedule = $this->userCan('CALENDAR_EDIT');
        $canContent = $this->userCan('CALENDAR_EDIT_CONTENT');
        abort_unless($canSchedule || $canContent, 403);
        $this->requireCalendarControlledSchedule($id);
        $input = $this->validateEvent($request, true);
        $key = Carbon::parse($request->validate(['OriginalStart' => 'required|date'])['OriginalStart']);
        $event = DB::selectOne('EXEC dbo.sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
        abort_unless($event && (int) $event->CanManage === 1, 403);
        abort_if(($event->RecurrenceType ?? 'NONE') === 'NONE', 422);
        $original = collect($this->expandRecurrence($event, $key, $key))
            ->first(fn ($row) => $row->StartDateTime === $key->toDateTimeString());
        abort_unless($original, 422, 'نوبت انتخاب‌شده در این سری وجود ندارد.');
        $previous = $this->occurrenceEdits([$id])[$id][$key->toDateTimeString()] ?? null;
        if ($previous) $this->applyOccurrenceEdit($original, $previous);
        $title = $canContent && array_key_exists('Title', $input) ? trim((string) $input['Title']) : null;
        abort_if($title === '', 422, 'موضوع رویداد الزامی است.');
        $result = DB::selectOne(
            'EXEC dbo.sp_Calendar_SaveOccurrenceEdit @EventID=?, @OriginalStart=?, @StartDateTime=?, @EndDateTime=?, @IsAllDay=?, @Color=?, @Title=?, @Description=?, @UserID=?',
            [$id, $key->toDateTimeString(), $canSchedule ? $input['StartDateTime'] : $original->StartDateTime,
                $canSchedule ? $input['EndDateTime'] : $original->EndDateTime,
                $canSchedule ? (int) ($input['IsAllDay'] ?? $original->IsAllDay) : (int) $original->IsAllDay,
                $canSchedule ? ($input['Color'] ?? $original->Color) : $original->Color,
                $title, $input['Description'] ?? null, Auth::id()]
        );
        abort_unless((int) ($result->Success ?? 0) === 1, 403);

        return response()->json(['success' => true, 'message' => 'فقط همین نوبت ویرایش شد.']);
    }

    private function occurrenceEdits(array $eventIds): array
    {
        if (!$eventIds) return [];
        $edits = [];
        foreach (DB::select('EXEC dbo.sp_Calendar_GetOccurrenceEdits @EventIDs=?', [json_encode(array_values(array_unique($eventIds)), JSON_THROW_ON_ERROR)]) as $edit) {
            $edits[(int) $edit->EventID][Carbon::parse($edit->OriginalStart)->toDateTimeString()] = $edit;
        }

        return $edits;
    }

    private function applyOccurrenceEdit(object $event, object $edit): void
    {
        foreach (['StartDateTime', 'EndDateTime', 'IsAllDay', 'Color'] as $field) {
            $event->$field = $edit->$field;
        }
        if ($edit->Title !== null) {
            $event->Title = $edit->Title;
            $event->Description = $edit->Description;
        }
    }

    public function update(Request $request, int $id)
    {
        return DB::transaction(fn () => $this->updateEvent($request, $id));
    }

    private function updateEvent(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_EDIT');
        $this->requireCalendarManagedEvent($id);
        $validated = $this->validateEvent($request, true);
        $selfId = Auth::id();

        $current = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, $selfId])[0] ?? null;
        if (!$current) {
            return response()->json(['success' => false, 'message' => 'رویداد یافت نشد.'], 404);
        }
        // موضوع و متن فقط با مجوزِ CALENDAR_EDIT_CONTENT (پچِ ۱۳۷) از همین فرم عوض می‌شود؛ وگرنه همان مقدارِ فعلی.
        // فیلدی که ارسال نشده مقدارِ فعلی را نگه می‌دارد
        $contentChanged = false;
        if ($this->userCan('CALENDAR_EDIT_CONTENT') && $request->exists('Title')) {
            $title = trim((string) ($validated['Title'] ?? ''));
            if ($title === '') {
                return response()->json(['success' => false, 'message' => 'موضوعِ رویداد الزامی است.'], 422);
            }
            $description = $request->exists('Description') ? (trim((string) ($validated['Description'] ?? '')) ?: null) : $current->Description;
            $contentChanged = $title !== (string) $current->Title || (string) $description !== (string) ($current->Description ?? '');
            $validated['Title'] = $title;
            $validated['Description'] = $description;
        } else {
            $validated['Title'] = $current->Title;
            $validated['Description'] = $current->Description;
        }
        foreach (['Color', 'Status', 'RecurrenceType', 'RecurrenceInterval', 'RecurrenceEndDate'] as $keep) {
            if (!$request->exists($keep)) {
                $validated[$keep] = $current->$keep;
            }
        }
        if (!$request->exists('IsAllDay')) {
            $validated['IsAllDay'] = (int) $current->IsAllDay === 1;
        }
        if (!$request->exists('RecurrenceWeekDays')) {
            $validated['RecurrenceWeekDays'] = JalaliRecurrence::parseWeekDays($current->RecurrenceWeekDays ?? null);
        }
        if ($this->deadlineProjectId($id) && (
            $validated['Title'] !== $current->Title
            || Carbon::parse($validated['StartDateTime'])->ne(Carbon::parse($current->StartDateTime))
            || Carbon::parse($validated['EndDateTime'])->ne(Carbon::parse($current->EndDateTime))
            || (bool) $validated['IsAllDay'] !== (bool) $current->IsAllDay
            || $validated['RecurrenceType'] !== $current->RecurrenceType
        )) {
            return response()->json(['success' => false, 'message' => 'موضوع و زمان موعد پایان فقط از طریق ویرایش پروژه تغییر می‌کند.'], 422);
        }
        $currentAttendeeIds = collect(DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$id]))
            ->filter(fn ($a) => $a->RelationType !== 'ORGANIZER')->map(fn ($a) => (int) $a->UserID)->values()->all();

        // فیلدی که ارسال نشده، مقدارِ فعلیِ رویداد را نگه می‌دارد (به‌ویژه تقویمِ واحد: ویرایش از فرم آن را شخصی نکند)
        $input = $request->all();
        $ownerUserId = array_key_exists('OwnerUserID', $input) && $validated['OwnerUserID'] !== null
            ? (int) $validated['OwnerUserID'] : (int) $current->OwnerUserID;
        $attendeeIds = array_key_exists('AttendeeUserIDs', $input)
            ? collect($validated['AttendeeUserIDs'] ?? [])->map(fn ($v) => (int) $v)->all()
            : $currentAttendeeIds;
        $unitId = array_key_exists('OrganizationalUnitID', $input)
            ? (isset($validated['OrganizationalUnitID']) ? (int) $validated['OrganizationalUnitID'] : null)
            : ($current->OrganizationalUnitID !== null ? (int) $current->OrganizationalUnitID : null);
        $attendeeReminders = $validated['AttendeeReminders'] ?? [];

        // انتقال به تقویمِ واحدِ دیگر فقط برایِ مدیرِ رویدادِ همان واحد
        $currentUnit = $current->OrganizationalUnitID !== null ? (int) $current->OrganizationalUnitID : null;
        if ($unitId !== null && $unitId !== $currentUnit && !$this->canManageUnit($unitId)) {
            return response()->json(['success' => false, 'message' => self::UNIT_FORBIDDEN_MESSAGE], 403);
        }
        // خصوصی: ارسال‌نشده = مقدارِ فعلی (NULL به SP)؛ رویدادِ واحد خصوصی نمی‌شود
        $isPrivate = array_key_exists('IsPrivate', $input) && $validated['IsPrivate'] !== null ? (int) (bool) $validated['IsPrivate'] : null;
        if (($isPrivate ?? (int) ($current->IsPrivate ?? 0)) === 1 && $unitId !== null) {
            return response()->json(['success' => false, 'message' => self::UNIT_PRIVATE_MESSAGE], 422);
        }

        if ($this->isUnitManagerOnly($current, $selfId)) {
            // مدیرِ رویدادِ واحد (نه سازنده/مالک): تا وقتی مالک و شرکت‌کنندگان دست نخورده‌اند «برای دیگران» نیست
            $norm = fn (array $ids) => collect($ids)->reject(fn ($u) => $u === $selfId || $u === (int) $current->OwnerUserID)->unique()->sort()->values()->all();
            $involvesOthers = ($ownerUserId !== (int) $current->OwnerUserID && $ownerUserId !== $selfId)
                || $norm($attendeeIds) !== $norm($currentAttendeeIds)
                || !empty($attendeeReminders);
        } else {
            $involvesOthers = $ownerUserId !== $selfId
                || collect($attendeeIds)->contains(fn ($aid) => $aid !== $selfId)
                || !empty($attendeeReminders);
        }

        if ($involvesOthers && !$this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            return response()->json([
                'success' => false,
                'message' => 'شما اجازه‌ی تخصیص رویداد به سایر کاربران را ندارید.',
            ], 403);
        }
        if ($this->recurrenceEndIsMissing($validated)) {
            return response()->json(['success' => false, 'message' => 'تاریخ پایان تکرار الزامی است.'], 422);
        }
        if ($this->recurrenceEndsBeforeStart($validated)) {
            return response()->json(['success' => false, 'message' => self::RECURRENCE_END_MESSAGE], 422);
        }
        if ($this->hasUnrelatedReminderUsers($attendeeReminders, $attendeeIds, $ownerUserId)) {
            return response()->json(['success' => false, 'message' => self::UNRELATED_REMINDER_MESSAGE], 422);
        }

        $result = DB::select(
            'EXEC sp_UpdateCalendarEvent
                @EventID = ?, @Title = ?, @Description = ?, @StartDateTime = ?, @EndDateTime = ?, @IsAllDay = ?,
                @Color = ?, @Status = ?, @RecurrenceType = ?, @RecurrenceInterval = ?, @RecurrenceEndDate = ?,
                @OwnerUserID = ?, @OrganizationalUnitID = ?, @AttendeeUserIDs = ?, @ModifyUser = ?, @IsPrivate = ?,
                @RecurrenceWeekDays = ?',
            [
                $id,
                $validated['Title'],
                $validated['Description'] ?? null,
                $validated['StartDateTime'],
                $validated['EndDateTime'],
                $validated['IsAllDay'] ?? false,
                $validated['Color'] ?? '#1677ff',
                $validated['Status'] ?? 'CONFIRMED',
                $validated['RecurrenceType'] ?? 'NONE',
                $validated['RecurrenceInterval'] ?? 1,
                $validated['RecurrenceEndDate'] ?? null,
                $ownerUserId,
                $unitId,
                implode(',', $attendeeIds),
                $selfId,
                $isPrivate,
                implode(',', $this->weekDaysOf($validated)), // خالی = بدونِ روزهایِ انتخابی
            ]
        );

        $response = (array) ($result[0] ?? []);
        if (empty($response['Success'])) {
            return response()->json(['success' => false, 'message' => $response['Message'] ?? 'خطا در ویرایش رویداد'], 422);
        }

        $recurrence = $this->recurrenceContext($validated);
        // یادآوریِ خودِ ویرایشگر فقط اگر در درخواست آمده عوض می‌شود؛ وگرنه مثلِ بقیه با زمانِ تازه جابه‌جا می‌شود
        $saved = [];
        if ($request->exists('ReminderOffsetMinutes')) {
            $this->saveReminderFor($id, $selfId, $validated['StartDateTime'], $validated['ReminderOffsetMinutes'] ?? null, $selfId, $recurrence);
            $saved[] = $selfId;
        }
        if ($this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            foreach ($attendeeReminders as $uid => $offset) {
                $this->saveReminderFor($id, (int) $uid, $validated['StartDateTime'], $offset === null ? null : (int) $offset, $selfId, $recurrence);
                $saved[] = (int) $uid;
            }
        }

        // تغییرِ زمان/تکرار: یادآوریِ بقیهٔ کاربرانِ مرتبط (که در این درخواست فرستاده نشده) با همان «چند دقیقه قبل»
        // به زمانِ تازه منتقل می‌شود — وگرنه رویِ زمانِ قدیم می‌ماند (مثلاً ویرایشگرِ بدونِ «برای دیگران»)
        if ($this->timingChanged($current, $validated)) {
            $this->reanchorReminders($id, $validated['StartDateTime'], $recurrence, $selfId, $saved);
        }
        if ($contentChanged) {
            $this->notifyActivity($id, 'STATUS', 'موضوع یا متن ویرایش شد');
        }

        $this->saveEventLinks($id, $request);

        return $this->updatedResponse($response['Message'], $response);
    }

    /**
     * جابه‌جایی / تغییرِ مدتِ رویداد (Drag & Drop و Resize در تقویم) — فقط شروع و پایان عوض می‌شود.
     *
     * بقیهٔ اطلاعات (عنوان، توضیح، رنگ، وضعیت، مالک، واحد، تمام‌روز، شرکت‌کنندگان با نقش و پاسخشان)
     * از خودِ رویداد خوانده و دست‌نخورده به همان sp_UpdateCalendarEvent داده می‌شود؛ یادآوری‌های فعلیِ همهٔ
     * کاربرانِ مرتبط با همان «چند دقیقه قبل» به زمانِ تازه منتقل می‌شوند (حذف نمی‌شوند).
     * رویدادِ تکرارشونده در این مرحله فقط از فرمِ ویرایش تغییر می‌کند (منطقِ تکرار دست نمی‌خورد).
     * دسترسی‌ها همان ویرایشِ فرم است: CALENDAR_EDIT + سازنده/مالک (در SP هم کنترل می‌شود)
     * + CALENDAR_CREATE_FOR_OTHERS اگر رویداد به کاربرِ دیگری مربوط است.
     */
    public function move(Request $request, int $id)
    {
        $this->requireCalendarControlledSchedule($id);
        $this->authorizeCalendar('CALENDAR_EDIT');
        $validated = $request->validate([
            'StartDateTime' => 'required|date',
            'EndDateTime'   => 'required|date|after_or_equal:StartDateTime',
        ]);
        $selfId = Auth::id();

        $event = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, $selfId])[0] ?? null;
        if (!$event) {
            return response()->json(['success' => false, 'message' => 'رویداد یافت نشد.'], 404);
        }
        if ((int) $event->CanManage !== 1) {
            return response()->json(['success' => false, 'message' => 'فقط ایجادکننده یا مالک رویداد می‌تواند زمان آن را تغییر دهد.'], 403);
        }
        if (($event->RecurrenceType ?? 'NONE') !== 'NONE') {
            return response()->json(['success' => false, 'message' => 'زمانِ رویدادِ تکرارشونده را از فرمِ ویرایش تغییر دهید.'], 422);
        }

        // شرکت‌کنندگانِ فعلی (به‌جز ایجادکننده/برگزارکننده که SP خودش نگه می‌دارد)؛ نقش و پاسخِ آن‌ها در SP حفظ می‌شود
        $attendees = DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$id]);
        $creatorId = (int) $event->CreatedByUserID;
        $ownerId = (int) $event->OwnerUserID;
        $attendeeIds = collect($attendees)
            ->filter(fn ($a) => $a->RelationType !== 'ORGANIZER' && (int) $a->UserID !== $creatorId)
            ->map(fn ($a) => (int) $a->UserID)
            ->unique()->values()->all();

        // همان قاعدهٔ update(): مالکِ دیگر یا شرکت‌کنندهٔ دیگر = «برای دیگران»؛
        // مدیرِ رویدادِ واحد با جابه‌جایی مالک/شرکت‌کنندگان را تغییر نمی‌دهد → «برای دیگران» نیست
        $involvesOthers = !$this->isUnitManagerOnly($event, $selfId)
            && ($ownerId !== $selfId || collect($attendeeIds)->contains(fn ($uid) => $uid !== $selfId));
        if ($involvesOthers && !$this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            return response()->json([
                'success' => false,
                'message' => 'این رویداد به کاربرانِ دیگری هم مربوط است و شما اجازهٔ تغییرِ آن را ندارید.',
            ], 403);
        }

        // یادآوری‌هایِ فعلی (پیش از به‌روزرسانی) — ایجادکننده، مالک و شرکت‌کنندگان
        $reminderUsers = collect([$creatorId, $ownerId])->merge(collect($attendees)->pluck('UserID')->map(fn ($v) => (int) $v))->unique();
        $offsets = [];
        foreach ($reminderUsers as $uid) {
            $row = DB::select('EXEC sp_GetReminder @EntityType = ?, @EntityID = ?, @UserID = ?', [self::ENTITY_TYPE, $id, $uid])[0] ?? null;
            if ($row) {
                $offsets[$uid] = (int) $row->OffsetMinutes;
            }
        }

        $start = Carbon::parse($validated['StartDateTime'])->format('Y-m-d H:i:s');
        $end = Carbon::parse($validated['EndDateTime'])->format('Y-m-d H:i:s');

        $result = DB::select(
            'EXEC sp_UpdateCalendarEvent
                @EventID = ?, @Title = ?, @Description = ?, @StartDateTime = ?, @EndDateTime = ?, @IsAllDay = ?,
                @Color = ?, @Status = ?, @RecurrenceType = ?, @RecurrenceInterval = ?, @RecurrenceEndDate = ?,
                @OwnerUserID = ?, @OrganizationalUnitID = ?, @AttendeeUserIDs = ?, @ModifyUser = ?',
            [
                $id,
                $event->Title,
                $event->Description,
                $start,
                $end,
                (int) $event->IsAllDay,
                $event->Color,
                $event->Status,
                $event->RecurrenceType,
                (int) $event->RecurrenceInterval,
                $event->RecurrenceEndDate,
                $ownerId,
                $event->OrganizationalUnitID,
                implode(',', $attendeeIds),
                $selfId,
            ]
        );
        $response = (array) ($result[0] ?? []);
        if (empty($response['Success'])) {
            return response()->json(['success' => false, 'message' => $response['Message'] ?? 'خطا در جابه‌جایی رویداد'], 422);
        }

        // انتقالِ یادآوری‌ها به زمانِ تازه با همان فاصله (OffsetMinutes بدونِ تغییر)
        foreach ($offsets as $uid => $offset) {
            DB::select(
                'EXEC sp_SaveReminder
                    @EntityType = ?, @EntityID = ?, @UserID = ?, @OffsetMinutes = ?, @EntityStartDateTime = ?, @CreatedByUserID = ?, @Title = ?',
                [self::ENTITY_TYPE, $id, $uid, $offset, $start, $selfId, null]
            );
        }

        return $this->updatedResponse('زمانِ رویداد تغییر کرد.', $response);
    }

    /**
     * تغییرِ وضعیتِ رویداد از پنجرهٔ جزئیات (ثبت شده / لغو شده / انجام شده) — فقط وضعیت عوض می‌شود؛ بقیهٔ اطلاعات،
     * شرکت‌کنندگان و یادآوری‌ها دست نمی‌خورند. همان دسترسیِ ویرایش: CALENDAR_EDIT + سازنده/مالک/مدیرِ رویدادِ واحد.
     * لغو → اطلاعِ لغو به شرکت‌کنندگان (پچِ ۱۱۳)؛ انجام شده → یادآوری و دعوتِ بعدی ندارد (پچِ ۱۱۶).
     */
    public function setStatus(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_EDIT');
        $this->requireCalendarManagedEvent($id);
        $validated = $request->validate([
            'Status'          => 'required|in:CONFIRMED,CANCELLED,DONE',
            // پچِ ۱۲۷: رویدادِ تکرارشونده → فقط همین وقوع، مگر «همهٔ تکرارها» خواسته شده باشد
            'OccurrenceStart' => 'nullable|date',
            'AllOccurrences'  => 'nullable|boolean',
        ]);
        $selfId = Auth::id();

        $event = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, $selfId])[0] ?? null;
        if (!$event) {
            return response()->json(['success' => false, 'message' => 'رویداد یافت نشد.'], 404);
        }
        if ((int) $event->CanManage !== 1) {
            return response()->json(['success' => false, 'message' => 'فقط ایجادکننده یا مالکِ رویداد می‌تواند وضعیتِ آن را تغییر دهد.'], 403);
        }
        if (($event->RecurrenceType ?? 'NONE') !== 'NONE' && empty($validated['AllOccurrences'])) {
            return $this->setOccurrenceStatus($event, $this->occurrenceKey($validated['OccurrenceStart'] ?? null, $event), $validated['Status'], $selfId);
        }
        if ($event->Status === $validated['Status']) {
            return response()->json(['success' => true, 'message' => 'وضعیت تغییری نکرد.', 'responsesReset' => 0]);
        }

        $attendees = DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$id]);
        $creatorId = (int) $event->CreatedByUserID;
        $attendeeIds = collect($attendees)
            ->filter(fn ($a) => $a->RelationType !== 'ORGANIZER' && (int) $a->UserID !== $creatorId)
            ->map(fn ($a) => (int) $a->UserID)->unique()->values()->all();

        $result = DB::select(
            'EXEC sp_UpdateCalendarEvent
                @EventID = ?, @Title = ?, @Description = ?, @StartDateTime = ?, @EndDateTime = ?, @IsAllDay = ?,
                @Color = ?, @Status = ?, @RecurrenceType = ?, @RecurrenceInterval = ?, @RecurrenceEndDate = ?,
                @OwnerUserID = ?, @OrganizationalUnitID = ?, @AttendeeUserIDs = ?, @ModifyUser = ?',
            [
                $id, $event->Title, $event->Description,
                Carbon::parse($event->StartDateTime)->toDateTimeString(), Carbon::parse($event->EndDateTime)->toDateTimeString(),
                (int) $event->IsAllDay, $event->Color, $validated['Status'], $event->RecurrenceType, (int) $event->RecurrenceInterval,
                $event->RecurrenceEndDate, (int) $event->OwnerUserID, $event->OrganizationalUnitID, implode(',', $attendeeIds), $selfId,
            ]
        );
        $response = (array) ($result[0] ?? []);
        if (empty($response['Success'])) {
            return response()->json(['success' => false, 'message' => $response['Message'] ?? 'خطا در تغییرِ وضعیت'], 422);
        }
        $labels = ['CONFIRMED' => 'ثبت شده', 'CANCELLED' => 'لغو شده', 'DONE' => 'انجام شده'];

        // لغوِ کلِ جلسه اطلاعِ لغوِ خودش را دارد (پچِ ۱۱۳)؛ بقیهٔ تغییرِ وضعیت‌ها اطلاعِ فعالیت (پچِ ۱۳۰)
        if ($validated['Status'] !== 'CANCELLED') {
            $this->notifyActivity($id, 'STATUS', $labels[$validated['Status']]);
        }

        return $this->updatedResponse("وضعیتِ رویداد «{$labels[$validated['Status']]}» شد.", $response);
    }

    /** کلیدِ وقوع «Y-m-d H:i:s» — بدونِ مقدار: نخستین وقوع (شروعِ سری) */
    private function occurrenceKey(?string $occurrenceStart, object $event): string
    {
        return Carbon::parse($occurrenceStart ?: $event->StartDateTime)->format('Y-m-d H:i:s');
    }

    /**
     * پچِ ۱۲۷ — وضعیتِ فقط یک وقوع از رویدادِ تکرارشونده؛ سری و وقوع‌هایِ دیگر دست نمی‌خورند.
     * «انجام/لغو شده»: یادآوری‌هایی که برایِ همین وقوع تنظیم بودند (هنوز نمایش داده نشده) به وقوعِ بعدیِ فعال می‌روند.
     */
    private function setOccurrenceStatus(object $event, string $occurrenceStart, string $status, int $selfId)
    {
        $eventId = (int) $event->EventID;
        $res = (array) (DB::select('EXEC dbo.sp_Calendar_SetOccurrenceStatus @EventID = ?, @OccurrenceStart = ?, @Status = ?, @UserID = ?',
            [$eventId, $occurrenceStart, $status, $selfId])[0] ?? []);
        if (empty($res['Success'])) {
            return response()->json(['success' => false, 'message' => $res['Message'] ?? 'خطا در تغییرِ وضعیت'], 422);
        }

        if (in_array($status, ['DONE', 'CANCELLED'], true)) {
            $next = $this->nextOccurrenceStart(
                Carbon::parse($event->StartDateTime),
                (string) $event->RecurrenceType,
                max(1, (int) $event->RecurrenceInterval),
                Carbon::parse($occurrenceStart),
                $event->RecurrenceEndDate ? Carbon::parse($event->RecurrenceEndDate)->endOfDay() : null,
                false,
                JalaliRecurrence::parseWeekDays($event->RecurrenceWeekDays ?? null),
                CalendarOccurrenceStatuses::closedStarts($eventId)
            );
            $users = collect(DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$eventId]))->pluck('UserID')
                ->push($event->CreatedByUserID, $event->OwnerUserID)->map(fn ($v) => (int) $v)->unique();
            foreach ($users as $uid) {
                $row = DB::select('EXEC sp_GetReminder @EntityType = ?, @EntityID = ?, @UserID = ?', [self::ENTITY_TYPE, $eventId, $uid])[0] ?? null;
                if (!$row || (int) $row->IsSent === 1 || $next === null) {
                    continue;
                }
                $anchoredHere = Carbon::parse($row->RemindAt)->addMinutes((int) $row->OffsetMinutes)->format('Y-m-d H:i:s') === $occurrenceStart;
                if ($anchoredHere) {
                    DB::select(
                        'EXEC sp_SaveReminder
                            @EntityType = ?, @EntityID = ?, @UserID = ?, @OffsetMinutes = ?, @EntityStartDateTime = ?, @CreatedByUserID = ?, @Title = ?',
                        [self::ENTITY_TYPE, $eventId, $uid, (int) $row->OffsetMinutes, $next->format('Y-m-d H:i:s'), $selfId, null]
                    );
                }
            }
        }

        $statusLabels = ['CONFIRMED' => 'ثبت شده', 'CANCELLED' => 'لغو شده', 'DONE' => 'انجام شده'];
        $this->notifyActivity($eventId, 'STATUS', ($statusLabels[$status] ?? $status) . ' (یک وقوع)');

        return response()->json(['success' => true, 'message' => $res['Message'], 'responsesReset' => 0]);
    }

    public function destroy(int $id)
    {
        $this->authorizeCalendar('CALENDAR_DELETE');
        $this->requireCalendarManagedEvent($id);

        $result = DB::select('EXEC sp_DeleteCalendarEvent @EventID = ?, @ModifyUser = ?', [$id, Auth::id()]);
        $response = (array) ($result[0] ?? []);

        if (empty($response['Success'])) {
            return response()->json(['success' => false, 'message' => $response['Message'] ?? 'خطا در حذف رویداد'], 422);
        }

        return response()->json(['success' => true, 'message' => $response['Message']]);
    }

    // ================= پاسخ به دعوت / یادآوری شخصی =================

    /** یک کاربر مرتبط، پاسخ خود به رویداد را ثبت می‌کند (پذیرش/رد/شاید) */
    public function respond(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $validated = $request->validate([
            'ResponseStatus' => 'required|in:PENDING,ACCEPTED,REJECTED,TENTATIVE',
        ]);

        $result = DB::select(
            'EXEC sp_SetCalendarEventResponse @EventID = ?, @UserID = ?, @ResponseStatus = ?',
            [$id, Auth::id(), $validated['ResponseStatus']]
        );
        $response = (array) ($result[0] ?? []);
        // پاسخ به دعوت → سازنده و مالک باخبر می‌شوند (پچِ ۱۳۰)
        if (!empty($response['Success']) && $validated['ResponseStatus'] !== 'PENDING') {
            $responseLabels = ['ACCEPTED' => 'پذیرفت', 'REJECTED' => 'رد کرد', 'TENTATIVE' => 'شاید'];
            $this->notifyActivity($id, 'RESPONSE', $responseLabels[$validated['ResponseStatus']] ?? null);
        }

        return response()->json([
            'success' => !empty($response['Success']),
            'message' => $response['Message'] ?? '',
        ], empty($response['Success']) ? 422 : 200);
    }

    /** کاربر مرتبط، یادآوری شخصی خودش را برای یک رویداد تنظیم می‌کند */
    public function saveMyEventReminder(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $validated = $request->validate([
            'ReminderOffsetMinutes' => 'nullable|integer|in:0,5,10,15,30,60,1440',
        ]);

        $rows = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$id, Auth::id()]);
        $event = $rows[0] ?? null;
        if (!$event || ($event->MyRelation ?? 'NONE') === 'NONE') {
            return response()->json(['success' => false, 'message' => 'شما با این رویداد ارتباطی ندارید.'], 403);
        }
        $this->requireCalendarManagedEvent($id);
        // عضوِ واحد که شرکت‌کننده نیست فعلاً یادآوریِ شخصی ندارد (با خروج از واحد باید قطع شود)
        if ($event->MyRelation === 'UNIT') {
            return response()->json(['success' => false, 'message' => 'برایِ رویدادِ واحد فقط شرکت‌کنندگان می‌توانند یادآوری تنظیم کنند.'], 403);
        }

        $this->saveReminderFor(
            $id,
            Auth::id(),
            $event->StartDateTime,
            $validated['ReminderOffsetMinutes'] ?? null,
            Auth::id(),
            [
                'type'     => $event->RecurrenceType ?? 'NONE',
                'interval' => (int) ($event->RecurrenceInterval ?? 1),
                'endDate'  => $event->RecurrenceEndDate ?? null,
            ]
        );

        return response()->json(['success' => true, 'message' => 'یادآوری شما ذخیره شد.']);
    }

    // ================= یادآوری‌ها =================

    /** همه‌ی یادآوری‌های فعال کاربر جاری (رویدادی + مستقل) */
    public function myReminders()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json([
            'reminders' => $this->visibleReminderRows(DB::select('EXEC sp_GetUserReminders @UserID = ?', [Auth::id()])),
        ]);
    }

    /** ایجاد یادآوری مستقل (بدون رویداد تقویم) — برای خود یا دیگری */
    public function storeStandaloneReminder(Request $request)
    {
        $this->authorizeCalendar('CALENDAR_CREATE');

        $validated = $request->validate([
            'Title'     => 'required|string|max:250',
            'RemindAt'  => 'required|date',
            'ForUserID' => 'nullable|integer',
        ]);

        $selfId = Auth::id();
        $forUserId = (int) ($validated['ForUserID'] ?? $selfId);

        if ($forUserId !== $selfId && !$this->userCan('CALENDAR_CREATE_FOR_OTHERS')) {
            return response()->json(['success' => false, 'message' => 'اجازه‌ی ایجاد یادآوری برای دیگران را ندارید.'], 403);
        }

        $result = DB::select(
            'EXEC sp_InsertStandaloneReminder @Title = ?, @RemindAt = ?, @ForUserID = ?, @CreatedByUserID = ?',
            [$validated['Title'], Carbon::parse($validated['RemindAt'])->toDateTimeString(), $forUserId, $selfId]
        );
        $response = (array) ($result[0] ?? []);

        return response()->json([
            'success' => !empty($response['Success']),
            'message' => $response['Message'] ?? '',
        ], empty($response['Success']) ? 422 : 200);
    }

    public function updateStandaloneReminder(Request $request, int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $validated = $request->validate([
            'Title'    => 'required|string|max:250',
            'RemindAt' => 'required|date',
        ]);

        $result = DB::select(
            'EXEC sp_UpdateStandaloneReminder @ReminderID = ?, @Title = ?, @RemindAt = ?, @ModifyUser = ?',
            [$id, $validated['Title'], Carbon::parse($validated['RemindAt'])->toDateTimeString(), Auth::id()]
        );
        $response = (array) ($result[0] ?? []);

        return response()->json([
            'success' => !empty($response['Success']),
            'message' => $response['Message'] ?? '',
        ], empty($response['Success']) ? 422 : 200);
    }

    public function destroyReminder(int $id)
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        $result = DB::select('EXEC sp_DeleteReminder @ReminderID = ?, @ModifyUser = ?', [$id, Auth::id()]);
        $response = (array) ($result[0] ?? []);

        return response()->json([
            'success' => !empty($response['Success']),
            'message' => $response['Message'] ?? '',
        ], empty($response['Success']) ? 422 : 200);
    }

    /**
     * دعوت‌هایِ در انتظارِ پاسخِ کاربرِ جاری (پنلِ «دعوت‌ها» و اعلانِ داخلِ برنامه) — مستقل از UserNotifications.
     * InvitedAt = نسخهٔ دعوت؛ مرورگر هر نسخه را فقط یک‌بار اعلان می‌کند. قواعدِ دسترسی/لغو در خودِ SP (پچِ ۱۰۹).
     */
    public function pendingInvitations()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json([
            'invitations' => DB::select('EXEC sp_GetPendingCalendarInvitations @UserID = ?', [Auth::id()]),
        ]);
    }

    public function dueReminders(Request $request)
    {
        // پچِ ۱۱۳: یادآوریِ تکرارشونده‌ای که وقوعش گذشته (بی «دیدم») اول به وقوعِ بعدی می‌رود — مستقل از روشن بودنِ Push
        app(CalendarReminderRoller::class)->roll((int) Auth::id());
        $rows = $this->visibleReminderRows(DB::select('EXEC sp_GetDueCalendarReminders @UserID = ?', [Auth::id()]));
        $owner = $request->header('X-Reminder-Owner');
        if ($owner !== null) {
            abort_unless(\Illuminate\Support\Str::isUuid($owner), 422);
            $rows = array_values(array_filter($rows, static function ($row) use ($owner) {
                $claim = DB::selectOne(
                    'EXEC dbo.sp_ClaimReminderPopup @UserID = ?, @ReminderID = ?, @DueAt = ?, @Owner = ?',
                    [Auth::id(), $row->ReminderID, $row->SnoozedUntil ?? $row->RemindAt, $owner],
                );

                return (int) $claim->Claimed === 1;
            }));
        }

        // موضوع و متنِ یادآوری برایِ پنجرهٔ یادآوری — فقط با دسترسیِ خودِ کاربر به رویداد (همان قاعدهٔ جزئیاتِ رویداد)
        foreach ($rows as $row) {
            $content = ReminderContent::for((object) ['EntityType' => $row->EntityType, 'EntityID' => $row->EventID, 'Title' => $row->Title,
                'RemindAt' => $row->RemindAt, 'OffsetMinutes' => $row->OffsetMinutes], (int) Auth::id());
            $row->Title = $content['title'] !== '' ? $content['title'] : null; // رویدادِ غیرقابلِ‌مشاهده → بدونِ عنوان
            $row->Description = $content['description'];
        }

        return response()->json(['reminders' => $rows])->header('Cache-Control', 'no-store');
    }

    private function visibleReminderRows(array $rows): array
    {
        if ($rows === [] || $this->canViewCrmFollowUps()) {
            return $rows;
        }

        $eventId = static fn ($row) => ($row->EntityType ?? '') === self::ENTITY_TYPE
            ? (int) ($row->EventID ?? $row->EntityID ?? 0)
            : 0;
        $ids = array_values(array_unique(array_filter(array_map($eventId, $rows))));
        if ($ids === []) {
            return $rows;
        }

        $links = collect(DB::select('EXEC dbo.sp_Calendar_GetEventLinksBatch ?', [json_encode($ids, JSON_THROW_ON_ERROR)]));
        $crmEvents = $links->where('LinkType', 'CRM_INTERACTION')->keyBy('EventID');

        return array_values(array_filter($rows, fn ($row) => !$crmEvents->has($eventId($row))));
    }

    /** پچِ ۱۱۳: اطلاع‌هایِ لغو/حذفِ جلسه‌هایی که کاربر در آن‌ها بوده (۷ روزِ اخیر) — برایِ اعلانِ داخلِ برنامه */
    public function notices()
    {
        $this->authorizeCalendar('CALENDAR_VIEW');

        return response()->json([
            'notices' => DB::select('EXEC sp_GetCalendarNotices @UserID = ?', [Auth::id()]),
        ]);
    }

    /**
     * تأییدِ «متوجه شدم» یک یادآوری.
     * - یادآوری معمولی → IsSent = 1 (دیگر نمایش داده نمی‌شود)
     * - یادآوری رویدادِ تکرارشونده → RemindAt به رخدادِ بعدی منتقل می‌شود
     * امنیت: هر دو SP مالکیت (UserID) را کنترل می‌کنند؛ کاربر فقط یادآوریِ خودش را می‌تواند تأیید کند.
     */
    public function markReminderSeen(int $reminderId)
    {
        $userId = Auth::id();

        $rows = DB::select('EXEC sp_GetReminderById @ReminderID = ?, @UserID = ?', [$reminderId, $userId]);
        $reminder = $rows[0] ?? null;

        if (!$reminder) {
            return response()->json(['success' => false, 'message' => 'یادآوری یافت نشد یا متعلق به شما نیست.'], 404);
        }

        $recType = $reminder->RecurrenceType ?? 'NONE';
        $isRecurringEvent = $reminder->EntityType === self::ENTITY_TYPE
            && $recType !== null
            && $recType !== 'NONE'
            && (int) ($reminder->EventIsActive ?? 0) === 1;

        if ($isRecurringEvent) {
            $offset = (int) $reminder->OffsetMinutes;
            $next = $this->nextOccurrenceStart(
                Carbon::parse($reminder->EventStartDateTime),
                $recType,
                (int) ($reminder->RecurrenceInterval ?: 1),
                $this->sqlNow(),
                $reminder->RecurrenceEndDate ? Carbon::parse($reminder->RecurrenceEndDate)->endOfDay() : null,
                false,
                JalaliRecurrence::parseWeekDays($reminder->RecurrenceWeekDays ?? null),
                isset($reminder->EntityID) ? CalendarOccurrenceStatuses::closedStarts((int) $reminder->EntityID) : []
            );

            if ($next !== null) {
                $newRemindAt = $next->copy()->subMinutes($offset)->format('Y-m-d H:i:s');
                DB::select(
                    'EXEC sp_RescheduleRecurringReminder @ReminderID = ?, @UserID = ?, @NewRemindAt = ?',
                    [$reminderId, $userId, $newRemindAt]
                );

                return response()->json(['success' => true, 'rescheduled' => true, 'nextRemindAt' => $newRemindAt]);
            }
        }

        DB::select('EXEC sp_MarkReminderSent @ReminderID = ?, @UserID = ?', [$reminderId, $userId]);

        return response()->json(['success' => true, 'rescheduled' => false]);
    }

    /**
     * POST /calendar/reminders/{id}/snooze — «چند دقیقهٔ دیگر دوباره یادآوری کن» (پچِ ۱۳۱)؛ ۵ تا ۶۰ دقیقه با گامِ ۵.
     * فقط صاحبِ یادآوری (SP بررسی می‌کند)؛ زمانِ اصلیِ یادآوری دست نمی‌خورد.
     */
    public function snoozeReminder(Request $request, int $id)
    {
        $validated = $request->validate(['Minutes' => 'required|integer|min:5|max:60|multiple_of:5']);
        // دکمهٔ اعلانِ گوشی هم همین مسیر را از خودِ صفحه (با نشست و CSRF) صدا می‌زند: /calendar?snooze={id}&minutes={n}
        $res = (array) (DB::select('EXEC dbo.sp_Calendar_SnoozeReminder @ReminderID = ?, @UserID = ?, @Minutes = ?', [$id, (int) Auth::id(), (int) $validated['Minutes']])[0] ?? []);

        return response()->json([
            'success' => !empty($res['Success']),
            'message' => $res['Message'] ?? '',
            'snoozedUntil' => $res['SnoozedUntil'] ?? null,
        ], empty($res['Success']) ? 422 : 200);
    }

    // ================= داخلی =================

    /** بسط تکرارها و واکشی رویدادهای بازه */
    private function withAttendeeNames(array $events): array
    {
        $ids = [];
        foreach ($events as $event) {
            $id = (int) ($event->EventID ?? 0);
            if ($id > 0 && (int) ($event->IsBusyOnly ?? 0) !== 1) {
                $ids[$id] = $id;
            }
        }
        if ($ids === []) {
            return $events;
        }
        $input = [json_encode(array_values($ids), JSON_THROW_ON_ERROR)];
        $namesByEvent = collect(DB::select('EXEC dbo.sp_GetCalendarEventAttendeesBatch ?', $input))
            ->reject(fn ($attendee) => $attendee->RelationType === 'ORGANIZER')
            ->groupBy('EventID')
            ->map(fn ($attendees) => $attendees->pluck('FullName')->filter()->unique()->values()->all());
        $linksByEvent = collect(DB::select('EXEC dbo.sp_Calendar_GetEventLinksBatch ?', $input))->groupBy('EventID');
        $canViewCrm = $this->userCan('CRM_VIEW');
        $visibleProjects = null;
        foreach ($events as $event) {
            $id = (int) ($event->EventID ?? 0);
            if ($id <= 0 || (int) ($event->IsBusyOnly ?? 0) === 1) {
                continue;
            }
            $event->AttendeeNames = $namesByEvent->get($id, []);
            $links = $linksByEvent->get($id, collect());
            if ($visibleProjects === null && $links->contains('LinkType', 'PROJECT')) {
                $visibleProjects = collect(DB::select('EXEC sp_GetProjects @UserID = ?', [Auth::id()]))
                    ->keyBy('ProjectID');
            }
            $event->LinkedProjectNames = $links->where('LinkType', 'PROJECT')
                ->filter(fn ($link) => $visibleProjects?->has($link->EntityID))
                ->pluck('DisplayName')->filter()->unique()->values()->all();
            $event->LinkedPartyNames = $canViewCrm
                ? $links->where('LinkType', 'PARTY')->pluck('DisplayName')->filter()->unique()->values()->all()
                : [];
            $event->LinkedPersonNames = $canViewCrm
                ? $links->where('LinkType', 'PERSON')
                    ->map(fn ($link) => CrmPersonLabel::format($link->DisplayName, $link->PersonTitleName ?? null))
                    ->filter()->unique()->values()->all()
                : [];
        }

        return $this->canViewCrmFollowUps() ? $events : array_values(array_filter($events, fn ($event) =>
            !($linksByEvent->get((int) $event->EventID)?->contains('LinkType', 'CRM_INTERACTION') ?? false)
        ));
    }

    private function fetchOccurrences(int $userId, Carbon $from, Carbon $to): array
    {
        $rows = DB::select(
            'EXEC sp_GetCalendarEvents @UserID = ?, @FromDate = ?, @ToDate = ?, @ViewerID = ?',
            [$userId, $from->toDateTimeString(), $to->toDateTimeString(), Auth::id()]
        );

        return $this->expandRows($rows, $from, $to);
    }

    /** بسطِ تکرارِ ردیف‌هایِ رویداد (همان منطقِ فعلی) و مرتب‌سازی */
    private function expandRows(array $rows, Carbon $from, Carbon $to): array
    {
        $occurrences = [];
        foreach ($rows as $row) {
            foreach ($this->expandRecurrence($row, $from, $to) as $occ) {
                $occurrences[] = $occ;
            }
        }
        // پچِ ۱۲۷: وضعیتِ جداگانهٔ هر وقوعِ رویدادِ تکرارشونده (مثلاً فقط وقوعِ اول «انجام شده»)
        $recurringIds = collect($rows)->filter(fn ($r) => ($r->RecurrenceType ?? 'NONE') !== 'NONE')->pluck('EventID')->all();
        $overrides = CalendarOccurrenceStatuses::forEvents($recurringIds);
        $edits = $this->occurrenceEdits($recurringIds);
        $occurrences = array_values(array_filter($occurrences, function ($occ) use ($overrides, $edits) {
            $id = (int) $occ->EventID;
            $key = $occ->StartDateTime;
            if (isset($edits[$id][$key])) return false;
            if (isset($overrides[$id][$key])) $occ->Status = $overrides[$id][$key];

            return true;
        }));
        foreach ($rows as $row) {
            $id = (int) $row->EventID;
            foreach ($edits[$id] ?? [] as $key => $edit) {
                if (Carbon::parse($edit->StartDateTime)->gt($to) || Carbon::parse($edit->EndDateTime)->lt($from)) continue;
                $original = Carbon::parse($key);
                foreach ($this->expandRecurrence($row, $original, $original) as $occ) {
                    if ($occ->StartDateTime !== $key) continue;
                    $occ->OriginalOccurrenceStart = $key;
                    $this->applyOccurrenceEdit($occ, $edit);
                    $occ->Status = $overrides[$id][$key] ?? $occ->Status;
                    $occurrences[] = $occ;
                }
            }
        }
        usort($occurrences, fn ($a, $b) => strcmp($a->StartDateTime, $b->StartDateTime));

        return $occurrences;
    }

    /** وقوع‌هایِ رویداد در بازه — تکرارِ ماهانه/سالانه بر اساسِ تقویمِ شمسی (JalaliRecurrence) */
    private function expandRecurrence(object $row, Carbon $from, Carbon $to): array
    {
        $start = Carbon::parse($row->StartDateTime);
        $end = Carbon::parse($row->EndDateTime);

        $makeOccurrence = function (int $occurrenceIndex, Carbon $occStart, Carbon $occEnd) use ($row) {
            $clone = clone $row;
            $clone->OccurrenceKey = $row->EventID . ($occurrenceIndex > 0 ? ('_' . $occurrenceIndex) : '');
            $clone->IsRecurringInstance = $occurrenceIndex > 0;
            $clone->StartDateTime = $occStart->toDateTimeString();
            $clone->EndDateTime = $occEnd->toDateTimeString();

            return $clone;
        };

        if ($row->RecurrenceType === 'NONE' || !in_array($row->RecurrenceType, JalaliRecurrence::TYPES, true)) {
            return $start->lte($to) && $end->gte($from) ? [$makeOccurrence(0, $start, $end)] : [];
        }

        $seriesEnd = $row->RecurrenceEndDate ? Carbon::parse($row->RecurrenceEndDate)->endOfDay() : null;

        return array_map(
            fn (array $o) => $makeOccurrence($o[0], $o[1], $o[2]),
            JalaliRecurrence::between($start, $end, $row->RecurrenceType, (int) $row->RecurrenceInterval, $seriesEnd, $from, $to,
                JalaliRecurrence::parseWeekDays($row->RecurrenceWeekDays ?? null))
        );
    }

    /**
     * یادآوریِ «برای دیگران» فقط برایِ مالک و شرکت‌کنندگانِ همین رویداد مجاز است — وگرنه کاربرِ بی‌ارتباط
     * عنوانِ رویداد را در پنجرهٔ یادآوری می‌دید (فرم هم فقط شرکت‌کنندگان را می‌فرستد؛ این کنترلِ سمتِ سرور است).
     */
    private function hasUnrelatedReminderUsers(array $attendeeReminders, array $attendeeIds, int $ownerUserId): bool
    {
        $allowed = array_merge($attendeeIds, [$ownerUserId]);
        foreach (array_keys($attendeeReminders) as $uid) {
            if (!in_array((int) $uid, $allowed, true)) {
                return true;
            }
        }

        return false;
    }

    // ---------- تقویمِ مشترک (پچِ ۱۱۰) ----------

    /** سطحِ دسترسیِ کاربرِ جاری به تقویمِ شخصیِ کاربرِ دیگر: OWNER | ADMIN | READ | FREEBUSY | NONE */
    private function calendarAccess(int $ownerUserId): string
    {
        return (string) (DB::selectOne('EXEC sp_Calendar_GetAccess @ViewerID = ?, @OwnerUserID = ?', [Auth::id(), $ownerUserId])->AccessLevel ?? 'NONE');
    }

    /**
     * «آزاد/مشغول»: فقط بازه‌هایِ زمانی. عنوان، توضیح، نامِ افراد، شناسه و هر جزئیاتِ دیگر همین‌جا (سمتِ سرور) حذف می‌شود.
     * رویدادِ لغوشده و دعوتی که صاحبِ تقویم رد کرده «مشغول» نیست.
     */
    private function maskBusyOnly(array $occurrences): array
    {
        $busy = [];
        foreach ($occurrences as $ev) {
            if (($ev->Status ?? '') === 'CANCELLED' || (($ev->MyRelation ?? '') === 'ATTENDEE' && ($ev->MyResponseStatus ?? '') === 'REJECTED')) {
                continue;
            }
            $busy[] = (object) [
                'OccurrenceKey'           => 'busy-' . count($busy),
                'EventID'                 => 0,
                'IsBusyOnly'              => true,
                'IsRecurringInstance'     => false,
                'Title'                   => 'مشغول',
                'Description'             => null,
                'StartDateTime'           => $ev->StartDateTime,
                'EndDateTime'             => $ev->EndDateTime,
                'IsAllDay'                => (int) $ev->IsAllDay,
                'Color'                   => '#9CA3AF',
                'Status'                  => ($ev->Status ?? '') === 'TENTATIVE' ? 'TENTATIVE' : 'CONFIRMED',
                'RecurrenceType'          => 'NONE',
                'RecurrenceInterval'      => 1,
                'RecurrenceEndDate'       => null,
                'CreatedByUserID'         => 0,
                'CreatorName'             => null,
                'OwnerUserID'             => 0,
                'OwnerName'               => null,
                'OrganizationalUnitID'    => null,
                'CanManage'               => 0,
                'MyRelation'              => 'NONE',
                'MyResponseStatus'        => null,
                'MyReminderOffsetMinutes' => null,
            ];
        }

        return $busy;
    }

    /**
     * رویدادهایِ تقویمِ شخصِ دیگر برایِ بیننده:
     *  - بیننده خودش سازنده/مالک/شرکت‌کنندهٔ فعال است (ViewerIsParticipant) → همان رویداد با شناسهٔ واقعی؛ چون نسخهٔ خودش
     *    در تقویمِ خودش هست، UI آن را تکراری حذف می‌کند (در FREEBUSY هم، برایِ همهٔ رویدادها) — چیزی تازه لو نمی‌رود.
     *  - FREEBUSY → بقیه فقط «مشغول» بدونِ شناسه و جزئیات.
     *  - READ/ADMIN → جزئیاتِ فقط‌خواندنی، به‌جز رویدادِ خصوصی که «مشغول» می‌شود (CALENDAR_VIEW_OTHERS هم).
     * فیلدهایِ «من» (CanManage، MyRelation، پاسخ، یادآوری) نسبت به صاحبِ تقویم محاسبه شده‌اند و خنثی می‌شوند.
     */
    private function forViewer(array $events, string $access): array
    {
        if ($access === 'OWNER') {
            return $events;
        }

        $visible = [];
        $busy = [];
        foreach ($events as $ev) {
            $participant = (int) ($ev->ViewerIsParticipant ?? 0) === 1;
            if (!$participant && ($access === 'FREEBUSY' || (int) ($ev->IsPrivate ?? 0) === 1)) {
                $busy[] = $ev;
                continue;
            }
            $ev = clone $ev;
            $ev->CanManage = 0;
            $ev->MyRelation = 'NONE';
            $ev->MyResponseStatus = null;
            $ev->MyReminderOffsetMinutes = null;
            unset($ev->ViewerIsParticipant);
            $visible[] = $ev;
        }

        $all = array_merge($visible, $this->maskBusyOnly($busy));
        usort($all, fn ($a, $b) => strcmp($a->StartDateTime, $b->StartDateTime));

        return $all;
    }

    /** واحدهایِ کاربرِ جاری (عضویتِ مستقیمِ فعال) با CanManageEvents */
    private function myUnits(): array
    {
        return $this->unitsCache[(int) Auth::id()] ??= DB::select('EXEC sp_Calendar_GetUserUnits @UserID = ?', [Auth::id()]);
    }

    /** عضوِ مستقیمِ این واحد + CALENDAR_UNIT_MANAGE */
    private function canManageUnit(int $unitId): bool
    {
        return collect($this->myUnits())->contains(fn ($u) => (int) $u->UnitID === $unitId && (int) $u->CanManageEvents === 1);
    }

    /** کاربر فقط به‌عنوانِ مدیرِ رویدادِ واحد (نه سازنده/مالک) اجازهٔ مدیریت دارد */
    private function isUnitManagerOnly(object $event, int $userId): bool
    {
        return $event->OrganizationalUnitID !== null
            && (int) $event->CreatedByUserID !== $userId
            && (int) $event->OwnerUserID !== $userId
            && (int) ($event->CanManage ?? 0) === 1;
    }

    /** آیا سازنده/مالک/یکی از شرکت‌کنندگانِ رویداد تقویمش را با سطحِ READ با کاربرِ جاری به اشتراک گذاشته؟ */
    private function hasReadShareFor(object $event, array $attendees): bool
    {
        $readOwners = collect(DB::select('EXEC sp_Calendar_GetSharedWithMe @UserID = ?', [Auth::id()]))
            ->filter(fn ($s) => $s->AccessLevel === 'READ')->map(fn ($s) => (int) $s->OwnerUserID)->all();
        if (!$readOwners) {
            return false;
        }
        $related = collect($attendees)->map(fn ($a) => (int) $a->UserID)
            ->push((int) $event->OwnerUserID, (int) $event->CreatedByUserID)->unique()->all();

        return (bool) array_intersect($readOwners, $related);
    }

    private function reminderOptionsList(): array
    {
        return [
            ['value' => null, 'label' => 'بدون یادآوری'],
            ['value' => 0, 'label' => 'هنگام شروع رویداد'],
            ['value' => 5, 'label' => '5 دقیقه قبل'],
            ['value' => 10, 'label' => '10 دقیقه قبل'],
            ['value' => 15, 'label' => '15 دقیقه قبل'],
            ['value' => 30, 'label' => '30 دقیقه قبل'],
            ['value' => 60, 'label' => '1 ساعت قبل'],
            ['value' => 1440, 'label' => '1 روز قبل'],
        ];
    }

    private function getMyReminder(int $eventId): ?int
    {
        $rows = DB::select(
            'EXEC sp_GetReminder @EntityType = ?, @EntityID = ?, @UserID = ?',
            [self::ENTITY_TYPE, $eventId, Auth::id()]
        );

        return isset($rows[0]) ? (int) $rows[0]->OffsetMinutes : null;
    }

    private function saveReminderFor(
        int $eventId,
        int $forUserId,
        string $startDateTime,
        ?int $offsetMinutes,
        int $byUserId,
        array $recurrence = []
    ): void {
        if ($offsetMinutes !== null && !in_array($offsetMinutes, self::REMINDER_OFFSETS, true)) {
            $offsetMinutes = null;
        }

        // برای رویدادهای تکرارشونده، لنگرِ یادآوری = شروعِ نخستین رخدادِ آینده
        // (نه شروعِ رخدادِ اصلی که ممکن است گذشته باشد).
        $anchor = $this->reminderAnchorStart(
            $startDateTime,
            $recurrence['type'] ?? 'NONE',
            (int) ($recurrence['interval'] ?? 1),
            $recurrence['endDate'] ?? null,
            $recurrence['weekDays'] ?? [],
            ($recurrence['type'] ?? 'NONE') !== 'NONE' ? CalendarOccurrenceStatuses::closedStarts($eventId) : []
        );

        DB::select(
            'EXEC sp_SaveReminder
                @EntityType = ?, @EntityID = ?, @UserID = ?, @OffsetMinutes = ?, @EntityStartDateTime = ?, @CreatedByUserID = ?, @Title = ?',
            [self::ENTITY_TYPE, $eventId, $forUserId, $offsetMinutes, $anchor, $byUserId, null]
        );
    }

    /**
     * «اکنون» بر اساس ساعتِ SQL Server.
     * داده‌های تقویم به‌صورت «ساعتِ دیواریِ SQL Server» ذخیره می‌شوند (SPها با SYSDATETIME کار می‌کنند
     * و فرانت‌اند هم همان ساعت محلی را می‌فرستد). چون Laravel روی UTC است، برای محاسبه‌ی رخدادها
     * باید از همین مرجعِ زمانی استفاده شود، نه Carbon::now().
     */
    private function sqlNow(): Carbon
    {
        $row = DB::selectOne('SELECT CONVERT(varchar(19), SYSDATETIME(), 120) AS n');

        return Carbon::parse($row->n);
    }

    /**
     * لنگرِ زمانیِ یادآوری برای یک رویداد.
     * NONE → همان شروعِ رویداد. تکرارشونده → شروعِ نخستین رخدادی که در آینده است
     * (اگر همه‌ی رخدادها گذشته باشند، همان شروعِ اصلی برگردانده می‌شود تا یادآوری یک‌بار نمایش داده و بسته شود).
     */
    private function reminderAnchorStart(string $masterStart, ?string $recType, int $interval, ?string $recEndDate, array $weekDays = [], array $skipStarts = []): string
    {
        if ($recType === null || $recType === 'NONE') {
            return $masterStart;
        }

        $next = $this->nextOccurrenceStart(
            Carbon::parse($masterStart),
            $recType,
            max(1, $interval),
            $this->sqlNow(),
            $recEndDate ? Carbon::parse($recEndDate)->endOfDay() : null,
            true, // شاملِ خودِ اکنون (رخدادی که همین حالا در جریان است)
            $weekDays,
            $skipStarts
        );

        return ($next ?? Carbon::parse($masterStart))->format('Y-m-d H:i:s');
    }

    /**
     * شروعِ نخستین رخدادِ سری تکرار که بعد از $after است (یا اگر $orAfter=true، بر یا بعد از آن).
     * اگر سری پیش از آن پایان یافته باشد، null برمی‌گرداند.
     */
    private function nextOccurrenceStart(
        Carbon $masterStart,
        string $recType,
        int $interval,
        Carbon $after,
        ?Carbon $seriesEnd = null,
        bool $orAfter = false,
        array $weekDays = [],
        array $skipStarts = []
    ): ?Carbon {
        return JalaliRecurrence::next($masterStart, $recType, $interval, $after, $seriesEnd, $orAfter, $weekDays, $skipStarts);
    }

    /**
     * پاسخِ ویرایش/جابه‌جایی: تغییرِ زمان/مدت/تمام‌روز/تکرار پاسخِ شرکت‌کنندگانِ قبلی را بازنشانی می‌کند (پچِ ۱۱۲؛ در SP)
     * و به آن‌ها یک‌بار اعلانِ «تغییرِ جلسه» می‌رسد — تعدادشان برایِ نمایش به ویرایشگر برمی‌گردد.
     */
    private function updatedResponse(string $message, array $spResult)
    {
        $reset = (int) ($spResult['ResponsesReset'] ?? 0);
        if ($reset > 0) {
            $message .= " پاسخِ {$reset} شرکت‌کننده به‌خاطرِ تغییرِ زمان بازنشانی شد و به آن‌ها اطلاع داده می‌شود.";
        }

        return response()->json(['success' => true, 'message' => $message, 'responsesReset' => $reset]);
    }

    /** همان قاعدهٔ sp_UpdateCalendarEvent (پچِ ۱۱۲): شروع، پایان، تمام‌روز یا قاعدهٔ تکرار عوض شده؟ */
    private function timingChanged(object $current, array $validated): bool
    {
        $norm = fn (?string $type, $interval, $endDate, $weekDays) => ($type ?? 'NONE') === 'NONE'
            ? ['NONE', null, null, []]
            : [$type, (int) ($interval ?: 1), $endDate ? Carbon::parse($endDate)->toDateString() : null,
                $this->weekDaysOf(['RecurrenceType' => $type, 'RecurrenceWeekDays' => JalaliRecurrence::parseWeekDays($weekDays)])];

        return Carbon::parse($current->StartDateTime)->toDateTimeString() !== Carbon::parse($validated['StartDateTime'])->toDateTimeString()
            || Carbon::parse($current->EndDateTime)->toDateTimeString() !== Carbon::parse($validated['EndDateTime'])->toDateTimeString()
            || (bool) (int) $current->IsAllDay !== (bool) ($validated['IsAllDay'] ?? false)
            || $norm($current->RecurrenceType, $current->RecurrenceInterval, $current->RecurrenceEndDate, $current->RecurrenceWeekDays ?? null)
                !== $norm($validated['RecurrenceType'] ?? 'NONE', $validated['RecurrenceInterval'] ?? 1, $validated['RecurrenceEndDate'] ?? null, $validated['RecurrenceWeekDays'] ?? []);
    }

    /** یادآوری‌هایِ فعالِ کاربرانِ مرتبط با رویداد (به‌جز $skip) با همان فاصله به شروعِ تازه منتقل می‌شوند */
    private function reanchorReminders(int $eventId, string $start, array $recurrence, int $byUserId, array $skip): void
    {
        $event = DB::select('EXEC sp_GetCalendarEvent @EventID = ?, @UserID = ?', [$eventId, $byUserId])[0] ?? null;
        if (!$event) {
            return;
        }
        $users = collect(DB::select('EXEC sp_GetCalendarEventAttendees @EventID = ?', [$eventId]))->pluck('UserID')
            ->push($event->CreatedByUserID, $event->OwnerUserID)
            ->map(fn ($v) => (int) $v)->unique()->reject(fn ($u) => in_array($u, $skip, true));

        foreach ($users as $uid) {
            $row = DB::select('EXEC sp_GetReminder @EntityType = ?, @EntityID = ?, @UserID = ?', [self::ENTITY_TYPE, $eventId, $uid])[0] ?? null;
            if ($row) {
                $this->saveReminderFor($eventId, $uid, $start, (int) $row->OffsetMinutes, $byUserId, $recurrence);
            }
        }
    }

    /** پایانِ تکرار (شاملِ همان روز) پیش از روزِ شروعِ رویداد → سریِ خالی/نامعتبر */
    private function recurrenceEndIsMissing(array $validated): bool
    {
        return ($validated['RecurrenceType'] ?? 'NONE') !== 'NONE' && empty($validated['RecurrenceEndDate']);
    }

    private function recurrenceEndsBeforeStart(array $validated): bool
    {
        if (($validated['RecurrenceType'] ?? 'NONE') === 'NONE' || empty($validated['RecurrenceEndDate'])) {
            return false;
        }

        return Carbon::parse($validated['RecurrenceEndDate'])->toDateString() < Carbon::parse($validated['StartDateTime'])->toDateString();
    }

    /** استخراج زمینه‌ی تکرار از داده‌ی اعتبارسنجی‌شده‌ی رویداد */
    private function recurrenceContext(array $validated): array
    {
        return [
            'type'     => $validated['RecurrenceType'] ?? 'NONE',
            'interval' => (int) ($validated['RecurrenceInterval'] ?? 1),
            'endDate'  => ($validated['RecurrenceType'] ?? 'NONE') !== 'NONE'
                ? ($validated['RecurrenceEndDate'] ?? null)
                : null,
            'weekDays' => $this->weekDaysOf($validated),
        ];
    }

    /**
     * روزهایِ هفتهٔ تکرار — هفتگی (پچِ ۱۲۷): روزهایِ وقوع (خالی = همان روزِ شروع)؛ روزانه/ماهانه/سالانه (پچِ ۱۲۸): فیلترِ روزهایِ
     * مجاز (همهٔ ۷ روز = بدونِ فیلتر → خالی ذخیره می‌شود).
     */
    private function weekDaysOf(array $validated): array
    {
        $type = $validated['RecurrenceType'] ?? 'NONE';
        if ($type === 'NONE') {
            return [];
        }
        $days = JalaliRecurrence::parseWeekDays($validated['RecurrenceWeekDays'] ?? []);

        return $type !== 'WEEKLY' && count($days) === 7 ? [] : $days;
    }

    private function validateEvent(Request $request, bool $forUpdate = false): array
    {
        return $request->validate([
            'Title'                 => ($forUpdate ? 'sometimes|nullable' : 'required') . '|string|max:250', // در ویرایش ثابت است
            'Description'           => 'nullable|string',
            // پچِ ۱۳۸ — ارتباطِ رویداد با پروژه، طرف‌حساب و فردِ مرتبط (نبودنِ کلید = همان قبلی)
            'LinkedProjectIDs'      => 'nullable|array|max:50',
            'LinkedProjectIDs.*'    => 'integer|min:1',
            'LinkedPartyIDs'        => 'nullable|array|max:50',
            'LinkedPartyIDs.*'      => 'integer|min:1',
            'LinkedPersonIDs'       => 'nullable|array|max:50',
            'LinkedPersonIDs.*'     => 'integer|min:1',
            'StartDateTime'         => 'required|date',
            'EndDateTime'           => 'required|date|after_or_equal:StartDateTime',
            'IsAllDay'              => 'boolean',
            'Color'                 => ['nullable', 'string', 'regex:/^#[0-9a-fA-F]{6}$/'], // در ویرایش هم (با همان دسترسیِ ویرایش)
            'Status'                => 'nullable|in:' . self::EVENT_STATUSES,
            'RecurrenceType'        => 'nullable|in:NONE,DAILY,WEEKLY,MONTHLY,YEARLY',
            'RecurrenceInterval'    => 'nullable|integer|min:1|max:365',
            'RecurrenceEndDate'     => 'nullable|date',
            // پچِ ۱۲۷: روزهایِ هفتهٔ تکرارِ هفتگی (۰=شنبه … ۶=جمعه)
            'RecurrenceWeekDays'    => 'nullable|array',
            'RecurrenceWeekDays.*'  => 'integer|between:0,6',
            'OwnerUserID'           => 'nullable|integer',
            'OrganizationalUnitID'  => 'nullable|integer',
            'AttendeeUserIDs'       => 'nullable|array',
            'AttendeeUserIDs.*'     => 'integer',
            'AttendeeReminders'     => 'nullable|array',
            'ReminderOffsetMinutes' => 'nullable|integer|in:0,5,10,15,30,60,1440',
            'IsPrivate'             => 'nullable|boolean',
        ]);
    }

    // ---------- دسترسی ----------

    private function loadPermissions(): array
    {
        $userId = (int) Auth::id();
        return collect(RequestPermissions::rows($userId))->pluck('PermissionCode')->all();
    }

    private function userCan(string $code): bool
    {
        return in_array($code, $this->loadPermissions(), true);
    }

    private function authorizeCalendar(string $code): void
    {
        if (!$this->userCan($code)) {
            abort(403, 'شما دسترسی لازم برای این عملیات را ندارید.');
        }
    }

    /** فقط کدهای گروه Calendar — برای ارسال به فرانت‌اند */
    private function calendarPermissions(): array
    {
        return array_values(array_filter($this->loadPermissions(), fn ($c) => str_starts_with($c, 'CALENDAR_')));
    }
}
