<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesCrmTitle;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CrmPersonInteractionTest extends TestCase
{
    use CreatesCrmTitle, CreatesPermissionlessUser, DatabaseTransactions;

    private const USER_FULL = 2;

    private function as(int $userId): self
    {
        $this->actingAs(User::find($userId));

        return $this;
    }

    private function createParty(): int
    {
        $digits = (string) random_int(1, 9);
        for ($i = 1; $i < 11; $i++) {
            $digits .= random_int(0, 9);
        }

        return (int) $this->as(self::USER_FULL)->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'شرکتِ تعاملِ مخاطب' . ' ' . bin2hex(random_bytes(3)), 'identifierNumber' => $digits,
        ])->assertOk()->json('partyId');
    }

    private function createPerson(): int
    {
        return (int) $this->as(self::USER_FULL)->postJson('/crm/persons', ['titleId' => $this->crmTitleId(), 'lastName' => 'تعامل‌دار' . ' ' . bin2hex(random_bytes(3))])
            ->assertOk()->json('personId');
    }

    private function typeId(string $code): int
    {
        return (int) DB::selectOne('SELECT InteractionTypeID FROM dbo.CrmInteractionTypes WHERE Code = ?', [$code])->InteractionTypeID;
    }

    private function save(array $body)
    {
        return $this->as(self::USER_FULL)->postJson('/crm/interactions', array_merge([
            'subject' => 'تعاملِ مخاطب', 'interactionDate' => '2026-10-17 11:00:00', 'interactionTypeId' => $this->typeId('CALL'),
        ], $body));
    }

    private function listForPerson(int $personId): array
    {
        return $this->as(self::USER_FULL)->getJson("/crm/interactions?personId={$personId}")->assertOk()->json('items');
    }

    private function legacyInteraction(?int $party, ?int $person, string $subject = 'مستقیم'): int
    {
        return (int) DB::table('CrmInteractions')->insertGetId([
            'InteractionType' => 'CALL', 'InteractionTypeID' => $this->typeId('CALL'),
            'PartyID' => $party, 'PersonID' => $person, 'Subject' => $subject,
            'InteractionDate' => '2026-10-17 11:00:00', 'Status' => 'DONE', 'IsActive' => 1,
            'OwnerUserID' => self::USER_FULL, 'UserID_InsertFirst' => self::USER_FULL,
        ], 'InteractionID');
    }

    private function version(int $id): string
    {
        return DB::table('CrmInteractions')->where('InteractionID', $id)
            ->selectRaw('COALESCE(Date_LastUpdate, Date_InsertFirst) AS Version')->value('Version');
    }

    public function test_both_interaction_fields_are_required(): void
    {
        $person = $this->createPerson();
        $party = $this->createParty();
        $this->save(['personId' => $person])->assertUnprocessable()->assertJsonValidationErrors('partyId');
        $this->save(['partyId' => $party])->assertUnprocessable()->assertJsonValidationErrors('personId');
    }

    public function test_both_search_endpoints_and_api_only_accept_active_relations(): void
    {
        $party = $this->createParty();
        $person = $this->createPerson();
        $other = $this->createPerson();
        $this->as(self::USER_FULL)->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        $this->save(['partyId' => $party, 'personId' => $other])->assertUnprocessable();
        $this->save(['partyId' => $party, 'personId' => 2147483647])->assertUnprocessable();

        $this->getJson("/crm/parties/{$party}/related-person-options?search={$person}")
            ->assertOk()->assertJsonCount(1, 'items')->assertJsonPath('items.0.value', $person);
        $this->getJson("/crm/persons/{$person}/party-options?search={$party}")
            ->assertOk()->assertJsonCount(1, 'items')->assertJsonPath('items.0.PartyID', $party);
        $this->getJson("/crm/persons/{$other}/party-options")->assertOk()->assertJsonCount(0, 'items');
        $this->save(['partyId' => $party, 'personId' => $person])->assertOk();

        $relation = DB::table('CrmPartyPersonRelations')->where(['PartyID' => $party, 'PersonID' => $person])->value('RelationID');
        $this->postJson("/crm/relations/{$relation}/toggle")->assertOk();
        $this->getJson("/crm/parties/{$party}/related-person-options")->assertOk()->assertJsonCount(0, 'items');
        $this->getJson("/crm/persons/{$person}/party-options")->assertOk()->assertJsonCount(0, 'items');
        $this->save(['partyId' => $party, 'personId' => $person])->assertUnprocessable();
    }

    public function test_editing_a_legacy_party_interaction_requires_and_saves_the_related_person(): void
    {
        $party = $this->createParty();
        $person = $this->createPerson();
        $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        $id = $this->legacyInteraction($party, null);
        $this->save(['interactionId' => $id, 'partyId' => $party])->assertUnprocessable()->assertJsonValidationErrors('personId');
        $this->assertNull(DB::table('CrmInteractions')->where('InteractionID', $id)->value('PersonID'));
        $this->save(['interactionId' => $id, 'partyId' => $party, 'personId' => $person, 'expectedVersion' => $this->version($id)])->assertOk();
        $this->assertSame($person, (int) DB::table('CrmInteractions')->where('InteractionID', $id)->value('PersonID'));
    }

    public function test_person_page_lists_direct_and_party_interactions(): void
    {
        $person = $this->createPerson();
        $party = $this->createParty();
        $this->as(self::USER_FULL)->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();

        $this->legacyInteraction(null, $person);
        $this->save(['partyId' => $party, 'personId' => $person, 'subject' => 'از طرفِ شرکت'])->assertOk();
        $this->legacyInteraction($party, null, 'بدونِ این مخاطب');

        $items = collect($this->listForPerson($person));
        $this->assertEqualsCanonicalizing(['مستقیم', 'از طرفِ شرکت'], $items->pluck('Subject')->all());
        $this->assertStringStartsWith('شرکتِ تعاملِ مخاطب', (string) $items->firstWhere('Subject', 'از طرفِ شرکت')['PartyName']);

        // تعاملِ مستقیمِ مخاطب در فهرستِ طرف‌حساب نمی‌آید
        $partyItems = collect($this->as(self::USER_FULL)->getJson("/crm/interactions?partyId={$party}")->json('items'));
        $this->assertNotContains('مستقیم', $partyItems->pluck('Subject')->all());

        $this->as(self::USER_FULL)->get("/crm/persons/{$person}")->assertOk()->assertInertia(fn ($page) => $page
            ->component('Crm/Persons/Show')
            ->has('interactions', 2)
            ->has('interactionTypes')
            ->has('users'));
    }

    public function test_editing_a_legacy_direct_interaction_without_a_party_is_rejected_without_changing_it(): void
    {
        $person = $this->createPerson();
        $id = $this->legacyInteraction(null, $person);
        $this->save(['interactionId' => $id, 'personId' => $person])->assertUnprocessable()->assertJsonValidationErrors('partyId');
        $this->assertNull(DB::table('CrmInteractions')->where('InteractionID', $id)->value('PartyID'));
        $this->assertSame('مستقیم', DB::table('CrmInteractions')->where('InteractionID', $id)->value('Subject'));
        $party = $this->createParty();
        $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        $this->save(['interactionId' => $id, 'partyId' => $party, 'personId' => $person, 'expectedVersion' => $this->version($id)])->assertOk();
        $this->assertDatabaseHas('CrmInteractions', ['InteractionID' => $id, 'PartyID' => $party, 'PersonID' => $person]);
    }

    public function test_relationship_changes_preserve_notes_attachments_and_follow_up_reminders(): void
    {
        $firstParty = $this->createParty();
        $secondParty = $this->createParty();
        $firstPerson = $this->createPerson();
        $secondPerson = $this->createPerson();
        foreach ([[$firstParty, $firstPerson], [$secondParty, $firstPerson], [$secondParty, $secondPerson]] as [$party, $person]) {
            $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        }
        $id = (int) $this->save([
            'partyId' => $firstParty, 'personId' => $firstPerson, 'subject' => 'تعامل اصلی', 'description' => 'متن اصلی',
            'interactionDate' => '2026-10-17 11:00:25',
        ])->assertOk()->json('interactionId');
        \Illuminate\Support\Facades\Storage::fake('local');
        $this->post("/crm/interactions/{$id}/attachments", [
            'attachments' => [\Illuminate\Http\UploadedFile::fake()->createWithContent('file.txt', 'original')],
            'descriptions' => ['توضیح فایل'],
        ], ['Accept' => 'application/json'])->assertOk();
        $child = (int) $this->save([
            'partyId' => $firstParty, 'personId' => $firstPerson, 'subject' => 'پیگیری', 'description' => 'متن پیگیری',
            'followUpOfId' => $id, 'interactionTypeId' => $this->typeId('FOLLOWUP'), 'interactionDate' => '2099-12-01 10:17:30',
        ])->assertOk()->json('interactionId');
        $event = DB::table('CalendarEventLinks')->where('CrmInteractionID', $child)->value('EventID');
        $reminder = DB::table('Reminders')->where(['EntityType' => 'CALENDAR_EVENT', 'EntityID' => $event, 'IsActive' => 1])->value('ReminderID');
        $this->assertNotNull($reminder);

        $version = $this->version($id);
        $base = ['interactionId' => $id, 'partyId' => $secondParty, 'subject' => 'تعامل اصلی'];
        $this->save($base + ['personId' => $firstPerson, 'expectedVersion' => $version])->assertOk();
        $this->save($base + ['personId' => $secondPerson, 'expectedVersion' => $version])->assertUnprocessable();
        $this->postJson('/crm/interactions', [
            'interactionId' => $id, 'partyId' => $secondParty, 'personId' => $secondPerson,
            'interactionTypeId' => $this->typeId('CALL'), 'expectedVersion' => $this->version($id),
        ])->assertOk();
        $this->assertDatabaseHas('CrmInteractions', [
            'InteractionID' => $id, 'PartyID' => $secondParty, 'PersonID' => $secondPerson,
            'Subject' => 'تعامل اصلی', 'Description' => 'متن اصلی',
        ]);
        $this->assertDatabaseHas('CrmInteractions', [
            'InteractionID' => $child, 'FollowUpOfID' => $id, 'PartyID' => $secondParty,
            'PersonID' => $secondPerson, 'Description' => 'متن پیگیری', 'InteractionDate' => '2099-12-01 10:17:30',
        ]);
        $title = DB::table('CalendarEvents')->where('EventID', $event)->value('Title');
        $partyName = DB::table('CrmParties')->where('PartyID', $secondParty)->value('OfficialName');
        $this->assertStringContainsString($partyName, $title);
        $this->assertDatabaseHas('Reminders', ['ReminderID' => $reminder, 'IsActive' => 1]);
        $attachment = DB::table('CrmInteractionAttachments')->where('InteractionID', $id)->first();
        $this->assertSame('توضیح فایل', $attachment->Description);
        $this->assertSame('original', \Illuminate\Support\Facades\Storage::disk('local')->get($attachment->FilePath));
    }

    public function test_direct_interaction_attachments_are_listed_for_the_person(): void
    {
        $person = $this->createPerson();
        $id = $this->legacyInteraction(null, $person);

        $file = \Illuminate\Http\UploadedFile::fake()->create('گزارش.pdf', 10, 'application/pdf');
        \Illuminate\Support\Facades\Storage::fake('local');
        $this->as(self::USER_FULL)->post("/crm/interactions/{$id}/attachments", ['attachments' => [$file], 'descriptions' => ['']])
            ->assertOk()->assertJson(['success' => true]);

        $items = $this->listForPerson($person);
        $this->assertCount(1, $items[0]['Attachments']);
    }

    public function test_incompatible_follow_up_contact_blocks_the_entire_relationship_change(): void
    {
        $from = $this->createParty();
        $to = $this->createParty();
        $primary = $this->createPerson();
        $other = $this->createPerson();
        foreach ([[$from, $primary], [$to, $primary], [$from, $other]] as [$party, $person]) {
            $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        }
        $root = (int) $this->save(['partyId' => $from, 'personId' => $primary])->assertOk()->json('interactionId');
        $child = (int) $this->save([
            'partyId' => $from, 'personId' => $other, 'followUpOfId' => $root, 'interactionTypeId' => $this->typeId('FOLLOWUP'),
        ])->assertOk()->json('interactionId');
        $version = $this->version($root);
        $this->save(['interactionId' => $root, 'partyId' => $to, 'personId' => $primary, 'expectedVersion' => $version])->assertUnprocessable();
        $this->assertSame($version, $this->version($root));
        $this->assertDatabaseHas('CrmInteractions', ['InteractionID' => $root, 'PartyID' => $from, 'PersonID' => $primary]);
        $this->assertDatabaseHas('CrmInteractions', ['InteractionID' => $child, 'PartyID' => $from, 'PersonID' => $other, 'FollowUpOfID' => $root]);
    }

    public function test_sql_denies_edit_for_user_without_crm_management_even_for_an_active_relation(): void
    {
        $party = $this->createParty();
        $person = $this->createPerson();
        $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $person])->assertOk();
        $id = (int) $this->save(['partyId' => $party, 'personId' => $person])->assertOk()->json('interactionId');
        $version = $this->version($id);
        $user = $this->permissionlessUser();
        $this->as($user)->postJson('/crm/interactions', ['interactionId' => $id])->assertForbidden();

        try {
            DB::selectOne(
                'EXEC dbo.sp_Crm_SaveInteraction @InteractionID=?, @InteractionTypeID=?, @PartyID=?, @PersonID=?, @Subject=?, @InteractionDate=?, @UserID=?, @ExpectedVersion=?',
                [$id, $this->typeId('CALL'), $party, $person, 'غيرمجاز', '2026-10-17 11:00:00', $user, $version]
            );
            $this->fail('A user without the CRM management permission reached the write.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(51031, (int) $error->errorInfo[1]);
        }
    }
}
