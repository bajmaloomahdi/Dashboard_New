<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\Calendar\CalendarAttachmentFiles;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

/**
 * ضمیمهٔ فایل برایِ رویداد (پچِ ۱۱۷): افزودن هنگامِ ثبت و ویرایش (فقط سازنده/مالک)، نمایش در جزئیات و دانلود فقط با دسترسیِ
 * جزئیاتِ همان رویداد (خصوصی فقط شرکت‌کنندگان، FREEBUSY نه). فایل‌ها رویِ دیسکِ ساختگی؛ ردیف‌ها با DatabaseTransactions برمی‌گردند.
 */
class CalendarEventAttachmentTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    private const CAL = ['CALENDAR_VIEW', 'CALENDAR_CREATE', 'CALENDAR_EDIT', 'CALENDAR_DELETE', 'CALENDAR_CREATE_FOR_OTHERS', 'COMMERCE_PRODUCT_FILE_DELETE'];

    protected function setUp(): void
    {
        parent::setUp();
        Storage::fake('local');
    }

    private function user(array $perms = self::CAL): int
    {
        $id = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($id, $perms);

        return $id;
    }

    private function event(int $as, array $extra = []): int
    {
        return (int) $this->actingAs(User::find($as))->postJson('/calendar/events', $extra + [
            'Title' => 'جلسه با ضمیمه', 'StartDateTime' => '2099-09-01 10:00:00', 'EndDateTime' => '2099-09-01 10:30:00', 'RecurrenceType' => 'NONE',
        ])->assertOk()->json('eventId');
    }

    private function upload(int $as, int $eventId, array $files)
    {
        return $this->actingAs(User::find($as))->post("/calendar/events/{$eventId}/attachments", ['files' => $files], ['Accept' => 'application/json']);
    }

    public function test_owner_attaches_files_on_create_and_edit_and_participants_download(): void
    {
        $owner = $this->user();
        $guest = $this->user(['CALENDAR_VIEW']);
        $eventId = $this->event($owner, ['AttendeeUserIDs' => [$guest]]);

        $this->upload($owner, $eventId, [UploadedFile::fake()->create('دستور جلسه.pdf', 120, 'application/pdf')])
            ->assertOk()->assertJson(['success' => true]);
        // ویرایشِ تاریخ/ساعت و بعد افزودنِ فایلِ دیگر
        $this->actingAs(User::find($owner))->putJson("/calendar/events/{$eventId}", ['StartDateTime' => '2099-09-02 10:00:00', 'EndDateTime' => '2099-09-02 10:30:00'])->assertOk();
        $this->upload($owner, $eventId, [UploadedFile::fake()->create('گزارش.xlsx', 40), UploadedFile::fake()->image('عکس.png')])->assertOk();

        $items = $this->actingAs(User::find($guest))->getJson("/calendar/events/{$eventId}")->assertOk()->json('attachments');
        $this->assertSame(['دستور جلسه.pdf', 'گزارش.xlsx', 'عکس.png'], array_column($items, 'FileName'));
        $this->assertArrayNotHasKey('FilePath', $items[0], 'مسیرِ فیزیکی به مرورگر نمی‌رود');

        $res = $this->actingAs(User::find($guest))->get($items[0]['DownloadUrl'])->assertOk();
        $this->assertStringContainsString('attachment', (string) $res->headers->get('content-disposition'));
        $path = DB::table('CalendarEventAttachments')->where('CalendarEventAttachmentID', $items[0]['CalendarEventAttachmentID'])->value('FilePath');
        Storage::disk('local')->assertExists($path);
        $this->assertStringStartsWith('calendar/event-attachments/' . $eventId . '/', $path);
    }

    public function test_only_creator_or_owner_can_attach(): void
    {
        $owner = $this->user();
        $guest = $this->user(['CALENDAR_VIEW', 'CALENDAR_EDIT']);
        $eventId = $this->event($owner, ['AttendeeUserIDs' => [$guest]]);

        $this->upload($guest, $eventId, [UploadedFile::fake()->create('x.pdf', 10)])->assertStatus(403);
        $this->upload($this->user(['CALENDAR_VIEW']), $eventId, [UploadedFile::fake()->create('x.pdf', 10)])->assertStatus(403);
        $this->assertSame(0, DB::table('CalendarEventAttachments')->where('EventID', $eventId)->count());
    }

    public function test_adding_a_file_during_edit_is_atomic_and_requires_event_edit_access(): void
    {
        $owner = $this->user();
        $editorWithoutAccess = $this->user(['CALENDAR_VIEW', 'CALENDAR_EDIT']);
        $eventId = $this->event($owner, ['AttendeeUserIDs' => [$editorWithoutAccess]]);
        $this->upload($owner, $eventId, [UploadedFile::fake()->create('قبلی.pdf', 10)])->assertOk();
        $save = function (int $user, array $event, string $file) use ($eventId) {
            return $this->actingAs(User::find($user))->post("/calendar/events/save-with-attachments/{$eventId}", [
                'event' => json_encode($event, JSON_THROW_ON_ERROR),
                'files' => [UploadedFile::fake()->create($file, 10)],
            ], ['Accept' => 'application/json']);
        };
        $edit = ['StartDateTime' => '2099-09-02 10:00:00', 'EndDateTime' => '2099-09-02 10:30:00'];

        $save($editorWithoutAccess, $edit, 'unauthorized.pdf')->assertForbidden();
        $save($owner, array_replace($edit, ['EndDateTime' => '2099-09-02 09:00:00']), 'failed.pdf')->assertUnprocessable();
        $data = $this->getJson("/calendar/events/{$eventId}")->assertOk()->json();
        $this->assertStringStartsWith('2099-09-01', $data['event']['StartDateTime']);
        $this->assertSame(['قبلی.pdf'], array_column($data['attachments'], 'FileName'));
        $this->assertCount(1, Storage::disk('local')->allFiles());

        $save($owner, $edit, 'تازه.pdf')->assertOk()->assertJson(['success' => true]);
        $data = $this->getJson("/calendar/events/{$eventId}")->assertOk()->json();
        $this->assertStringStartsWith('2099-09-02', $data['event']['StartDateTime']);
        $this->assertSame(['قبلی.pdf', 'تازه.pdf'], array_column($data['attachments'], 'FileName'));
        $this->get($data['attachments'][0]['DownloadUrl'])->assertOk();
    }

    public function test_create_only_user_can_attach_on_creation_but_cannot_add_to_existing_event(): void
    {
        $creator = $this->user(['CALENDAR_VIEW', 'CALENDAR_CREATE']);
        $eventId = (int) $this->actingAs(User::find($creator))->post('/calendar/events/save-with-attachments', [
            'event' => json_encode(['Title' => 'رویداد جدید', 'StartDateTime' => '2099-09-01 10:00:00', 'EndDateTime' => '2099-09-01 10:30:00']),
            'files' => [UploadedFile::fake()->create('new.pdf', 10)],
        ], ['Accept' => 'application/json'])->assertOk()->json('eventId');

        $this->getJson("/calendar/events/{$eventId}")->assertOk()->assertJsonPath('attachments.0.FileName', 'new.pdf');
        $this->upload($creator, $eventId, [UploadedFile::fake()->create('later.pdf', 10)])->assertForbidden();
        $this->post("/calendar/events/save-with-attachments/{$eventId}", [], ['Accept' => 'application/json'])->assertForbidden();
    }

    public function test_replacing_and_removing_attachments_keeps_original_files_and_preserves_the_replacement_note(): void
    {
        $owner = $this->user();
        $eventId = $this->event($owner);
        $this->post("/calendar/events/{$eventId}/attachments", [
            'files' => [UploadedFile::fake()->create('قبلی.pdf', 10), UploadedFile::fake()->create('حذف.pdf', 10)],
            'Description' => 'صورت جلسه',
        ], ['Accept' => 'application/json'])->assertOk();
        [$replaced, $removed] = $this->getJson("/calendar/events/{$eventId}")->json('attachments');
        $replacementId = $replaced['CalendarEventAttachmentID'];
        $removedId = $removed['CalendarEventAttachmentID'];
        $originalPaths = Storage::disk('local')->allFiles();
        $event = ['StartDateTime' => '2099-09-02 10:00:00', 'EndDateTime' => '2099-09-02 10:30:00'];

        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode(array_replace($event, ['EndDateTime' => '2099-09-02 09:00:00'])),
            'removedAttachmentIds' => [$removedId],
            'replacementFiles' => [$replacementId => UploadedFile::fake()->create('failed.pdf', 10)],
        ], ['Accept' => 'application/json'])->assertUnprocessable();
        $this->assertSame($originalPaths, Storage::disk('local')->allFiles());
        $this->get($replaced['DownloadUrl'])->assertOk();
        $this->get($removed['DownloadUrl'])->assertOk();

        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode($event),
            'removedAttachmentIds' => [$removedId],
            'replacementFiles' => [$replacementId => UploadedFile::fake()->create('جایگزین.pdf', 10)],
        ], ['Accept' => 'application/json'])->assertOk();
        $items = $this->getJson("/calendar/events/{$eventId}")->assertOk()->json('attachments');
        $this->assertSame(['جایگزین.pdf'], array_column($items, 'FileName'));
        $this->assertSame('صورت جلسه', $items[0]['Description']);
        $this->get($replaced['DownloadUrl'])->assertNotFound();
        $this->get($removed['DownloadUrl'])->assertNotFound();
        $this->get($items[0]['DownloadUrl'])->assertOk();
        Storage::disk('local')->assertExists($originalPaths);

        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode(array_replace($event, ['StartDateTime' => '2099-09-02 10:10:00'])),
            'removedAttachmentIds' => [$removedId, $items[0]['CalendarEventAttachmentID']],
        ], ['Accept' => 'application/json'])->assertUnprocessable();
        $this->getJson("/calendar/events/{$eventId}")->assertOk()
            ->assertJsonPath('event.StartDateTime', $event['StartDateTime'])
            ->assertJsonCount(1, 'attachments');
    }

    public function test_removal_rejects_foreign_ids_and_unauthorized_users_in_http_and_sql(): void
    {
        $owner = $this->user();
        $outsider = $this->user(['CALENDAR_VIEW', 'CALENDAR_EDIT']);
        $creator = $this->user(['CALENDAR_VIEW', 'CALENDAR_CREATE']);
        $eventId = $this->event($owner);
        $otherId = $this->event($owner);
        foreach ([$eventId, $otherId] as $id) {
            $this->upload($owner, $id, [UploadedFile::fake()->create('existing.pdf', 10)])->assertOk();
        }
        $ownAttachment = $this->getJson("/calendar/events/{$eventId}")->json('attachments.0.CalendarEventAttachmentID');
        $foreignAttachment = $this->getJson("/calendar/events/{$otherId}")->json('attachments.0.CalendarEventAttachmentID');
        $request = [
            'event' => json_encode(['StartDateTime' => '2099-09-02 10:00:00', 'EndDateTime' => '2099-09-02 10:30:00']),
            'removedAttachmentIds' => [$ownAttachment, $foreignAttachment],
        ];
        $this->post("/calendar/events/save-with-attachments/{$eventId}", $request, ['Accept' => 'application/json'])->assertUnprocessable();
        $this->actingAs(User::find($outsider))->post("/calendar/events/save-with-attachments/{$eventId}", $request, ['Accept' => 'application/json'])->assertForbidden();

        $deactivate = fn ($user, $ids) => DB::selectOne(
            'EXEC dbo.sp_Calendar_DeactivateEventAttachments @EventID=?, @UserID=?, @AttachmentIDs=?',
            [$eventId, $user, json_encode($ids, JSON_THROW_ON_ERROR)]
        );
        $this->assertSame(0, (int) $deactivate($owner, [$ownAttachment, $foreignAttachment])->Success);
        $this->assertSame(0, (int) $deactivate($outsider, [$ownAttachment])->Success);
        $this->assertSame(0, (int) $deactivate($creator, [$ownAttachment])->Success);
        foreach ([$eventId, $otherId] as $id) {
            $this->actingAs(User::find($owner))->getJson("/calendar/events/{$id}")->assertOk()->assertJsonCount(1, 'attachments');
        }
    }

    public function test_details_deletion_uses_attachment_scope_and_does_not_save_the_event(): void
    {
        $owner = $this->user();
        $eventId = $this->event($owner, ['RecurrenceType' => 'DAILY', 'RecurrenceEndDate' => '2099-09-10']);
        $secondStart = '2099-09-02 10:00:00';
        $thirdStart = '2099-09-03 10:00:00';
        $series = DB::table('CalendarEventAttachments')->insertGetId([
            'EventID' => $eventId, 'FileName' => 'series.txt', 'FileSize' => 6,
            'FilePath' => 'archive/series.txt', 'UserID_InsertFirst' => $owner,
        ], 'CalendarEventAttachmentID');
        Storage::disk('local')->put('archive/series.txt', 'series');
        foreach ([$secondStart => 'second.txt', $thirdStart => 'third.txt'] as $scope => $filename) {
            $this->post('/calendar/events/'.$eventId.'/attachments?occurrence='.rawurlencode($scope), [
                'files' => [UploadedFile::fake()->createWithContent($filename, $filename)],
            ], ['Accept' => 'application/json'])->assertOk();
        }
        $detail = "/calendar/events/{$eventId}";
        $secondQuery = '?occurrence='.rawurlencode($secondStart);
        $thirdQuery = '?occurrence='.rawurlencode($thirdStart);
        $attachments = $this->getJson($detail.$secondQuery)->assertOk()
            ->assertJsonPath('canDeleteEventAttachments', true)->json('attachments');
        $second = collect($attachments)->firstWhere('FileName', 'second.txt')['CalendarEventAttachmentID'];
        $eventBefore = DB::table('CalendarEvents')->where('EventID', $eventId)->first();
        $physicalPaths = Storage::disk('local')->allFiles();

        $this->deleteJson("{$detail}/attachments/{$second}".$thirdQuery)->assertNotFound();
        $this->deleteJson("{$detail}/attachments/{$second}".$secondQuery)->assertOk()
            ->assertJsonCount(0, 'attachments');
        $this->assertDatabaseHas('CalendarEventAttachments', ['CalendarEventAttachmentID' => $second, 'IsActive' => 0]);
        $thirdDetail = $this->getJson($detail.$thirdQuery)->assertOk()
            ->assertJsonCount(1, 'attachments')
            ->assertJsonPath('sharedSeriesActivity.attachments.0.CalendarEventAttachmentID', (string) $series);

        $this->get($thirdDetail->json('sharedSeriesActivity.attachments.0.DownloadUrl'))->assertOk();
        $this->deleteJson("{$detail}/attachments/{$series}".$thirdQuery)->assertNotFound();
        $this->assertDatabaseHas('CalendarEventAttachments', ['CalendarEventAttachmentID' => $series, 'IsActive' => 1]);
        $this->assertEquals($eventBefore, DB::table('CalendarEvents')->where('EventID', $eventId)->first());
        Storage::disk('local')->assertExists($physicalPaths);
    }

    public function test_event_editor_without_general_delete_grant_cannot_remove_a_saved_file(): void
    {
        $owner = $this->user(['CALENDAR_VIEW', 'CALENDAR_CREATE', 'CALENDAR_EDIT']);
        $event = $this->event($owner);
        $this->upload($owner, $event, [UploadedFile::fake()->create('keep.pdf', 5)])->assertOk();
        $file = $this->getJson("/calendar/events/{$event}")->assertOk()
            ->assertJsonPath('canDeleteEventAttachments', false)->json('attachments.0');
        $id = (int) $file['CalendarEventAttachmentID'];
        $this->deleteJson("/calendar/events/{$event}/attachments/{$id}")->assertForbidden();
        $this->post("/calendar/events/save-with-attachments/{$event}", [
            'event' => json_encode(['StartDateTime' => '2099-09-01 10:00:00', 'EndDateTime' => '2099-09-01 10:30:00']),
            'removedAttachmentIds' => [$id],
        ], ['Accept' => 'application/json'])->assertForbidden();
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Calendar_DeactivateEventAttachments ?, ?, ?', [$event, $owner, "[{$id}]"])->Success);
        $this->get($file['DownloadUrl'])->assertOk();
    }

    public function test_failure_to_insert_replacement_rolls_back_deactivation_and_event_edit(): void
    {
        $owner = $this->user();
        $eventId = $this->event($owner);
        $this->upload($owner, $eventId, [UploadedFile::fake()->create('original.pdf', 10)])->assertOk();
        $original = $this->getJson("/calendar/events/{$eventId}")->json('attachments.0');
        $originalPaths = Storage::disk('local')->allFiles();

        $storage = app(CalendarAttachmentFiles::class);
        $mock = \Mockery::mock($storage);
        $mock->shouldReceive('store')->once()->andReturnUsing(
            fn ($file, $id) => array_replace($storage->store($file, $id), ['size' => -1])
        );
        $this->app->instance(CalendarAttachmentFiles::class, $mock);

        $this->withoutExceptionHandling();
        try {
            $this->post("/calendar/events/save-with-attachments/{$eventId}", [
                'event' => json_encode(['StartDateTime' => '2099-09-02 10:00:00', 'EndDateTime' => '2099-09-02 10:30:00']),
                'replacementFiles' => [$original['CalendarEventAttachmentID'] => UploadedFile::fake()->create('replacement.pdf', 10)],
            ], ['Accept' => 'application/json']);
            $this->fail('The SQL Server file-size constraint should reject the replacement.');
        } catch (QueryException $error) {
            $this->assertStringContainsString('CK_CalendarEventAttachments_FileSize', $error->getMessage());
        } finally {
            $this->withExceptionHandling();
        }

        $this->getJson("/calendar/events/{$eventId}")->assertOk()
            ->assertJsonPath('event.StartDateTime', '2099-09-01 10:00:00')
            ->assertJsonPath('attachments.0.CalendarEventAttachmentID', $original['CalendarEventAttachmentID'])
            ->assertJsonCount(1, 'attachments');
        $this->get($original['DownloadUrl'])->assertOk();
        $this->assertSame($originalPaths, Storage::disk('local')->allFiles());
    }

    public function test_editing_one_occurrence_does_not_attach_the_file_to_the_series(): void
    {
        $owner = $this->user();
        $eventId = $this->event($owner, ['RecurrenceType' => 'DAILY', 'RecurrenceEndDate' => '2099-09-10']);
        $this->post("/calendar/events/{$eventId}/attachments?occurrence=2099-09-01T10:00:00", [
            'files' => [UploadedFile::fake()->create('first-day.pdf', 10)],
        ], ['Accept' => 'application/json'])->assertOk();
        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode([
                'StartDateTime' => '2099-09-02 11:00:00',
                'EndDateTime' => '2099-09-02 11:30:00',
                'OriginalStart' => '2099-09-02 10:00:00',
            ]),
            'attachmentOccurrence' => '2099-09-02 10:00:00',
            'files' => [UploadedFile::fake()->create('agenda.pdf', 10)],
        ], ['Accept' => 'application/json'])->assertOk();

        $occurrenceAttachment = $this->getJson("/calendar/events/{$eventId}?occurrence=2099-09-02T10:00:00")
            ->assertOk()->assertJsonPath('attachments.0.FileName', 'agenda.pdf')
            ->assertJsonPath('attachments.0.OriginalStart', '2099-09-02 10:00:00')->json('attachments.0.CalendarEventAttachmentID');
        $this->getJson("/calendar/events/{$eventId}?occurrence=2099-09-03T10:00:00")
            ->assertOk()->assertJsonCount(0, 'attachments');
        $edit = ['StartDateTime' => '2099-09-03 11:00:00', 'EndDateTime' => '2099-09-03 11:30:00'];
        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode($edit + ['OriginalStart' => '2099-09-03 10:00:00']),
            'attachmentOccurrence' => '2099-09-03 10:00:00',
            'removedAttachmentIds' => [$occurrenceAttachment],
        ], ['Accept' => 'application/json'])->assertUnprocessable();
        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode($edit),
            'removedAttachmentIds' => [$occurrenceAttachment],
        ], ['Accept' => 'application/json'])->assertUnprocessable();
        $this->post("/calendar/events/save-with-attachments/{$eventId}", [
            'event' => json_encode(['StartDateTime' => '2099-09-02 11:00:00', 'EndDateTime' => '2099-09-02 11:30:00', 'OriginalStart' => '2099-09-02 10:00:00']),
            'attachmentOccurrence' => '2099-09-02 10:00:00',
            'removedAttachmentIds' => [$occurrenceAttachment],
        ], ['Accept' => 'application/json'])->assertOk();
        $this->getJson("/calendar/events/{$eventId}?occurrence=2099-09-02T10:00:00")->assertOk()->assertJsonCount(0, 'attachments');
        $this->getJson("/calendar/events/{$eventId}?occurrence=2099-09-01T10:00:00")->assertOk()
            ->assertJsonPath('attachments.0.FileName', 'first-day.pdf');
    }

    public function test_comments_search_and_mutations_are_isolated_by_original_start(): void
    {
        $owner = $this->user([...self::CAL, 'CALENDAR_COMMENT_VIEW', 'CALENDAR_COMMENT_ADD', 'CALENDAR_COMMENT_EDIT']);
        $eventId = $this->event($owner, ['RecurrenceType' => 'DAILY', 'RecurrenceEndDate' => '2099-09-03']);
        $detail = "/calendar/events/{$eventId}";
        $query = fn ($day) => '?occurrence=2099-09-0'.$day.'T10:00:00';
        $legacy = DB::table('CalendarEventComments')->insertGetId([
            'EventID' => $eventId, 'CommentText' => 'legacyseriesonly', 'UserID_InsertFirst' => $owner,
        ], 'CommentID');

        $this->postJson($detail.'/comments', ['Text' => 'missing scope'])->assertUnprocessable();
        $this->postJson($detail.'/comments'.$query(4), ['Text' => 'invalid day'])->assertUnprocessable();
        $comments = [];
        foreach ([1, 2, 3] as $day) {
            $comments[$day] = $this->postJson($detail.'/comments'.$query($day), ['Text' => 'termday'.$day])
                ->assertOk()->assertJsonCount(1, 'comments')->json('comments.0.CommentID');
        }
        $this->getJson($detail.$query(2))->assertOk()->assertJsonPath('sharedSeriesActivity.comments.0.CommentID', (string) $legacy);
        $this->deleteJson($detail.'/comments/'.$legacy.$query(2))->assertUnprocessable();
        $this->putJson($detail.'/comments/'.$comments[1].$query(2), ['Text' => 'wrong occurrence'])->assertUnprocessable();
        $this->deleteJson($detail.'/comments/'.$comments[2].$query(1))->assertUnprocessable();
        $this->putJson($detail.'/comments/'.$comments[2].$query(2), ['Text' => 'editedterm'])
            ->assertOk()->assertJsonPath('comments.0.CommentText', 'editedterm');

        $occurrences = array_map(fn ($d) => ['EventID' => $eventId, 'OriginalStart' => "2099-09-0{$d} 10:00:00"], [1, 2, 3]);
        $this->postJson('/calendar/search-comments', ['q' => 'editedterm', 'occurrences' => $occurrences])
            ->assertOk()->assertJsonPath('matches', [$eventId.'|2099-09-02 10:00:00']);
        $this->postJson('/calendar/search-comments', ['q' => 'legacyseriesonly', 'occurrences' => $occurrences])
            ->assertOk()->assertJsonPath('matches', []);

        $viewer = $this->user(['CALENDAR_VIEW', 'CALENDAR_VIEW_OTHERS', 'CALENDAR_COMMENT_VIEW']);
        $this->actingAs(User::find($viewer))->deleteJson($detail.'/comments/'.$comments[2].$query(2))->assertForbidden();
        $this->actingAs(User::find($owner))->deleteJson($detail.'/comments/'.$comments[2].$query(2))
            ->assertOk()->assertJsonCount(0, 'comments');
        $this->getJson($detail.'/comments'.$query(1))->assertOk()->assertJsonPath('comments.0.CommentText', 'termday1');
        $this->getJson($detail.'/comments'.$query(3))->assertOk()->assertJsonPath('comments.0.CommentText', 'termday3');
        $this->assertDatabaseHas('CalendarEventComments', ['CommentID' => $comments[2], 'IsActive' => 0]);
        $this->assertDatabaseHas('CalendarEventComments', ['CommentID' => $legacy, 'IsActive' => 1, 'OriginalStart' => null]);
    }

    public function test_blocked_types_and_too_many_files_are_rejected_without_partial_saves(): void
    {
        $owner = $this->user();
        $eventId = $this->event($owner);

        $this->upload($owner, $eventId, [UploadedFile::fake()->create('ok.pdf', 10), UploadedFile::fake()->create('virus.exe', 10)])->assertStatus(422);
        $this->upload($owner, $eventId, array_map(fn ($i) => UploadedFile::fake()->create("f{$i}.pdf", 1), range(1, 11)))->assertStatus(422);
        $this->upload($owner, $eventId, [])->assertStatus(422);
        $this->assertSame(0, DB::table('CalendarEventAttachments')->where('EventID', $eventId)->count(), 'همه یا هیچ');
    }

    public function test_download_follows_event_detail_access(): void
    {
        $owner = $this->user([...self::CAL, 'CALENDAR_SHARE']);
        $reader = $this->user(['CALENDAR_VIEW']);
        $busy = $this->user(['CALENDAR_VIEW']);
        $stranger = $this->user(['CALENDAR_VIEW']);
        DB::insert("INSERT INTO dbo.CalendarShares (OwnerUserID, SharedWithUserID, AccessLevel) VALUES (?, ?, N'READ'), (?, ?, N'FREEBUSY')", [$owner, $reader, $owner, $busy]);
        $public = $this->event($owner);
        $private = $this->event($owner, ['IsPrivate' => true, 'StartDateTime' => '2099-09-03 10:00:00', 'EndDateTime' => '2099-09-03 10:30:00']);
        $this->upload($owner, $public, [UploadedFile::fake()->create('عمومی.pdf', 10)])->assertOk();
        $this->upload($owner, $private, [UploadedFile::fake()->create('محرمانه.pdf', 10)])->assertOk();
        $url = fn (int $eventId) => $this->actingAs(User::find($owner))->getJson("/calendar/events/{$eventId}")->json('attachments.0.DownloadUrl');
        [$publicUrl, $privateUrl] = [$url($public), $url($private)];

        $this->actingAs(User::find($reader))->get($publicUrl)->assertOk();     // اشتراکِ READ: رویدادِ عمومی
        $this->actingAs(User::find($reader))->get($privateUrl)->assertNotFound(); // خصوصی: نه
        $this->actingAs(User::find($busy))->get($publicUrl)->assertNotFound();    // FREEBUSY: نه
        $this->actingAs(User::find($stranger))->get($publicUrl)->assertNotFound();
    }
}
