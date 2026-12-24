<?php

namespace Tests\Feature\Push;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesCrmRelatedPerson;

class CrmFollowUpPushTest extends PushTestCase
{
    use CreatesCrmRelatedPerson;

    public function test_revoking_crm_access_after_queueing_suppresses_the_reminder_and_protects_calendar_content(): void
    {
        $recipient = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($recipient, ['CRM_VIEW', 'CALENDAR_VIEW', 'CALENDAR_COMMENT_VIEW', 'CALENDAR_COMMENT_ADD']);
        $endpoint = $this->subscribe($recipient);
        $active = $this->createFollowUp($recipient);
        $eventId = (int) DB::table('CalendarEventLinks')->where('CrmInteractionID', $active)->value('EventID');
        $this->actingAs(User::findOrFail($recipient))
            ->postJson("/calendar/events/{$eventId}/comments", ['Text' => 'توضیح خصوصی آزمون'])
            ->assertOk();
        $this->activate(2);
        DB::update("UPDATE dbo.Reminders SET RemindAt = DATEADD(SECOND, -1, SYSDATETIME()) WHERE EntityType = N'CALENDAR_EVENT' AND EntityID = ?", [$eventId]);
        $this->store()->enqueue(null);
        $this->assertCount(1, $this->outbox($recipient, 'REMINDER'));

        DB::delete("DELETE rp FROM dbo.RolePermissions rp JOIN dbo.UserRoles ur ON ur.RoleID=rp.RoleID
            JOIN dbo.Permissions p ON p.PermissionID=rp.PermissionID WHERE ur.UserID=? AND p.PermissionCode=N'CRM_VIEW'", [$recipient]);

        config(['push.reminder_details' => false]);
        $this->dispatch();
        $this->assertCount(0, $this->fake->sentTo($endpoint));
        $this->assertSame('SKIPPED_INVALID', $this->outbox($recipient, 'REMINDER')[0]->Status);
        $this->getJson("/calendar/events/{$eventId}")->assertNotFound();
        $this->getJson("/calendar/events/{$eventId}/comments")->assertForbidden();
        $this->getJson('/calendar/reminders/due')->assertOk()->assertJsonCount(0, 'reminders');
    }

    public function test_disabling_the_recipient_after_queueing_blocks_both_delivery_and_existing_calendar_access(): void
    {
        $recipient = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($recipient, ['CRM_VIEW', 'CALENDAR_VIEW']);
        $endpoint = $this->subscribe($recipient);
        $interaction = $this->createFollowUp($recipient);
        $event = $this->queueDueFollowUp($interaction);
        $this->actingAs(User::findOrFail($recipient))->getJson("/calendar/events/{$event}")->assertOk();
        DB::table('Users')->where('UserID', $recipient)->update(['IsActive' => 0]);

        $this->dispatch();
        $this->assertCount(0, $this->fake->sentTo($endpoint));
        $this->assertSame('SKIPPED_INVALID', $this->outbox($recipient, 'REMINDER')[0]->Status);
        $this->actingAs(User::findOrFail($recipient))->getJson("/calendar/events/{$event}")->assertUnauthorized();
        $this->assertGuest();
        $this->getJson('/calendar/reminders/due')->assertUnauthorized();
    }

    public function test_cancellation_between_worker_claim_and_delivery_prevents_send(): void
    {
        $recipient = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($recipient, ['CRM_VIEW', 'CALENDAR_VIEW']);
        $endpoint = $this->subscribe($recipient);
        $interaction = $this->createFollowUp($recipient);
        $this->queueDueFollowUp($interaction);
        $outbox = $this->outbox($recipient, 'REMINDER')[0];

        $claimed = $this->store()->claimBatch('crm-cancel-worker', 20, 120);
        $this->assertContains((int) $outbox->PushOutboxID, array_map('intval', array_column($claimed, 'PushOutboxID')));
        $this->postJson("/crm/interactions/{$interaction}/status", ['status' => 'CANCELED'])->assertOk();
        $this->assertSame('SKIPPED_ACKNOWLEDGED', $this->store()->checkOutbox((int) $outbox->PushOutboxID, 'crm-cancel-worker')->Validity);
        $this->expireFixtureLease((int) $outbox->PushOutboxID);
        $this->dispatch();
        $this->assertCount(0, $this->fake->sentTo($endpoint));
    }

    public function test_worker_reclaims_the_expired_follow_up_lease_and_dispatch_replay_does_not_send_twice(): void
    {
        $recipient = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($recipient, ['CRM_VIEW', 'CALENDAR_VIEW']);
        $endpoint = $this->subscribe($recipient);
        $interaction = $this->createFollowUp($recipient);
        $this->queueDueFollowUp($interaction);
        $this->store()->enqueue(null);
        $outbox = $this->outbox($recipient, 'REMINDER');
        $this->assertCount(1, $outbox);
        $id = (int) $outbox[0]->PushOutboxID;
        $claimed = $this->store()->claimBatch('crm-stopped-worker', 20, 120);
        $this->assertContains($id, array_map('intval', array_column($claimed, 'PushOutboxID')));
        $concurrentClaim = $this->store()->claimBatch('crm-other-worker', 20, 120);
        $this->assertNotContains($id, array_map('intval', array_column($concurrentClaim, 'PushOutboxID')));
        $this->expireFixtureLease($id);

        $this->dispatch();
        $this->dispatch();
        $sent = $this->fake->sentTo($endpoint);
        $this->assertCount(1, $sent);
        $this->assertSame('SENT', $this->outbox($recipient, 'REMINDER')[0]->Status);
        $this->assertStringNotContainsString('توضیحات ساختگی', $sent[0]['payload']['body']);
        $this->assertStringNotContainsString('پیگیری موقت آزمون Push', $sent[0]['payload']['body']);
    }

    private function queueDueFollowUp(int $interaction): int
    {
        $event = (int) DB::table('CalendarEventLinks')->where('CrmInteractionID', $interaction)->value('EventID');
        $this->activate(2);
        DB::update("UPDATE dbo.Reminders SET RemindAt = DATEADD(SECOND, -1, SYSDATETIME()) WHERE EntityType = N'CALENDAR_EVENT' AND EntityID = ?", [$event]);
        $this->store()->enqueue(null);

        return $event;
    }

    private function expireFixtureLease(int $outboxId): void
    {
        DB::update('UPDATE dbo.PushOutbox SET LockedUntil = DATEADD(SECOND, -1, SYSDATETIME()) WHERE PushOutboxID = ?', [$outboxId]);
    }

    private function createFollowUp(int $recipient): int
    {
        $actor = User::findOrFail(self::USER_SENDER);
        $party = (int) $this->actingAs($actor)->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'آزمون کنترل یادآوری ' . Str::uuid(),
            'identifierNumber' => (string) random_int(10_000_000_000, 99_999_999_999),
        ])->assertOk()->json('partyId');
        $start = DB::selectOne("SELECT CONVERT(varchar(19), DATEADD(MINUTE, 1, SYSDATETIME()), 120) AS StartsAt")->StartsAt;

        return (int) $this->postJson('/crm/interactions', [
            'partyId' => $party,
            'personId' => $this->createCrmRelatedPerson($party),
            'interactionTypeId' => DB::table('CrmInteractionTypes')->where('Code', 'FOLLOWUP')->value('InteractionTypeID'),
            'subject' => 'پیگیری موقت آزمون Push',
            'description' => 'توضیحات ساختگی',
            'interactionDate' => $start,
            'ownerUserId' => $recipient,
            'requestId' => (string) Str::uuid(),
        ])->assertOk()->json('interactionId');
    }
}
