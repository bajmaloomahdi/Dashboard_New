<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;
use Tests\Concerns\CreatesCrmRelatedPerson;

class CrmFollowUpCalendarTest extends TestCase
{
    use CreatesCrmRelatedPerson, CreatesPermissionlessUser, DatabaseTransactions;

    private function party(): int
    {
        return (int) $this->actingAs(User::findOrFail(2))->postJson('/crm/parties', [
            'partyNature' => 'LEGAL',
            'officialName' => 'طرف‌حساب آزمون تقویم ' . Str::uuid(),
            'identifierNumber' => (string) random_int(10_000_000_000, 99_999_999_999),
        ])->assertOk()->json('partyId');
    }

    private function typeId(string $code): int
    {
        return (int) DB::table('CrmInteractionTypes')->where('Code', $code)->value('InteractionTypeID');
    }

    private function linkedEvent(int $interactionId): int
    {
        return (int) DB::table('CalendarEventLinks')->where('CrmInteractionID', $interactionId)->value('EventID');
    }

    private function reminders(int $eventId)
    {
        return DB::table('Reminders')->where('EntityType', 'CALENDAR_EVENT')->where('EntityID', $eventId)->where('IsActive', 1);
    }

    public function test_private_follow_up_reuses_event_and_transfers_then_cancels_the_reminder(): void
    {
        $party = $this->party();
        $nextOwner = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($nextOwner, ['CRM_VIEW', 'CALENDAR_VIEW']);
        $input = [
            'partyId' => $party, 'personId' => $this->createCrmRelatedPerson($party), 'interactionTypeId' => $this->typeId('FOLLOWUP'),
            'subject' => 'پیگیری آزمون', 'description' => 'توضیحات خصوصی پیگیری',
            'interactionDate' => '2099-08-01 10:30:00', 'requestId' => (string) Str::uuid(),
        ];
        $id = (int) $this->postJson('/crm/interactions', $input)->assertOk()->json('interactionId');
        $this->postJson('/crm/interactions', $input)->assertOk()->assertJsonPath('interactionId', $id);
        $event = $this->linkedEvent($id);
        $this->assertGreaterThan(0, $event);
        $this->assertSame(1, $this->reminders($event)->count());
        $this->getJson("/calendar/events/{$event}")->assertOk()
            ->assertJsonPath('event.Description', $input['description'])
            ->assertJsonPath('links.0.LinkType', 'CRM_INTERACTION')
            ->assertJsonPath('links.0.PartyID', $party)
            ->assertJsonPath('managedByCrm', true);

        $initial = DB::table('CrmInteractions')->where('InteractionID', $id)->value('Date_InsertFirst');
        $edit = array_merge($input, [
            'interactionId' => $id, 'ownerUserId' => $nextOwner,
            'interactionDate' => '2099-08-02 12:45:00', 'expectedVersion' => $initial,
        ]);
        $this->postJson('/crm/interactions', $edit)->assertOk();
        $this->postJson('/crm/interactions', $edit)->assertUnprocessable();
        $this->assertSame($event, $this->linkedEvent($id));
        $this->assertSame(1, $this->reminders($event)->count());
        $this->assertSame($nextOwner, (int) $this->reminders($event)->value('UserID'));
        $this->assertDatabaseHas('Reminders', ['EntityID' => $event, 'EntityType' => 'CALENDAR_EVENT', 'UserID' => 2, 'IsActive' => 0]);
        $this->getJson("/calendar/events/{$event}")->assertNotFound();
        $this->actingAs(User::findOrFail($nextOwner))->getJson("/calendar/events/{$event}")->assertOk();

        $this->actingAs(User::findOrFail(2))->postJson("/crm/interactions/{$id}/toggle", ['isActive' => false])->assertOk();
        $this->postJson("/crm/interactions/{$id}/toggle", ['isActive' => false])->assertOk();
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Status' => 'CANCELLED']);
        $this->assertSame(0, $this->reminders($event)->count());
        $this->postJson("/crm/interactions/{$id}/toggle", ['isActive' => true])->assertOk();
        $this->assertSame(1, $this->reminders($event)->count());
        $this->postJson("/crm/interactions/{$id}/status", ['status' => 'CANCELED'])->assertOk();
        $this->assertSame(0, $this->reminders($event)->count());
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Status' => 'CANCELLED']);
    }

    public function test_due_popup_and_completion_and_no_historical_backfill(): void
    {
        $party = $this->party();
        $owner = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($owner, ['CRM_VIEW', 'CALENDAR_VIEW']);
        $input = [
            'partyId' => $party, 'personId' => $this->createCrmRelatedPerson($party), 'interactionTypeId' => $this->typeId('FOLLOWUP'),
            'subject' => 'یادآوری آزمون', 'ownerUserId' => $owner,
        ];
        $pastId = (int) $this->postJson('/crm/interactions', $input + ['interactionDate' => '2020-01-01 10:00:00'])
            ->assertOk()->json('interactionId');
        $this->assertSame(0, $this->linkedEvent($pastId));

        $startAt = DB::selectOne("SELECT CONVERT(varchar(19), DATEADD(SECOND, 3, SYSDATETIME()), 120) AS StartAt")->StartAt;
        $id = (int) $this->postJson('/crm/interactions', $input + ['interactionDate' => $startAt])->assertOk()->json('interactionId');
        $event = $this->linkedEvent($id);
        $reminderId = (int) $this->reminders($event)->value('ReminderID');
        $this->assertGreaterThan(0, $reminderId);
        DB::unprepared("WAITFOR DELAY '00:00:04'");
        $this->actingAs(User::findOrFail($owner))
            ->getJson('/calendar/reminders/due', ['X-Reminder-Owner' => (string) Str::uuid()])
            ->assertOk()->assertJsonCount(1, 'reminders');
        $this->getJson('/calendar/reminders/due', ['X-Reminder-Owner' => (string) Str::uuid()])
            ->assertOk()->assertJsonCount(0, 'reminders');
        $this->actingAs(User::findOrFail(2))->postJson("/crm/interactions/{$id}/status", ['status' => 'DONE'])->assertOk();
        $this->assertSame(0, $this->reminders($event)->count());
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Status' => 'DONE']);
        $this->postJson("/crm/interactions/{$id}/toggle", ['isActive' => false])->assertOk();
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Status' => 'CANCELLED']);
        $this->postJson("/crm/interactions/{$id}/toggle", ['isActive' => true])->assertOk();
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Status' => 'DONE']);
        $this->assertSame(0, $this->reminders($event)->count());
    }

    public function test_failure_in_inline_follow_up_rolls_back_parent_interaction(): void
    {
        $party = $this->party();
        $request = (string) Str::uuid();
        $this->postJson('/crm/interactions', [
            'partyId' => $party, 'personId' => $this->createCrmRelatedPerson($party), 'interactionTypeId' => $this->typeId('CALL'),
            'subject' => 'تماس آزمون تراکنش', 'interactionDate' => '2099-08-01 11:00:00', 'requestId' => $request,
            'followUp' => [
                'interactionTypeId' => $this->typeId('NOTE'), 'subject' => 'نوع نامعتبر برای پیگیری',
                'interactionDate' => '2099-08-02 11:00:00', 'requestId' => (string) Str::uuid(),
            ],
        ])->assertUnprocessable();
        $this->assertDatabaseMissing('CrmInteractions', ['CalendarRequestID' => $request]);
    }

    public function test_rescheduling_across_now_keeps_the_same_event_and_calendar_cannot_edit_or_delete_it(): void
    {
        $party = $this->party();
        $payload = ['partyId' => $party, 'personId' => $this->createCrmRelatedPerson($party), 'interactionTypeId' => $this->typeId('FOLLOWUP'), 'subject' => 'آزمون تغییر موعد'];
        $id = (int) $this->postJson('/crm/interactions', $payload + ['interactionDate' => '2099-06-15 17:20:00'])
            ->assertOk()->json('interactionId');
        $event = $this->linkedEvent($id);
        $previousReminder = (int) $this->reminders($event)->value('ReminderID');
        $this->putJson("/calendar/events/{$event}", ['Title' => 'عنوان ناسازگار'])->assertUnprocessable();
        $this->deleteJson("/calendar/events/{$event}")->assertUnprocessable();

        $this->postJson('/crm/interactions', $payload + ['interactionId' => $id, 'interactionDate' => '2020-06-15 17:20:00'])->assertOk();
        $this->assertSame(0, $this->reminders($event)->count());

        $this->postJson('/crm/interactions', array_merge($payload, [
            'interactionId' => $id, 'interactionDate' => '2099-06-17 09:25:00',
            'subject' => 'عنوان تازه', 'description' => 'متن تازه',
        ]))->assertOk();
        $this->assertSame($event, $this->linkedEvent($id));
        $this->assertDatabaseHas('CalendarEvents', ['EventID' => $event, 'Description' => 'متن تازه', 'StartDateTime' => '2099-06-17 09:25:00']);
        $this->assertSame(1, $this->reminders($event)->count());
        $this->assertDatabaseHas('Reminders', ['ReminderID' => $previousReminder, 'IsActive' => 0]);
        $this->assertDatabaseHas('Reminders', ['EntityID' => $event, 'RemindAt' => '2099-06-17 09:25:00', 'IsActive' => 1]);
    }
}
