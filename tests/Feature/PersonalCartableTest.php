<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class PersonalCartableTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_a_change_after_loading_detail_remains_unseen_and_receipts_are_personal(): void
    {
        $sender = $this->createUserWithoutRoles();
        $first = $this->createUserWithoutRoles();
        $second = $this->createUserWithoutRoles();
        $outsider = $this->createUserWithoutRoles();
        $subject = 'CARTABLE_TEST_' . bin2hex(random_bytes(6));
        $this->actingAs(User::findOrFail($sender))->post('/messages', [
            'MessageTypeID' => DB::table('MessageTypes')->where('MessageTypeCode', 101)->value('MessageTypeID'),
            'msgPriorityID' => DB::table('msgPriorities')->where('IsActive', 1)->min('msgPriorityID'),
            'Subject' => $subject,
            'RecipientType' => 1,
            'RecipientUserIDs' => [$first, $second],
        ])->assertSessionHasNoErrors();

        $id = (int) DB::table('Messages')->where('Subject', $subject)->soleValue('MessageID');
        $this->actingAs(User::findOrFail($first));
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
        $this->assertSame([], $this->messageIds('/messages'));
        $this->assertSame([], $this->messageIds('/messages/archive?category=info'));

        $token = $this->detailToken($id);
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
        $this->assertDatabaseMissing('MessageViews', ['MessageID' => $id, 'UserID' => $first]);

        $this->actingAs(User::findOrFail($sender))->post("/messages/{$id}/comment", [
            'Comment' => 'تغییر پس از دریافت جزئیات',
        ])->assertSessionHasNoErrors();
        $this->assertSame([$id], $this->messageIds('/messages/sent?category=info'));
        $sent = $this->get('/messages/sent?category=info')->assertOk()->viewData('page')['props']['messages'][0];
        $this->assertCount(2, $sent['Recipients']);
        $this->assertSame([], $this->messageIds('/messages/sent?category=task'));

        $this->actingAs(User::findOrFail($outsider))->postJson("/messages/{$id}/seen", ['token' => $token])->assertForbidden();
        $this->get("/messages/{$id}")->assertForbidden();
        $this->get("/messages/{$id}/attachments/1")->assertForbidden();
        $this->assertSame([], $this->messageIds('/messages?category=info'));

        $this->actingAs(User::findOrFail($first));
        $this->postJson("/messages/{$id}/seen", ['token' => $token])->assertNoContent();
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));

        $newToken = $this->detailToken($id);
        $this->postJson("/messages/{$id}/seen", ['token' => $newToken])->assertNoContent();
        $this->postJson("/messages/{$id}/seen", ['token' => $token])->assertNoContent();
        $this->assertSame([], $this->messageIds('/messages?category=info'));
        $this->assertSame([$id], $this->messageIds('/messages/archive?category=info'));
        $sent = $this->actingAs(User::findOrFail($sender))->get('/messages/sent?category=info')
            ->assertOk()->viewData('page')['props']['messages'][0];
        $this->assertCount(1, array_filter($sent['Recipients'], fn ($recipient) => isset($recipient['SeenAt'])));

        $this->actingAs(User::findOrFail($second));
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
        $this->assertDatabaseMissing('MessageViews', ['MessageID' => $id, 'UserID' => $second]);
    }

    public function test_attachment_changes_reopen_the_message_even_without_a_new_notification(): void
    {
        $sender = $this->createUserWithoutRoles();
        $recipient = $this->createUserWithoutRoles();
        $subject = 'CARTABLE_ATTACHMENT_' . bin2hex(random_bytes(6));
        $this->actingAs(User::findOrFail($sender))->post('/messages', [
            'MessageTypeID' => DB::table('MessageTypes')->where('MessageTypeCode', 101)->value('MessageTypeID'),
            'msgPriorityID' => DB::table('msgPriorities')->where('IsActive', 1)->min('msgPriorityID'),
            'Subject' => $subject,
            'RecipientType' => 1,
            'RecipientUserIDs' => [$recipient],
        ])->assertSessionHasNoErrors();
        $id = (int) DB::table('Messages')->where('Subject', $subject)->soleValue('MessageID');
        $this->actingAs(User::findOrFail($recipient));

        $markSeen = function () use ($id): void {
            $token = $this->detailToken($id);
            $this->postJson("/messages/{$id}/seen", ['token' => $token])->assertNoContent();
            $this->assertSame([], $this->messageIds('/messages?category=info'));
        };
        $markSeen();
        $result = DB::selectOne('EXEC dbo.sp_InsertMessageAttachment @MessageID=?, @FileName=?, @FileExtension=?, @FileSize=?, @FilePath=?, @CreateUser=?',
            [$id, 'first.txt', 'txt', 10, 'cartable-test/' . $subject, $sender]);
        $this->assertTrue((bool) $result->Success);
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
        $markSeen();

        $attachment = DB::table('MessageAttachments')->where('MessageID', $id);
        $this->assertSame(1, $attachment->update(['FileName' => 'replacement.txt']));
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
        $markSeen();

        $this->assertSame(1, $attachment->delete());
        $this->assertSame([$id], $this->messageIds('/messages?category=info'));
    }

    public function test_sent_paginates_filtered_rows_and_keeps_recipients_as_arrays(): void
    {
        $sender = $this->createUserWithoutRoles();
        $recipient = $this->createUserWithoutRoles();
        $subject = 'CARTABLE_SENT_' . bin2hex(random_bytes(6));
        $messageType = DB::table('MessageTypes')->where('MessageTypeCode', 101)->value('MessageTypeID');
        $priority = DB::table('msgPriorities')->where('IsActive', 1)->min('msgPriorityID');
        $this->actingAs(User::findOrFail($sender));
        foreach (range(1, 11) as $number) {
            $this->post('/messages', [
                'MessageTypeID' => $messageType,
                'msgPriorityID' => $priority,
                'Subject' => $subject . ' ' . $number,
                'RecipientType' => 1,
                'RecipientUserIDs' => [$recipient],
            ])->assertSessionHasNoErrors();
        }

        $url = '/messages/sent?category=info&size=10&priorities[]=' . $priority . '&search=' . $subject;
        $first = $this->get($url)->assertOk()->viewData('page')['props'];
        $second = $this->get($url . '&page=2')->assertOk()->viewData('page')['props'];
        $this->assertSame(11, $second['total']);
        $this->assertCount(10, $first['messages']);
        $this->assertCount(1, $second['messages']);
        $this->assertCount(1, $second['messages'][0]['Recipients']);
        $this->assertNotContains($second['messages'][0]['MessageID'], array_column($first['messages'], 'MessageID'));
        $this->assertSame([], $this->messageIds($url . '-missing'));
        $this->actingAs(User::findOrFail($recipient));
        $this->assertSame([], $this->messageIds($url));
    }

    private function detailToken(int $id): string
    {
        return $this->get("/messages/{$id}")->assertOk()->viewData('page')['props']['cartableSeenToken'];
    }

    private function messageIds(string $path): array
    {
        $messages = $this->get($path)->assertOk()->viewData('page')['props']['messages'];

        return array_map('intval', array_column($messages, 'MessageID'));
    }
}
