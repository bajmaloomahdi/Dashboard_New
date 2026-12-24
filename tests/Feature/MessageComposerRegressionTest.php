<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesWorkflowLetterStaff;
use Tests\TestCase;

/**
 * Phase 3 — Phase C: بازتستِ رگرسیونیِ مسیرِ متنِ آزادِ MessageController::store().
 *
 * هدف: قفل‌کردنِ رفتارِ MessageController بعد از استخراجِ MessageComposer —
 * هیچ تغییری در sp_InsertMessage یا پارامترهایِ آن رخ نداده؛ این تست همان
 * مسیرِ قدیمی (POST /messages، بدونِ Template) را از سرِ نو تأیید می‌کند.
 */
class MessageComposerRegressionTest extends TestCase
{
    use CreatesWorkflowLetterStaff, DatabaseTransactions;

    private const USER_SENDER = 2;
    private const USER_RECIPIENT = 3;

    private function as(int $userId): self
    {
        $this->actingAs(User::find($userId));

        return $this;
    }

    public function test_free_text_message_is_created_and_redirects_with_success_flash(): void
    {
        $subject = 'موضوعِ تستِ رگرسیون ' . bin2hex(random_bytes(4));

        $response = $this->as(self::USER_SENDER)->post('/messages', [
            'MessageTypeID' => 1,
            'msgPriorityID' => 1,
            'Subject' => $subject,
            'MessageText' => 'متنِ آزادِ تستِ رگرسیون',
            'RecipientType' => 1,
            'RecipientUserIDs' => [self::USER_RECIPIENT],
        ]);

        $response->assertRedirect(route('messages.index'));
        $response->assertSessionHas('success');

        $row = DB::selectOne('SELECT TOP 1 MessageID, Subject, MessageText FROM dbo.Messages WHERE Subject = ? ORDER BY MessageID DESC', [$subject]);
        $this->assertNotNull($row);
        $this->assertSame($subject, $row->Subject);
        $this->assertSame('متنِ آزادِ تستِ رگرسیون', $row->MessageText);
    }

    public function test_free_text_message_failure_returns_back_with_error_and_creates_no_message(): void
    {
        $subject = 'موضوعِ تستِ خطایِ رگرسیون ' . bin2hex(random_bytes(4));

        $countBefore = DB::selectOne('SELECT COUNT(*) AS C FROM dbo.Messages')->C;

        $response = $this->as(self::USER_SENDER)->post('/messages', [
            'MessageTypeID' => 999999, // نوعِ پیامِ نامعتبر → Successِ SP = 0
            'msgPriorityID' => 1,
            'Subject' => $subject,
            'RecipientType' => 1,
            'RecipientUserIDs' => [self::USER_RECIPIENT],
        ]);

        $response->assertSessionHasErrors('Subject');

        $countAfter = DB::selectOne('SELECT COUNT(*) AS C FROM dbo.Messages')->C;
        $this->assertSame($countBefore, $countAfter);
    }

    public function test_store_requires_authentication(): void
    {
        $this->post('/messages', [
            'MessageTypeID' => 1,
            'msgPriorityID' => 1,
            'Subject' => 'x',
            'RecipientType' => 1,
        ])->assertRedirect('/login');
    }

    public function test_retry_with_attachments_creates_one_message_and_a_new_request_preserves_different_bytes(): void
    {
        $this->createWorkflowLetterStaff();
        $disk = Storage::fake('public');
        $subject = 'Retry test ' . Str::uuid();
        $payload = [
            'MessageTypeID' => 1,
            'msgPriorityID' => 1,
            'Subject' => $subject,
            'MessageText' => 'Same message text',
            'RecipientType' => 1,
            'RecipientUserIDs' => [$this->otherId],
        ];
        $requestId = (string) Str::uuid();
        $send = fn (string $id, string $bytes) => $this->as($this->starterId)->post('/messages', $payload + [
            'RequestID' => $id,
            'attachments' => [UploadedFile::fake()->createWithContent('same.txt', $bytes)],
        ]);

        $send($requestId, 'first bytes')->assertRedirect(route('messages.index'))->assertSessionHasNoErrors();
        $send($requestId, 'first bytes')->assertRedirect(route('messages.index'))->assertSessionHasNoErrors();
        $ids = DB::table('Messages')->where('Subject', $subject)->pluck('MessageID');
        $this->assertCount(1, $ids);
        $this->assertSame(1, DB::table('MessageAttachments')->whereIn('MessageID', $ids)->count());
        $this->assertCount(1, $disk->files('messages/uploads'));

        $send((string) Str::uuid(), 'different bytes')->assertRedirect(route('messages.index'))->assertSessionHasNoErrors();
        $ids = DB::table('Messages')->where('Subject', $subject)->orderBy('MessageID')->pluck('MessageID');
        $this->assertCount(2, $ids);
        $attachments = DB::table('MessageAttachments')->whereIn('MessageID', $ids)->orderBy('MessageID')->get();
        $this->assertSame(['same.txt', 'same.txt'], $attachments->pluck('FileName')->all());
        $this->assertSame(['first bytes', 'different bytes'], $attachments->map(fn ($file) => $disk->get($file->FilePath))->all());
    }

    public function test_attachment_descriptions_stay_with_each_file_and_can_only_be_edited_by_its_uploader(): void
    {
        $this->createWorkflowLetterStaff();
        $disk = Storage::fake('public');
        $subject = 'Attachment description test ' . Str::uuid();
        $payload = [
            'MessageTypeID' => 1,
            'msgPriorityID' => 1,
            'Subject' => $subject,
            'RecipientType' => 1,
            'RecipientUserIDs' => [$this->otherId],
            'attachments' => [
                UploadedFile::fake()->createWithContent('first.txt', 'first bytes'),
                UploadedFile::fake()->createWithContent('second.txt', 'second bytes'),
                UploadedFile::fake()->createWithContent('without-note.txt', 'third bytes'),
            ],
            'attachment_descriptions' => ['توضیح اول', 'توضیح دوم'],
        ];
        $this->as($this->starterId)->post('/messages', $payload)
            ->assertRedirect(route('messages.index'))->assertSessionHasNoErrors();
        $messageId = DB::table('Messages')->where('Subject', $subject)->value('MessageID');
        $attachments = collect(DB::select('EXEC dbo.sp_GetMessageAttachmentsList ?', [$messageId]))->keyBy('FileName');
        $this->assertCount(3, $attachments);
        $this->assertSame('توضیح دوم', $attachments['second.txt']->Description);
        $this->assertNull($attachments['without-note.txt']->Description);
        $first = $attachments['first.txt'];
        $url = "/messages/{$messageId}/attachments/{$first->MessageAttachmentID}/description";
        $edit = ['description' => 'اصلاح توضیح', 'expectedDescription' => 'توضیح اول'];
        $this->as($this->otherId)->putJson($url, $edit)->assertForbidden();
        $this->as($this->starterId)->putJson($url, $edit)->assertOk();
        $this->putJson($url, $edit)->assertConflict();
        $this->assertSame('first bytes', $disk->get($first->FilePath));

        $this->as($this->otherId)->post("/messages/{$messageId}/comment", [
            'Comment' => 'نظر همراه پیوست',
            'comment_attachments' => [UploadedFile::fake()->createWithContent('comment.txt', 'comment bytes')],
            'comment_attachment_descriptions' => ['توضیح نظر'],
        ])->assertRedirect(route('messages.show', $messageId))->assertSessionHasNoErrors();
        $comment = DB::selectOne('EXEC dbo.sp_GetMessageComments ?', [$messageId]);
        $commentId = $comment->MessageCommentID;
        $file = DB::selectOne('EXEC dbo.sp_GetMessageCommentAttachments ?', [$commentId]);
        $this->assertSame('توضیح نظر', $file->Description);
        $fileUrl = "/messages/{$messageId}/comments/{$commentId}/attachments/{$file->MessageCommentAttachmentID}";
        $this->get($fileUrl)->assertOk();
        $this->putJson($fileUrl . '/description', ['description' => null, 'expectedDescription' => 'توضیح نظر'])->assertOk();
        $this->assertNull(DB::selectOne('EXEC dbo.sp_GetMessageCommentAttachments ?', [$commentId])->Description);
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_UpdateMessageCommentAttachmentDescription ?, ?, ?, ?, ?, ?',
            [$messageId, 0, $file->MessageCommentAttachmentID, $this->otherId, 'wrong parent', null])->Updated);
    }

    public function test_forward_retry_succeeds_after_the_task_has_moved_to_its_new_recipient(): void
    {
        $this->createWorkflowLetterStaff();
        $subject = 'Forward retry ' . Str::uuid();
        $type = DB::table('MessageTypes')->where('MessageTypeName', 'وظیفه')->value('MessageTypeID');
        $this->assertNotNull($type);
        $this->as($this->starterId)->post('/messages', [
            'MessageTypeID' => $type,
            'msgPriorityID' => 1,
            'Subject' => $subject,
            'RecipientType' => 1,
            'RecipientUserIDs' => [$this->managerId],
            'RequestID' => (string) Str::uuid(),
        ])->assertRedirect(route('messages.index'))->assertSessionHasNoErrors();

        $id = DB::table('Messages')->where('Subject', $subject)->value('MessageID');
        $this->assertNotNull($id);
        $payload = ['ToUserID' => $this->starterId, 'Description' => 'Forward test', 'RequestID' => (string) Str::uuid()];
        $this->as($this->managerId)->post("/messages/{$id}/forward", $payload)
            ->assertRedirect(route('messages.show', $id))->assertSessionHasNoErrors();
        $notificationCount = DB::table('UserNotifications')->where('MessageID', $id)->count();

        $this->as($this->managerId)->postJson("/messages/{$id}/forward", $payload)
            ->assertOk()->assertJson(['success' => true]);
        $this->assertSame($notificationCount, DB::table('UserNotifications')->where('MessageID', $id)->count());

        $details = DB::table('MessageDetails')->where('MessageID', $id)->where('RequestID', $payload['RequestID'])->get();
        $this->assertCount(1, $details);
        $this->assertSame($this->starterId, (int) $details[0]->ToUserID);

        // The rejection rolls back the surrounding SQL Server test transaction.
        $this->as($this->managerId)->postJson("/messages/{$id}/forward",
            array_replace($payload, ['RequestID' => (string) Str::uuid()]))
            ->assertUnprocessable()->assertJson(['success' => false, 'retryable' => false]);
    }
}
