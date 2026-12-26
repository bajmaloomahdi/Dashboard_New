<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\Storage;
use Tests\Concerns\CreatesCrmRelatedPerson;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

/**
 * پچِ ۱۳۸ — ارتباطِ رویداد با پروژه/طرف‌حساب/فردِ مرتبط، تبِ «رویدادها»ی پروژه و رویدادِ خودکارِ مهلتِ وظیفهٔ پروژه (ساعتِ ۱۳).
 * کاربران: 2 مسئولِ پروژهٔ تست (همهٔ مجوزها)، 3 عضوِ عادیِ پروژه. طرف‌حسابِ واقعیِ از‌پیش‌موجود: 766.
 */
class CalendarEventLinksTest extends TestCase
{
    use CreatesCrmRelatedPerson, CreatesPermissionlessUser, DatabaseTransactions;

    private const RESPONSIBLE = 2;
    private const MEMBER = 3;
    private const PARTY = 766;

    private function project(int $member = self::MEMBER): int
    {
        $title = 'پروژهٔ رویداد ' . strtoupper(bin2hex(random_bytes(4)));
        $this->actingAs(User::find(self::RESPONSIBLE))->post('/projects', ['ProjectTitle' => $title, 'ProjectStatusID' => 1, 'ResponsibleUserID' => self::RESPONSIBLE])->assertRedirect();
        $id = (int) DB::selectOne('SELECT TOP 1 ProjectID FROM dbo.Projects WHERE ProjectTitle = ? ORDER BY ProjectID DESC', [$title])->ProjectID;
        $this->actingAs(User::find(self::RESPONSIBLE))->postJson("/projects/{$id}/members", ['UserID' => $member, 'IsResponsible' => false])->assertOk();

        return $id;
    }

    private function links(int $userId, int $eventId): array
    {
        return collect($this->actingAs(User::find($userId))->getJson("/calendar/events/{$eventId}")->assertOk()->json('links'))
            ->map(fn ($l) => $l['LinkType'] . ':' . $l['EntityID'])->sort()->values()->all();
    }

    private function projectEventIds(int $userId, int $projectId)
    {
        return $this->actingAs(User::find($userId))->getJson("/projects/{$projectId}/events?from=2099-01-01&to=2099-12-31");
    }

    public function test_project_activity_orders_occurrences_and_hides_private_creation_and_override_content(): void
    {
        $viewer = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($viewer, ['CALENDAR_VIEW']);
        $project = $this->project($viewer);
        $start = '2099-05-01 10:00:00';
        $end = '2099-05-01 11:00:00';
        $this->actingAs(User::findOrFail(self::RESPONSIBLE));
        $make = fn ($title, $extra = []) => (int) $this->postJson('/calendar/events', [
            'Title' => $title, 'StartDateTime' => $start, 'EndDateTime' => $end, 'LinkedProjectIDs' => [$project],
        ] + $extra)->assertOk()->json('eventId');
        $recurrence = ['RecurrenceType' => 'DAILY', 'RecurrenceEndDate' => '2099-05-03'];
        $series = $make('Public series', $recurrence);
        $private = $make('Private original', $recurrence + ['IsPrivate' => true]);
        $tie = $make('Newer by creation time');
        DB::table('CalendarEvents')->where('EventID', $series)->update(['Date_InsertFirst' => '2099-01-02 12:34:56']);
        DB::table('CalendarEvents')->where('EventID', $tie)->update(['Date_InsertFirst' => '2099-01-03 14:15:16']);
        $this->putJson("/calendar/events/{$private}/occurrence", [
            'OriginalStart' => '2099-05-02 10:00:00', 'StartDateTime' => '2099-05-02 12:00:00',
            'EndDateTime' => '2099-05-02 13:00:00', 'Title' => 'Private override', 'Description' => 'Secret notes',
        ])->assertOk();
        $this->putJson("/calendar/events/{$tie}", [
            'StartDateTime' => $start, 'EndDateTime' => $end, 'IsAllDay' => false, 'Color' => '#1677ff',
        ])->assertOk();
        $url = "/projects/{$project}/events?from=2099-05-01&to=2099-05-03";
        $res = $this->actingAs(User::findOrFail($viewer))->getJson($url.'&includeInteractions=1')
            ->assertOk()->assertJsonPath('interactions', null)->assertJsonPath('eventCount', 7);
        $events = collect($res->json('events'));
        $this->assertSame(
            ['2099-05-03 10:00:00', '2099-05-03 10:00:00', '2099-05-02 12:00:00', '2099-05-02 10:00:00',
                '2099-05-01 10:00:00', '2099-05-01 10:00:00', '2099-05-01 10:00:00'],
            $events->pluck('StartDateTime')->all()
        );
        $this->assertSame([$tie, $series], $events->whereIn('EventID', [$series, $tie])
            ->where('StartDateTime', $start)->pluck('EventID')->map(fn ($id) => (int) $id)->values()->all());
        $row = $events->firstWhere('EventID', $tie);
        $this->assertStringStartsWith('2099-01-03 14:15:16', $row['Date_InsertFirst']);
        $creator = User::findOrFail(self::RESPONSIBLE);
        $this->assertSame(trim($creator->FirstName.' '.$creator->LastName), $row['CreatedByFullName']);
        foreach ($events->where('EventID', $private) as $busy) {
            $this->assertSame('مشغول', $busy['Title']);
            foreach (['Description', 'Date_InsertFirst', 'CreatedByFullName', 'CreatedByUserID', 'CreatorName', 'OwnerName'] as $field) {
                $this->assertNull($busy[$field]);
            }
        }
        $rows = DB::select('EXEC dbo.sp_Calendar_GetProjectEvents ?,?,?,?', [$project, '2099-05-01', '2099-05-04', $viewer]);
        $masked = collect($rows)->firstWhere('EventID', $private);
        $this->assertNull($masked->Date_InsertFirst);
        $this->assertNull($masked->CreatedByFullName);
        $this->assertStringNotContainsString('Private override', $this->getJson($url)->assertOk()->getContent());
        $this->get("/calendar?newEventProject={$project}")->assertOk()
            ->assertInertia(fn ($page) => $page->where('newEventProject', null));
        $this->actingAs(User::findOrFail(self::RESPONSIBLE))->get("/calendar?newEventProject={$project}")->assertOk()
            ->assertInertia(fn ($page) => $page->where('newEventProject', $project));
    }

    public function test_project_activity_scopes_interactions_and_their_attachments_to_authorized_project_members(): void
    {
        $viewer = $this->createUserWithoutRoles();
        $outsider = $this->createUserWithoutRoles();
        foreach ([$viewer, $outsider] as $user) $this->grantPermissionsTo($user, ['CALENDAR_VIEW', 'CRM_VIEW']);
        $project = $this->project($viewer);
        $otherProject = $this->project($outsider);
        $this->actingAs(User::findOrFail(self::RESPONSIBLE));
        $party = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'P266 '.bin2hex(random_bytes(5)),
        ])->assertOk()->json('partyId');
        $person = (int) $this->postJson('/crm/persons', ['titleId' => $this->crmTitleId(), 'lastName' => 'P266 person'])
            ->assertOk()->json('personId');
        $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        $type = (int) DB::table('CrmInteractionTypes')->where('Code', 'CALL')->value('InteractionTypeID');
        foreach ([$project, $otherProject] as $id) {
            $this->postJson("/projects/{$id}/contractors", ['PartyID' => $party])->assertOk()->assertJsonPath('success', true);
        }
        $fields = ['partyId' => $party, 'personId' => $person, 'interactionTypeId' => $type, 'interactionDate' => '2099-05-01 11:00:00'];
        $first = (int) $this->postJson('/crm/interactions', $fields + ['projectId' => $project, 'subject' => 'First dated'])
            ->assertOk()->json('interactionId');
        $second = (int) $this->postJson("/projects/{$project}/contractors/{$party}/interactions", $fields + ['subject' => 'Second dated'])
            ->assertOk()->json('interactionId');
        $other = (int) $this->postJson('/crm/interactions', $fields + ['projectId' => $otherProject, 'subject' => 'Outside project'])
            ->assertOk()->json('interactionId');
        foreach ([$first => 'project.pdf', $other => 'outside.pdf'] as $id => $file) {
            DB::statement('EXEC dbo.sp_Crm_AddInteractionAttachment ?,?,?,?,?,?,?', [
                $id, $file, 'pdf', 1, 'p266-fixture/'.$file, 'Description for '.$file, self::RESPONSIBLE,
            ]);
        }
        DB::table('CrmInteractions')->where('InteractionID', $first)->update(['Date_InsertFirst' => '2099-01-03 08:09:10']);
        DB::table('CrmInteractions')->where('InteractionID', $second)->update(['Date_InsertFirst' => '2099-01-02 15:10:11']);
        $version = DB::table('CrmInteractions')->where('InteractionID', $first)->value('Date_InsertFirst');
        $this->postJson('/crm/interactions', $fields + [
            'projectId' => $project, 'interactionId' => $first, 'subject' => 'Edited without new audit date', 'expectedVersion' => $version,
        ])->assertOk();
        $url = "/projects/{$project}/events?from=2099-05-01&to=2099-05-03&includeInteractions=1";
        $list = $this->actingAs(User::findOrFail($viewer))->getJson($url)->assertOk()
            ->assertJsonCount(2, 'interactions')->assertJsonPath('interactions.0.Subject', 'Edited without new audit date')
            ->assertJsonPath('interactions.0.Attachments.0.Description', 'Description for project.pdf')->json('interactions');
        $this->assertSame([$first, $second], array_map('intval', array_column($list, 'InteractionID')));
        $this->assertSame($version, $list[0]['Date_InsertFirst']);
        $this->assertArrayNotHasKey('FilePath', $list[0]['Attachments'][0]);
        $files = DB::select('EXEC dbo.sp_Crm_GetInteractionAttachments @ProjectID = ?', [$project]);
        $this->assertSame(['project.pdf'], array_column($files, 'FileName'));
        $this->assertSame(['outside.pdf'], array_column(DB::select('EXEC dbo.sp_Crm_GetInteractionAttachments @InteractionID = ?', [$other]), 'FileName'));
        $this->postJson("/projects/{$project}/contractors/{$party}/interactions", $fields)->assertForbidden();
        $this->getJson("/crm/interactions?projectId={$otherProject}")->assertForbidden();
        $this->actingAs(User::findOrFail($outsider))->getJson($url)->assertForbidden();
    }

    public function test_event_links_to_project_party_and_person_and_shows_in_project_tab(): void
    {
        $member = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($member, ['CALENDAR_VIEW']);
        $projectId = $this->project($member);
        $this->actingAs(User::find(self::RESPONSIBLE));
        $personId = $this->createCrmRelatedPerson(self::PARTY);
        $eventId = (int) $this->actingAs(User::find(self::RESPONSIBLE))->postJson('/calendar/events', [
            'Title' => 'جلسهٔ پروژه', 'StartDateTime' => '2099-05-01 10:00:00', 'EndDateTime' => '2099-05-01 11:00:00', 'RecurrenceType' => 'NONE',
            'LinkedProjectIDs' => [$projectId], 'LinkedPartyIDs' => [self::PARTY], 'LinkedPersonIDs' => [$personId],
        ])->assertOk()->json('eventId');

        $this->assertSame(collect(["PARTY:" . self::PARTY, "PERSON:{$personId}", "PROJECT:{$projectId}"])->sort()->values()->all(), $this->links(self::RESPONSIBLE, $eventId));

        // تبِ پروژه: عضوِ پروژه (شرکت‌کنندهٔ رویداد نیست) هم می‌بیند و جزئیات را باز می‌کند؛ غیرِعضو نه
        $ids = array_map(fn ($e) => (int) $e['EventID'], $this->projectEventIds($member, $projectId)->assertOk()->json('events'));
        $this->assertContains($eventId, $ids);
        $this->actingAs(User::find($member))->getJson("/calendar/events/{$eventId}")->assertOk()
            ->assertJsonPath('event.Title', 'جلسهٔ پروژه')->assertJsonCount(1, 'links')
            ->assertJsonPath('links.0.LinkType', 'PROJECT');
        $outsider = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($outsider, ['CALENDAR_VIEW']);
        $this->projectEventIds($outsider, $projectId)->assertForbidden();
        $this->actingAs(User::find($outsider))->getJson("/calendar/events/{$eventId}")->assertForbidden();

        // ویرایش: کلیدِ نیامده = همان قبلی؛ فهرستِ خالی = حذفِ همان نوع
        $times = ['StartDateTime' => '2099-05-01 10:00:00', 'EndDateTime' => '2099-05-01 11:00:00', 'IsAllDay' => false, 'Color' => '#1677ff'];
        $this->actingAs(User::find(self::RESPONSIBLE))->putJson("/calendar/events/{$eventId}", $times)->assertOk();
        $this->assertCount(3, $this->links(self::RESPONSIBLE, $eventId));
        $this->actingAs(User::find(self::RESPONSIBLE))->putJson("/calendar/events/{$eventId}", $times + ['LinkedProjectIDs' => []])->assertOk();
        $this->assertSame(collect(["PARTY:" . self::PARTY, "PERSON:{$personId}"])->sort()->values()->all(), $this->links(self::RESPONSIBLE, $eventId));
        $this->assertNotContains($eventId, array_map(fn ($e) => (int) $e['EventID'], $this->projectEventIds(self::RESPONSIBLE, $projectId)->json('events')));
    }

    public function test_optional_event_links_support_empty_single_and_valid_joint_selections(): void
    {
        $this->actingAs(User::find(self::RESPONSIBLE));
        $party = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'P270 party ' . bin2hex(random_bytes(6)),
        ])->assertOk()->json('partyId');
        $person = $this->createCrmRelatedPerson($party);
        $unrelated = $this->createCrmRelatedPerson(self::PARTY);
        $times = ['StartDateTime' => '2099-05-01 10:00:00', 'EndDateTime' => '2099-05-01 11:00:00'];
        foreach ([
            [[], [], []],
            [[$party], [], ["PARTY:{$party}"]],
            [[], [$person], ["PERSON:{$person}"]],
        ] as [$parties, $people, $links]) {
            $id = (int) $this->postJson('/calendar/events', $times + [
                'Title' => 'P270 optional', 'LinkedPartyIDs' => $parties, 'LinkedPersonIDs' => $people,
            ])->assertOk()->json('eventId');
            $this->putJson("/calendar/events/{$id}", $times)->assertOk();
            $this->assertSame($links, $this->links(self::RESPONSIBLE, $id));
        }

        $event = (int) $this->postJson('/calendar/events', $times + [
            'Title' => 'P270 joint', 'RecurrenceType' => 'DAILY', 'RecurrenceEndDate' => '2099-05-03',
            'LinkedPartyIDs' => [$party], 'LinkedPersonIDs' => [$person],
        ])->assertOk()->json('eventId');
        $this->putJson("/calendar/events/{$event}", $times + ['LinkedPersonIDs' => [$unrelated]])->assertUnprocessable();
        $this->putJson("/calendar/events/{$event}/occurrence", $times + ['OriginalStart' => $times['StartDateTime']])->assertOk();
        $this->assertSame(["PARTY:{$party}", "PERSON:{$person}"], $this->links(self::RESPONSIBLE, $event));
        $this->putJson("/calendar/events/{$event}", $times + ['LinkedPartyIDs' => []])->assertOk();
        $this->assertSame(["PERSON:{$person}"], $this->links(self::RESPONSIBLE, $event));
        $this->putJson("/calendar/events/{$event}", $times + ['LinkedPersonIDs' => []])->assertOk();
        $this->assertSame([], $this->links(self::RESPONSIBLE, $event));
    }

    public function test_crm_links_need_crm_view_and_projects_must_be_visible(): void
    {
        $projectId = $this->project();
        $user = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($user, ['CALENDAR_VIEW', 'CALENDAR_CREATE']);
        $eventId = (int) $this->actingAs(User::find($user))->postJson('/calendar/events', [
            'Title' => 'بدونِ CRM', 'StartDateTime' => '2099-05-02 10:00:00', 'EndDateTime' => '2099-05-02 11:00:00', 'RecurrenceType' => 'NONE',
            'LinkedPartyIDs' => [self::PARTY], 'LinkedProjectIDs' => [$projectId], // عضوِ این پروژه نیست
        ])->assertOk()->json('eventId');
        $this->assertSame(0, DB::table('CalendarEventLinks')->where('EventID', $eventId)->count(), 'طرف‌حساب بدونِ CRM_VIEW و پروژهٔ نادیدنی ثبت نمی‌شود');
        $direct = DB::selectOne('EXEC dbo.sp_Calendar_SetEventLinks @EventID = ?, @UserID = ?, @PartyIDs = ?', [
            $eventId, $user, (string) self::PARTY,
        ]);
        $this->assertFalse((bool) $direct->Success);
        $this->assertSame('مجوز انتخاب طرف‌حساب وجود ندارد.', $direct->Message);
        $this->assertDatabaseMissing('CalendarEventLinks', ['EventID' => $eventId, 'LinkType' => 'PARTY']);
    }

    public function test_project_deadline_preserves_authorized_party_links(): void
    {
        $this->actingAs(User::find(self::RESPONSIBLE));
        $partyId = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'Deadline ' . bin2hex(random_bytes(6)),
        ])->assertOk()->json('partyId');
        $title = 'Deadline ' . bin2hex(random_bytes(6));
        $this->post('/projects', [
            'ProjectTitle' => $title, 'ProjectStatusID' => 1, 'ResponsibleUserID' => self::RESPONSIBLE,
            'PlannedEndDate' => '2099-06-11', 'OwnerPartyID' => $partyId,
        ])->assertRedirect()->assertSessionHasNoErrors();

        $projectId = (int) DB::table('Projects')->where('ProjectTitle', $title)->soleValue('ProjectID');
        $eventId = (int) DB::table('ProjectDeadlineEvents')->where('ProjectID', $projectId)->soleValue('EventID');
        $this->assertSame(["PARTY:{$partyId}", "PROJECT:{$projectId}"], $this->links(self::RESPONSIBLE, $eventId));
    }

    public function test_project_member_with_attachment_grant_can_remove_another_members_file(): void
    {
        $disk = Storage::fake('public');
        $member = $this->createUserWithoutRoles();
        $outsider = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($member, ['COMMERCE_PRODUCT_FILE_DELETE']);
        $this->grantPermissionsTo($outsider, ['COMMERCE_PRODUCT_FILE_DELETE']);
        $project = $this->project($member);
        $otherProject = $this->project($member);

        $this->actingAs(User::find(self::RESPONSIBLE))->post("/projects/{$project}/comments", [
            'Comment' => 'P270 project comment',
            'attachments' => [
                UploadedFile::fake()->createWithContent('remove.txt', 'remove'),
                UploadedFile::fake()->createWithContent('keep.txt', 'keep'),
            ],
        ], ['Accept' => 'application/json'])->assertOk();
        $rows = collect(DB::select('EXEC dbo.sp_GetProjectAttachmentsList ?', [$project]))->keyBy('FileName');
        $id = $rows['remove.txt']->ProjectAttachmentID;
        $uri = "/projects/{$project}/attachments/{$id}";
        $this->actingAs(User::find($outsider))->deleteJson($uri)->assertForbidden();
        $this->actingAs(User::find($member))->deleteJson("/projects/{$otherProject}/attachments/{$id}")->assertNotFound();
        $this->deleteJson($uri)->assertOk();
        $this->get($uri)->assertNotFound();
        $this->getJson("/projects/{$project}/comments")->assertOk()
            ->assertJsonCount(1, 'comments')->assertJsonCount(1, 'attachments')
            ->assertJsonPath('attachments.0.FileName', 'keep.txt');
        $disk->assertExists($rows['keep.txt']->FilePath);
        $disk->assertMissing($rows['remove.txt']->FilePath);
    }

    public function test_party_autocomplete_is_bounded_and_requires_crm_view(): void
    {
        $allowed = $this->createUserWithoutRoles();
        $denied = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($allowed, ['CRM_VIEW']);
        $unique = 'PICKER' . strtoupper(bin2hex(random_bytes(6)));
        $partyId = (int) $this->actingAs(User::find(self::RESPONSIBLE))->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'طرف‌حساب آزمایشی ' . $unique, 'tradeName' => 'کیان ' . $unique,
        ])->assertOk()->json('partyId');

        $this->actingAs(User::find($denied))->getJson('/crm/party-options?search=' . $unique)->assertForbidden();
        $this->actingAs(User::find($allowed))->getJson('/crm/party-options?search=' . $unique)
            ->assertOk()->assertJsonCount(1, 'items')->assertJsonPath('items.0.PartyID', $partyId);
        $this->getJson('/crm/party-options?search=' . rawurlencode('كيان ' . $unique))
            ->assertOk()->assertJsonCount(1, 'items')->assertJsonPath('items.0.PartyID', $partyId);
        $arabicCode = strtr((string) $partyId, array_combine(str_split('0123456789'), preg_split('//u', '٠١٢٣٤٥٦٧٨٩', -1, PREG_SPLIT_NO_EMPTY)));
        $this->getJson('/crm/party-options?search=' . rawurlencode($arabicCode))->assertOk()
            ->assertJsonFragment(['PartyID' => $partyId]);
        $initial = $this->getJson('/crm/party-options')->assertOk()->json('items');
        $this->assertLessThanOrEqual(5, count($initial));
        $this->getJson('/crm/party-options?search=' . str_repeat('a', 201))->assertUnprocessable();
    }

    public function test_a_new_inactive_party_link_is_rejected_without_losing_a_saved_link(): void
    {
        $this->actingAs(User::find(self::RESPONSIBLE));
        $parties = [];
        for ($i = 0; $i < 2; $i++) {
            $parties[] = (int) $this->postJson('/crm/parties', [
                'partyNature' => 'LEGAL', 'officialName' => 'P256 ' . bin2hex(random_bytes(6)),
            ])->assertOk()->json('partyId');
        }
        [$saved, $forged] = $parties;
        $times = ['StartDateTime' => '2099-05-01 10:00:00', 'EndDateTime' => '2099-05-01 11:00:00'];
        $eventId = (int) $this->postJson('/calendar/events', $times + [
            'Title' => 'P256', 'LinkedPartyIDs' => [$saved],
        ])->assertOk()->json('eventId');
        foreach ($parties as $party) {
            $this->postJson("/crm/parties/{$party}/toggle")->assertOk();
        }
        $this->putJson("/calendar/events/{$eventId}", $times + ['LinkedPartyIDs' => [$saved]])->assertOk();
        $this->putJson("/calendar/events/{$eventId}", array_replace($times, [
            'StartDateTime' => '2099-05-01 10:15:00', 'LinkedPartyIDs' => [$forged],
        ]))->assertUnprocessable()->assertJsonValidationErrors('LinkedPartyIDs');
        $this->assertSame(["PARTY:{$saved}"], $this->links(self::RESPONSIBLE, $eventId));
        $this->getJson("/calendar/events/{$eventId}")->assertOk()->assertJsonPath('event.StartDateTime', $times['StartDateTime']);

        $project = $this->project();
        $this->postJson("/projects/{$project}/owner", ['OwnerPartyID' => $forged])->assertOk()->assertJsonPath('success', false);
        $this->postJson("/projects/{$project}/contractors", ['PartyID' => $forged])->assertOk()->assertJsonPath('success', false);
    }

    public function test_related_party_autocomplete_matches_arabic_letters_and_code_without_leaving_the_person_scope(): void
    {
        $this->actingAs(User::find(self::RESPONSIBLE));
        $unique = 'PICKER' . strtoupper(bin2hex(random_bytes(6)));
        $name = 'شرکت یکی ' . $unique;
        $partyId = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => $name,
        ])->assertOk()->json('partyId');
        $otherId = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => $name . ' دوم',
        ])->assertOk()->json('partyId');
        $personId = (int) $this->postJson('/crm/persons', [
            'titleId' => $this->crmTitleId(), 'lastName' => 'مخاطب ' . $unique,
        ])->assertOk()->json('personId');
        $this->postJson('/crm/relations', ['partyId' => $partyId, 'personId' => $personId])->assertOk();

        $url = "/crm/persons/{$personId}/party-options?search=";
        $this->getJson($url . rawurlencode('يكي ' . $unique))->assertOk()
            ->assertJsonCount(1, 'items')->assertJsonPath('items.0.PartyID', $partyId);
        $this->getJson($url . $partyId)->assertOk()->assertJsonPath('items.0.PartyID', $partyId);
        $this->getJson($url . $otherId)->assertOk()->assertJsonCount(0, 'items');
    }

    public function test_project_task_with_due_date_creates_a_13_oclock_event_for_the_assignee(): void
    {
        $projectId = $this->project();
        $res = $this->actingAs(User::find(self::RESPONSIBLE))->postJson("/projects/{$projectId}/tasks", [
            'ToUserID' => self::MEMBER, 'msgPriorityID' => 1, 'MessageText' => "بررسیِ نقشه‌ها\nجزئیات", 'DueDate' => '2099-07-01',
        ])->assertOk()->assertJson(['success' => true]);
        $this->assertStringContainsString('رویدادِ مهلت', $res->json('message'));

        $messageId = (int) DB::table('ProjectMessages')->where('ProjectID', $projectId)->max('MessageID');
        $eventId = (int) DB::table('CalendarEventLinks')->where('LinkType', 'MESSAGE')->where('EntityID', $messageId)->value('EventID');
        $this->assertGreaterThan(0, $eventId);
        $ev = DB::table('CalendarEvents')->where('EventID', $eventId)->first(['Title', 'StartDateTime', 'EndDateTime', 'OwnerUserID', 'CreatedByUserID']);
        $this->assertStringStartsWith('2099-07-01 13:00:00', (string) $ev->StartDateTime);
        $this->assertStringStartsWith('2099-07-01 13:30:00', (string) $ev->EndDateTime);
        $this->assertSame([self::MEMBER, self::RESPONSIBLE], [(int) $ev->OwnerUserID, (int) $ev->CreatedByUserID]);
        $this->assertStringContainsString('بررسیِ نقشه‌ها', $ev->Title);
        $this->assertSame('ACCEPTED', DB::table('CalendarEventAttendees')->where('EventID', $eventId)->where('UserID', self::MEMBER)->value('ResponseStatus'), 'بدونِ دعوتِ در انتظار');
        $this->assertContains($eventId, array_map(fn ($e) => (int) $e['EventID'], $this->projectEventIds(self::RESPONSIBLE, $projectId)->json('events')));

        // بدونِ مهلت رویدادی ساخته نمی‌شود
        $before = DB::table('CalendarEventLinks')->where('LinkType', 'MESSAGE')->count();
        $this->actingAs(User::find(self::RESPONSIBLE))->postJson("/projects/{$projectId}/tasks", ['ToUserID' => self::MEMBER, 'msgPriorityID' => 1, 'MessageText' => 'بی‌مهلت'])->assertOk();
        $this->assertSame($before, DB::table('CalendarEventLinks')->where('LinkType', 'MESSAGE')->count());
    }
}
