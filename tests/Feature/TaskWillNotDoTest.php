<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesWorkflowLetterStaff;
use Tests\TestCase;

class TaskWillNotDoTest extends TestCase
{
    use CreatesWorkflowLetterStaff, DatabaseTransactions;

    public function test_standalone_task_keeps_its_history_and_is_counted_separately(): void
    {
        $this->createWorkflowLetterStaff();
        $id = $this->sendTask('2020-01-01');
        $original = $this->details($id)[0];
        $revision = $this->revision($id);
        $this->assertSame([1, 0, 0, 1, 0], $this->counts());

        $this->actingAs(User::findOrFail($this->starterId))->post("/messages/{$id}/status", [
            'MessageStatusID' => 6, 'ExpectedRevision' => $revision,
        ])->assertForbidden();
        $this->assertFalse((bool) DB::selectOne('EXEC dbo.sp_UpdateMessageDetailStatus ?, ?, 6, NULL, ?, ?', [
            $id, $this->starterId, $this->starterId, $revision,
        ])->Success);
        $this->actingAs(User::findOrFail($this->managerId));
        $this->post("/messages/{$id}/status", [
            'MessageStatusID' => 6, 'ExpectedRevision' => $revision, 'Description' => 'دلیل آزمایشی',
        ])->assertRedirect()->assertSessionHasNoErrors();

        $details = $this->details($id);
        $this->assertEquals($original, $details[0]);
        $this->assertSame('دلیل آزمایشی', $details[1]->Description);
        $this->assertSame(6, (int) $details[1]->MessageStatusID);
        $this->assertSame([0, 0, 0, 0, 1], $this->counts());
        $dashboard = $this->get('/dashboard')->assertOk()->viewData('page')['props'];
        $this->assertSame(1, (int) $dashboard['messagePriorityStats'][0]->WillNotDoCount);
        $this->assertDatabaseHas('UserNotifications', ['MessageID' => $id, 'UserID' => $this->starterId, 'IsRead' => 0]);

        $cartable = $this->get('/messages')->assertOk()->viewData('page')['props'];
        $this->assertFalse((bool) collect($cartable['messages'])->firstWhere('MessageID', $id)['CanAct']);
        $archive = $this->actingAs(User::findOrFail($this->starterId))
            ->get('/messages/archive?category=task&statuses%5B0%5D=6')->assertOk()->viewData('page')['props'];
        $this->assertContains($id, array_map('intval', array_column($archive['messages'], 'MessageID')));
        $this->actingAs(User::findOrFail($this->managerId));
        $this->postJson("/messages/{$id}/forward", ['ToUserID' => $this->starterId])
            ->assertUnprocessable();
        $stale = DB::selectOne('EXEC dbo.sp_UpdateMessageDetailStatus ?, ?, 3, NULL, ?, ?', [
            $id, $this->managerId, $this->managerId, $revision,
        ]);
        $this->assertNotSame($revision, $this->revision($id));
        $this->assertFalse((bool) $stale->Success, $stale->Message);
        $this->assertCount(2, $this->details($id));

        $revision = $this->revision($id);
        $this->actingAs(User::findOrFail($this->otherId))->post("/messages/{$id}/status", [
            'MessageStatusID' => 3, 'ExpectedRevision' => $revision,
        ])->assertForbidden();
        $this->actingAs(User::findOrFail($this->managerId))->post("/messages/{$id}/status", [
            'MessageStatusID' => 3, 'ExpectedRevision' => $revision,
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertSame([1, 1, 0, 1, 0], $this->counts());
        $details = $this->details($id);
        $this->assertSame([1, 6, 3], array_map('intval', array_column($details, 'MessageStatusID')));
        $this->assertNull($details[2]->Description);
        $this->assertSame('دلیل آزمایشی', $details[1]->Description);
        $this->post("/messages/{$id}/status", [
            'MessageStatusID' => 4, 'ExpectedRevision' => $this->revision($id),
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertSame([0, 0, 1, 0, 0], $this->counts());
    }

    public function test_project_task_blocks_queued_and_snoozed_reminders_and_resumes_only_future_ones(): void
    {
        $this->createWorkflowLetterStaff();
        $title = 'P257 project '.Str::uuid();
        $this->actingAs(User::findOrFail($this->managerId))->post('/projects', [
            'ProjectTitle' => $title, 'ProjectStatusID' => 1,
            'ResponsibleUserID' => $this->managerId, 'MemberUserIDs' => [$this->starterId],
        ])->assertRedirect()->assertSessionHasNoErrors();
        $projectId = (int) DB::table('Projects')->where('ProjectTitle', $title)->soleValue('ProjectID');
        $this->postJson("/projects/{$projectId}/tasks", [
            'ToUserID' => $this->starterId, 'msgPriorityID' => 1,
            'MessageText' => 'P257 task', 'DueDate' => '2099-01-01',
        ])->assertOk()->assertJsonPath('success', true);
        $id = (int) DB::table('ProjectMessages')->where('ProjectID', $projectId)->soleValue('MessageID');
        $eventId = (int) DB::table('CalendarEventLinks')->where('LinkType', 'MESSAGE')->where('EntityID', $id)->soleValue('EventID');
        $soon = DB::scalar("SELECT CONVERT(varchar(19), DATEADD(minute, 30, SYSDATETIME()), 120)");
        $past = DB::scalar("SELECT CONVERT(varchar(19), DATEADD(minute, -10, SYSDATETIME()), 120)");
        $future = DB::table('Reminders')->insertGetId([
            'EntityType' => 'CALENDAR_EVENT', 'EntityID' => $eventId,
            'UserID' => $this->starterId, 'OffsetMinutes' => 0, 'RemindAt' => $soon,
        ], 'ReminderID');
        $overdue = DB::table('Reminders')->insertGetId([
            'EntityType' => 'MESSAGE', 'EntityID' => $id,
            'UserID' => $this->starterId, 'OffsetMinutes' => 0, 'RemindAt' => $past,
        ], 'ReminderID');
        $sent = DB::table('Reminders')->insertGetId([
            'EntityType' => 'CALENDAR_EVENT', 'EntityID' => $eventId,
            'UserID' => $this->managerId, 'OffsetMinutes' => 0, 'RemindAt' => $soon, 'IsSent' => 1,
        ], 'ReminderID');
        $this->assertTrue((bool) DB::selectOne("EXEC dbo.sp_Notification_Snooze ?, 5, 'MESSAGE', ?", [$this->starterId, $id])->Success);
        DB::table('NotificationSnoozes')->where('UserID', $this->starterId)->where('SourceKind', 'MESSAGE')
            ->where('SourceID', $id)->update(['SnoozedUntil' => $past]);
        $snooze = (int) DB::table('NotificationSnoozes')->where('UserID', $this->starterId)
            ->where('SourceKind', 'MESSAGE')->where('SourceID', $id)->soleValue('SnoozeID');
        $queue = function (string $type, int $source, string $at, string $kind, ?int $user = null): int {
            return (int) DB::table('PushOutbox')->insertGetId([
                'SourceType' => $type, 'SourceID' => $source, 'SourceVersion' => $at, 'EventAt' => $at,
                'UserID' => $user ?? $this->starterId, 'Kind' => $kind, 'TargetUrl' => '/calendar',
                'Tag' => 'p257-fixture', 'Status' => 'SENDING', 'LockedBy' => 'p257', 'LockedUntil' => '2099-01-01',
            ], 'PushOutboxID');
        };
        $futureOutbox = $queue('REMINDER', $future, $soon, 'REMINDER');
        $sentOutbox = $queue('REMINDER', $sent, $soon, 'REMINDER', $this->managerId);
        $validity = fn (int $outbox) => DB::selectOne("EXEC dbo.sp_Push_CheckOutbox ?, 'p257'", [$outbox])->Validity;

        $this->actingAs(User::findOrFail($this->starterId));
        $this->post("/messages/{$id}/status", [
            'MessageStatusID' => 6, 'ExpectedRevision' => $this->revision($id, $this->starterId),
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertNull($this->details($id)[1]->Description);
        $task = collect($this->getJson("/projects/{$projectId}/tasks")->assertOk()->json('tasks'))->firstWhere('MessageID', $id);
        $this->assertSame('انجام نخواهد شد', $task['MessageStatusName']);
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $eventId, 'Status' => 'CONFIRMED', 'StartDateTime' => '2099-01-01 13:00:00']);
        $this->assertNull(DB::selectOne('EXEC dbo.sp_GetReminderById ?, ?', [$future, $this->starterId]));
        $this->assertNotContains($overdue, array_map('intval', array_column(DB::select('EXEC dbo.sp_GetDueCalendarReminders ?', [$this->starterId]), 'ReminderID')));
        $this->assertFalse((bool) DB::selectOne('EXEC dbo.sp_Calendar_SnoozeReminder ?, ?, 5', [$future, $this->starterId])->Success);
        $this->assertFalse((bool) DB::selectOne('EXEC dbo.sp_Calendar_RollReminder ?, ?, ?', [$future, $soon, '2099-01-02'])->Rolled);
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_ClaimReminderPopup ?, ?, ?, ?', [
            $this->starterId, $overdue, $past, (string) Str::uuid(),
        ])->Claimed);
        $this->assertNotContains($snooze, array_map('intval', array_column(DB::select('EXEC dbo.sp_Notification_GetDueSnoozes ?', [$this->starterId]), 'SnoozeID')));
        $this->assertFalse((bool) DB::selectOne("EXEC dbo.sp_Notification_Snooze ?, 5, 'MESSAGE', ?", [$this->starterId, $id])->Success);
        DB::selectOne('EXEC dbo.sp_Push_Activate @Enable = 1, @ResetBoundary = 1');
        DB::update('UPDATE dbo.PushState SET ActivatedAt = DATEADD(minute, -20, SYSDATETIME()) WHERE PushStateID = 1');
        $this->assertTrue((bool) DB::selectOne('EXEC dbo.sp_Push_Enqueue')->Success);
        $this->assertDatabaseMissing('PushOutbox', ['SourceType' => 'REMINDER', 'SourceID' => $overdue]);
        $this->assertDatabaseMissing('PushOutbox', ['SourceType' => 'SNOOZE', 'SourceID' => $snooze]);

        // Simulate records already claimed by a worker before the task closed.
        $oldOutbox = $queue('REMINDER', $overdue, $past, 'REMINDER');
        $snoozedOutbox = $queue('SNOOZE', $snooze, $past, 'TASK');
        foreach ([$futureOutbox, $oldOutbox, $snoozedOutbox] as $outbox) {
            $this->assertSame('SKIPPED_INVALID', $validity($outbox));
        }

        $this->post("/messages/{$id}/status", [
            'MessageStatusID' => 3, 'ExpectedRevision' => $this->revision($id, $this->starterId),
        ])->assertRedirect()->assertSessionHasNoErrors();
        $this->assertNotNull(DB::selectOne('EXEC dbo.sp_GetReminderById ?, ?', [$future, $this->starterId]));
        $this->assertNull(DB::selectOne('EXEC dbo.sp_GetReminderById ?, ?', [$overdue, $this->starterId]));
        $this->assertFalse((bool) DB::selectOne('EXEC dbo.sp_Calendar_SnoozeReminder ?, ?, 5', [$overdue, $this->starterId])->Success);
        $this->assertSame('SKIPPED_INVALID', $validity($oldOutbox));
        $this->assertSame('SKIPPED_INVALID', $validity($snoozedOutbox));
        $this->assertSame('SKIPPED_ACKNOWLEDGED', $validity($sentOutbox));
        $this->assertSame('OK', $validity($futureOutbox));
    }

    private function sendTask(string $dueDate): int
    {
        $subject = 'P257 '.Str::uuid();
        $this->actingAs(User::findOrFail($this->starterId))->post('/messages', [
            'MessageTypeID' => DB::table('MessageTypes')->where('MessageTypeCode', 102)->value('MessageTypeID'),
            'msgPriorityID' => 1, 'Subject' => $subject, 'MessageText' => 'وظیفهٔ آزمایشی',
            'RecipientType' => 1, 'RecipientUserIDs' => [$this->managerId], 'DueDate' => $dueDate,
        ])->assertRedirect()->assertSessionHasNoErrors();

        return (int) DB::table('Messages')->where('Subject', $subject)->soleValue('MessageID');
    }

    private function revision(int $message, ?int $user = null): string
    {
        return (string) DB::selectOne('EXEC dbo.sp_GetPersonalCartableMessageState ?, ?', [$user ?? $this->managerId, $message])->Revision;
    }

    private function details(int $message): array
    {
        return DB::select('EXEC dbo.sp_GetMessageDetailsList ?', [$message]);
    }

    private function counts(): array
    {
        $row = DB::selectOne('EXEC dbo.sp_GetUserMessagePriorityStats ?', [$this->managerId]);

        return array_map('intval', [$row->OpenTaskCount, $row->InProgressTaskCount, $row->CompletedTaskCount, $row->OverdueTaskCount, $row->WillNotDoCount]);
    }
}
