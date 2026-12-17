<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesCrmTitle;
use Tests\TestCase;

class UserCrmLinkTest extends TestCase
{
    use CreatesCrmTitle, DatabaseTransactions;

    private const ADMIN = 2;

    private function as(int $userId): self
    {
        $this->actingAs(User::find($userId));

        return $this;
    }

    private function party(): int
    {
        $digits = (string) random_int(1, 9);
        for ($i = 1; $i < 11; $i++) {
            $digits .= random_int(0, 9);
        }

        return (int) $this->as(self::ADMIN)->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'طرف‌حسابِ کاربردار ' . bin2hex(random_bytes(3)), 'identifierNumber' => $digits,
        ])->assertOk()->json('partyId');
    }

    private function person(): int
    {
        return (int) $this->as(self::ADMIN)->postJson('/crm/persons', [
            'titleId' => $this->crmTitleId(), 'firstName' => 'مخاطبِ', 'lastName' => 'کاربردار ' . bin2hex(random_bytes(3)),
        ])->assertOk()->json('personId');
    }

    private function newUser(): object
    {
        $name = 'crmlink_' . bin2hex(random_bytes(4));
        $this->as(self::ADMIN)->post('/users', ['UserName' => $name, 'Password' => 'secret123', 'FirstName' => 'تست', 'LastName' => 'اتصال'])
            ->assertRedirect('/users')->assertSessionHasNoErrors();

        return DB::table('Users')->where('UserName', $name)->first(['UserID', 'UserType', 'CrmPersonID', 'CrmPartyID']);
    }

    private function userRow(int $id): object
    {
        return DB::table('Users')->where('UserID', $id)->first(['UserType', 'CrmPersonID', 'CrmPartyID']);
    }

    public function test_user_form_only_creates_internal_users_and_cannot_overwrite_existing_crm_links(): void
    {
        $personId = $this->person();
        $user = $this->newUser();
        $this->assertSame('INTERNAL', $user->UserType);
        $this->assertNull($user->CrmPersonID);
        $this->assertNull($user->CrmPartyID);

        $url = "/crm/persons/{$personId}/user";
        $this->as(self::ADMIN)->postJson($url, ['userId' => $user->UserID, 'userType' => 'INTERNAL'])->assertOk();
        $this->as(self::ADMIN)->put("/users/{$user->UserID}", ['FirstName' => 'نام اصلاح‌شده'])->assertSessionHasNoErrors();
        $this->assertSame($personId, (int) $this->userRow($user->UserID)->CrmPersonID);

        $name = 'crmlink_invalid_' . bin2hex(random_bytes(3));
        $this->as(self::ADMIN)->post('/users', [
            'UserName' => $name, 'Password' => 'secret123', 'UserType' => 'PERSON', 'CrmPersonID' => $personId,
        ])->assertSessionHasErrors(['UserType', 'CrmPersonID']);
        $this->assertFalse(DB::table('Users')->where('UserName', $name)->exists());

        $this->as(self::ADMIN)->put("/users/{$user->UserID}", [
            'UserType' => 'PARTY', 'CrmPartyID' => $this->party(),
        ])->assertSessionHasErrors(['UserType', 'CrmPartyID']);
        $row = $this->userRow($user->UserID);
        $this->assertSame('INTERNAL', $row->UserType);
        $this->assertSame($personId, (int) $row->CrmPersonID);
        $this->assertNull($row->CrmPartyID);

        $second = $this->newUser();
        $otherPerson = $this->person();
        $this->as(self::ADMIN)->postJson("/crm/persons/{$otherPerson}/user", ['userId' => $user->UserID])
            ->assertUnprocessable();
        $this->assertSame($personId, (int) $this->userRow($user->UserID)->CrmPersonID);
        $this->as(self::ADMIN)->postJson($url, ['userId' => $second->UserID])->assertOk();
        $this->assertNull($this->userRow($user->UserID)->CrmPersonID);
        $this->assertSame($personId, (int) $this->userRow($second->UserID)->CrmPersonID);
    }

    public function test_crm_page_assigns_replaces_and_removes_the_user(): void
    {
        $partyId = $this->party();
        $first = $this->newUser();
        $second = $this->newUser();

        $this->as(self::ADMIN)->postJson("/crm/parties/{$partyId}/user", ['userId' => $first->UserID])->assertOk()->assertJson(['success' => true]);
        $this->assertSame('PARTY', $this->userRow($first->UserID)->UserType);
        $detail = DB::selectOne('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [$partyId]);
        $this->assertSame((int) $first->UserID, (int) $detail->LinkedUserID);

        // جایگزینی: کاربرِ قبلی «داخلی» می‌شود
        $this->as(self::ADMIN)->postJson("/crm/parties/{$partyId}/user", ['userId' => $second->UserID])->assertOk();
        $this->assertSame('INTERNAL', $this->userRow($first->UserID)->UserType);
        $this->assertSame($partyId, (int) $this->userRow($second->UserID)->CrmPartyID);

        // کاربری که به مخاطبِ دیگری وصل است، قابلِ اتصال نیست
        $personId = $this->person();
        $this->as(self::ADMIN)->postJson("/crm/persons/{$personId}/user", ['userId' => $second->UserID])->assertStatus(422);
        $this->assertSame('PARTY', $this->userRow($second->UserID)->UserType);

        // برداشتنِ اتصال
        $this->as(self::ADMIN)->postJson("/crm/parties/{$partyId}/user", ['userId' => null])->assertOk();
        $this->assertSame('INTERNAL', $this->userRow($second->UserID)->UserType);

        $this->as(self::ADMIN)->postJson("/crm/persons/{$personId}/user", ['userId' => $second->UserID])->assertOk();
        $this->assertSame($personId, (int) $this->userRow($second->UserID)->CrmPersonID);

        // از صفحهٔ مخاطب: کاربرِ داخلی با همین مخاطب (پچِ ۱۲۲)
        $this->as(self::ADMIN)->postJson("/crm/persons/{$personId}/user", ['userId' => $first->UserID, 'userType' => 'INTERNAL'])->assertOk();
        $row = $this->userRow($first->UserID);
        $this->assertSame('INTERNAL', $row->UserType);
        $this->assertSame($personId, (int) $row->CrmPersonID);
        $this->assertSame('INTERNAL', $this->userRow($second->UserID)->UserType, 'کاربرِ قبلیِ این مخاطب جدا می‌شود');
        $this->assertNull($this->userRow($second->UserID)->CrmPersonID);
        $this->assertSame('INTERNAL', DB::selectOne('EXEC dbo.sp_Crm_GetPerson @PersonID = ?', [$personId])->LinkedUserType);
        $this->as(self::ADMIN)->postJson("/crm/persons/{$personId}/user", ['userId' => $first->UserID, 'userType' => 'PARTY'])->assertStatus(422);
        $second = $first; // برایِ بررسیِ فهرستِ پایین: کاربرِ متصلِ فعلی

        $users = collect($this->as(self::ADMIN)->getJson('/crm/linkable-users')->assertOk()->json('users'));
        $listed = $users->firstWhere('UserID', (int) $second->UserID);
        $this->assertSame('INTERNAL', $listed['UserType']);
        $this->assertNotNull($listed['CrmLinkName']);
    }
}
