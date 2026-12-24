<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\GlobalSearch\AccessContext;
use App\Services\GlobalSearch\PersianNormalizer;
use App\Services\GlobalSearch\Providers\CrmSearchProvider;
use App\Services\GlobalSearch\SearchQuery;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CrmPersonTitleDisplayTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_related_people_titles_reach_crm_calendar_and_global_search_without_changing_raw_names(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = bin2hex(random_bytes(5));
        $title = 'عنوان '.$tag;
        $titleId = (int) DB::selectOne('EXEC dbo.sp_Crm_SaveTitle NULL,?,0,2', [$title])->TitleID;
        $name = 'احمدی '.$tag;
        $person = (int) $this->postJson('/crm/persons', ['titleId' => $titleId, 'lastName' => $name])->assertOk()->json('personId');
        $legacy = (int) $this->postJson('/crm/persons', ['titleId' => $titleId, 'lastName' => $name.' دوم'])->assertOk()->json('personId');
        DB::table('CrmPersons')->where('PersonID', $legacy)->update(['TitleID' => null]);
        $party = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'طرف‌حساب '.$tag,
            'identifierNumber' => (string) random_int(10_000_000_000, 99_999_999_999),
        ])->assertOk()->json('partyId');
        foreach ([$person, $legacy] as $id) {
            $this->postJson('/crm/relations', ['partyId' => $party, 'personId' => $id])->assertOk();
        }

        $relations = collect($this->getJson("/crm/relations?partyId={$party}")->assertOk()->json('items'))->keyBy('PersonID');
        $this->assertSame($name, $relations[$person]['PersonName']);
        $this->assertSame($title, $relations[$person]['PersonTitleName']);
        $this->assertNull($relations[$legacy]['PersonTitleName']);
        $this->getJson("/crm/parties/{$party}/related-person-options?".http_build_query(['search' => $title]))
            ->assertOk()->assertJsonCount(1, 'items')->assertJsonPath('items.0.label', "{$title} {$name}");
        $this->getJson("/crm/parties/{$party}/related-person-options?".http_build_query(['search' => $name]))
            ->assertOk()->assertJsonCount(2, 'items');

        $interactionType = DB::table('CrmInteractionTypes')->where('Code', 'CALL')->value('InteractionTypeID');
        $this->postJson('/crm/interactions', [
            'partyId' => $party, 'personId' => $person, 'interactionTypeId' => $interactionType,
            'subject' => 'تعامل '.$tag, 'interactionDate' => '2026-10-17 11:00:00',
        ])->assertOk();
        $this->getJson("/crm/interactions?partyId={$party}")->assertOk()
            ->assertJsonPath('items.0.PersonName', $name)->assertJsonPath('items.0.PersonTitleName', $title);

        $event = (int) $this->postJson('/calendar/events', [
            'Title' => 'رویداد '.$tag, 'StartDateTime' => '2099-05-01 10:00:00', 'EndDateTime' => '2099-05-01 11:00:00',
            'RecurrenceType' => 'NONE', 'LinkedPersonIDs' => [$person],
        ])->assertOk()->json('eventId');
        $this->getJson("/calendar/events/{$event}")->assertOk()
            ->assertJsonPath('links.0.DisplayName', "{$title} {$name}");
        $batch = DB::selectOne('EXEC dbo.sp_Calendar_GetEventLinksBatch ?', [json_encode([$event], JSON_THROW_ON_ERROR)]);
        $this->assertSame($title, $batch->PersonTitleName);
        $this->assertSame($name, $batch->DisplayName);

        $provider = new class(new PersianNormalizer) extends CrmSearchProvider {
            protected function execute(string $sql, array $bindings, int $timeoutSeconds): array
            {
                return array_map(fn ($row) => (array) $row, DB::select($sql, $bindings));
            }
        };
        $query = new SearchQuery($tag, $tag, [$tag]);
        $result = $provider->search($query, new AccessContext(2, true, ['CRM_VIEW']), 20, 2);
        $people = collect($result->items)->where('type', 'person')->keyBy('id');
        $this->assertSame("{$title} {$name}", $people[$person]->title);
        $this->assertSame($name.' دوم', $people[$legacy]->title);

        $unauthorized = $this->createUserWithoutRoles();
        $this->actingAs(User::findOrFail($unauthorized))->getJson("/crm/parties/{$party}/related-person-options")->assertForbidden();
        $this->assertSame([], $provider->search($query, new AccessContext($unauthorized, true, []), 20, 2)->items);
    }
}
