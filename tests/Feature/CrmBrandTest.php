<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Tests\TestCase;
use Tests\Concerns\CreatesPermissionlessUser;

/**
 * برند (CrmBrands) — موجودیتِ مستقلِ CRM با نامِ یکتا — و ارتباطِ چندبه‌چندِ آن با طرف‌حساب که
 * فقط از طریقِ «تعریفِ برند برایِ طرف‌حساب» (party-brand-categories) ساخته می‌شود؛ شمارش‌ها از ردیف‌هایِ فعال.
 *
 * کاربران: 2 → RoleID=1 (مدیرِ سیستم)، شاملِ CRM_VIEW و CRM_MANAGE_PARTIES
 *          3 → بدونِ این دو Permission
 */
class CrmBrandTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    private const USER_FULL = 2;

    private function as(int $userId): self
    {
        $this->actingAs(User::find($userId));

        return $this;
    }

    private function uniqueName(string $prefix = 'برندِ تست'): string
    {
        return $prefix . ' ' . strtoupper(bin2hex(random_bytes(4)));
    }

    private function createBrand(?string $name = null): array
    {
        return $this->as(self::USER_FULL)->postJson('/crm/brands', [
            'name' => $name ?? $this->uniqueName(),
        ])->assertOk()->json();
    }

    private function createParty(array $overrides = []): array
    {
        $digits = (string) random_int(1, 9);
        for ($i = 1; $i < 11; $i++) {
            $digits .= (string) random_int(0, 9);
        }

        return $this->as(self::USER_FULL)->postJson('/crm/parties', array_merge([
            'partyNature' => 'LEGAL',
            'commercialRole' => 'SALES_AGENT',
            'officialName' => 'شرکتِ تستیِ برند' . ' ' . bin2hex(random_bytes(3)),
            'identifierNumber' => $digits,
        ], $overrides))->assertOk()->json();
    }

    private function activeBrandCount(int $partyId): int
    {
        $parties = $this->as(self::USER_FULL)->getJson('/crm/parties-list')->assertOk()->json('items');

        return (int) collect($parties)->firstWhere('PartyID', (string) $partyId)['ActiveBrandCount'];
    }

    /* ==================================================================== */
    /*  CRUDِ برند                                                           */
    /* ==================================================================== */

    public function test_brand_can_be_created_listed_and_searched(): void
    {
        $name = $this->uniqueName();
        $created = $this->as(self::USER_FULL)->postJson('/crm/brands', ['name' => $name, 'description' => 'توضیحِ تست'])
            ->assertOk()->assertJson(['success' => true])->json();
        $this->assertIsInt($created['brandId']);

        $found = $this->as(self::USER_FULL)->getJson('/crm/brands?search=' . urlencode($name))->assertOk()->json('items');
        $this->assertCount(1, $found);
        $this->assertSame($name, $found[0]['Name']);
        $this->assertSame('توضیحِ تست', $found[0]['Description']);
        $this->assertSame(0, (int) $found[0]['ActivePartyCount']);
    }

    public function test_brand_edit_updates_in_place(): void
    {
        $brand = $this->createBrand();
        $newName = $this->uniqueName('برندِ ویرایش‌شده');

        $res = $this->as(self::USER_FULL)->postJson('/crm/brands', ['brandId' => $brand['brandId'], 'name' => $newName])->assertOk()->json();
        $this->assertSame($brand['brandId'], $res['brandId']);

        $found = $this->as(self::USER_FULL)->getJson('/crm/brands?search=' . urlencode($newName))->json('items');
        $this->assertCount(1, $found);
        $this->assertSame($brand['brandId'], (int) $found[0]['BrandID']);
    }

    public function test_brand_name_is_required(): void
    {
        $this->as(self::USER_FULL)->postJson('/crm/brands', ['name' => '   '])
            ->assertStatus(422)->assertJson(['success' => false]);
    }

    public function test_duplicate_brand_name_is_rejected_on_create_and_edit(): void
    {
        $name = $this->uniqueName();
        $this->createBrand($name);

        $this->as(self::USER_FULL)->postJson('/crm/brands', ['name' => $name])
            ->assertStatus(422)->assertJson(['success' => false]);
        $this->as(self::USER_FULL)->postJson('/crm/brands', ['name' => "  {$name}  "])
            ->assertStatus(422)->assertJson(['success' => false]);

        $other = $this->createBrand();
        $this->as(self::USER_FULL)->postJson('/crm/brands', ['brandId' => $other['brandId'], 'name' => $name])
            ->assertStatus(422)->assertJson(['success' => false]);
    }

    public function test_brand_toggle_and_status_filter(): void
    {
        $brand = $this->createBrand();

        $this->as(self::USER_FULL)->postJson("/crm/brands/{$brand['brandId']}/toggle")->assertOk()->assertJson(['success' => true]);

        $inactive = $this->as(self::USER_FULL)->getJson('/crm/brands?isActive=0')->json('items');
        $this->assertContains($brand['brandId'], collect($inactive)->pluck('BrandID')->map(fn ($v) => (int) $v)->all());
        $active = $this->as(self::USER_FULL)->getJson('/crm/brands?isActive=1')->json('items');
        $this->assertNotContains($brand['brandId'], collect($active)->pluck('BrandID')->map(fn ($v) => (int) $v)->all());
    }

    public function test_brand_pages_render(): void
    {
        $brand = $this->createBrand();

        $this->as(self::USER_FULL)->get('/crm/brands-page')->assertOk();
        $this->as(self::USER_FULL)->get("/crm/brands/{$brand['brandId']}")->assertOk();
        $this->as(self::USER_FULL)->get('/crm/brands/999999999')->assertNotFound();
    }

    /* ==================================================================== */
    /*  چندبه‌چند — فقط از طریقِ تعریفِ برند برایِ طرف‌حساب                  */
    /*  (قواعدِ کامل: tests/Feature/CrmPartyBrandDefinitionTest.php)          */
    /* ==================================================================== */

    private function defineBrand(int $partyId, int $brandId)
    {
        $this->as(self::USER_FULL)->postJson("/crm/parties/{$partyId}/commercial-brands", [
            'brandId' => $brandId, 'relationship' => 'SALES_AGENT',
        ])->assertOk();
        return $this->as(self::USER_FULL)->postJson('/crm/party-brand-categories', ['partyId' => $partyId, 'brandId' => $brandId]);
    }

    public function test_brand_can_be_defined_for_many_parties_and_party_for_many_brands(): void
    {
        $nameA = $this->uniqueName();
        $brandA = $this->createBrand($nameA);
        $brandB = $this->createBrand();
        $party1 = $this->createParty();
        $party2 = $this->createParty();

        foreach ([[$party1, $brandA], [$party1, $brandB], [$party2, $brandA]] as [$party, $brand]) {
            $this->defineBrand($party['partyId'], $brand['brandId'])->assertOk()->assertJson(['success' => true]);
        }

        $this->assertSame(2, $this->activeBrandCount($party1['partyId']));
        $this->assertSame(1, $this->activeBrandCount($party2['partyId']));

        $brandAList = $this->as(self::USER_FULL)->getJson('/crm/brands?search=' . urlencode($nameA))->json('items');
        $this->assertSame(2, (int) $brandAList[0]['ActivePartyCount']);

        $this->as(self::USER_FULL)->get("/crm/brands/{$brandA['brandId']}")->assertOk()
            ->assertInertia(fn ($page) => $page->component('Crm/Brands/Show')->has('parties', 2));
    }

    public function test_brand_related_parties_are_grouped_by_actual_brand_relationship(): void
    {
        $this->as(self::USER_FULL)->getJson('/grid-column-preferences/crm.brands.parties')->assertOk()
            ->assertJsonPath('columns.relationship', 'نوع ارتباط')->assertJsonPath('columns.linkStatus', 'وضعیت ارتباط')
            ->assertJsonPath('columns.cooperation', 'وضعیت همکاری')->assertJsonPath('required', ['party']);
        $name = $this->uniqueName('P252 tabs');
        $brand = (int) $this->createBrand($name)['brandId'];
        $supplier = (int) $this->createParty(['commercialRole' => 'SALES_AGENT'])['partyId'];
        $agent = (int) $this->createParty(['commercialRole' => 'SUPPLIER'])['partyId'];
        $customer = (int) $this->createParty(['commercialRole' => 'CUSTOMER'])['partyId'];
        $purchaseOnly = (int) $this->createParty(['commercialRole' => 'CUSTOMER'])['partyId'];

        foreach ([$supplier => 'SUPPLIER', $agent => 'SALES_AGENT'] as $party => $relationship) {
            $this->postJson("/crm/parties/{$party}/commercial-brands", ['brandId' => $brand, 'relationship' => $relationship])->assertOk();
        }
        $this->postJson('/crm/party-brand-categories', ['partyId' => $customer, 'brandId' => $brand])->assertOk();
        $category = (int) $this->postJson('/crm/product-categories', ['displayName' => $name])->assertOk()->json('productCategoryId');
        $this->postJson('/crm/party-brand-categories', ['partyId' => $customer, 'brandId' => $brand, 'productCategoryId' => $category])->assertOk();
        $this->postJson("/crm/parties/{$purchaseOnly}/purchase-policy", [
            'restrictBrands' => true, 'restrictCategories' => false, 'brands' => [$brand], 'categories' => [], 'version' => null,
        ])->assertOk();

        $expected = [$supplier => 'SUPPLIER', $agent => 'SALES_AGENT', $customer => 'CUSTOMER'];
        $this->get("/crm/brands/{$brand}")->assertOk()->assertInertia(fn ($page) => $page->has('parties', 3)
            ->where('parties', function ($rows) use ($expected, $customer) {
                $this->assertEquals($expected, collect($rows)->pluck('BrandPartyGroup', 'PartyID')->all());
                $this->assertSame(2, (int) collect($rows)->first(fn ($row) => (int) $row['PartyID'] === $customer)['ActiveRowCount']);
                return true;
            }));
        $links = $this->getJson("/crm/parties/{$agent}/commercial-brands")->assertOk();
        $this->postJson("/crm/parties/{$agent}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SALES_AGENT', 'active' => false, 'version' => $links->json('items.0.CommercialVersion')])->assertOk();
        $this->get("/crm/brands/{$brand}")->assertOk()->assertInertia(fn ($page) => $page->has('parties', 3)
            ->where('parties', function ($rows) use ($agent) {
                $row = collect($rows)->first(fn ($row) => (int) $row['PartyID'] === $agent);
                return $row['BrandPartyGroup'] === 'SALES_AGENT' && !(bool) $row['BrandLinkIsActive'];
            }));
        $this->assertSame(2, (int) $this->getJson('/crm/brands?search='.urlencode($name))->assertOk()->json('items.0.ActivePartyCount'));
    }

    public function test_inactive_brand_cannot_be_defined_for_a_party(): void
    {
        $brand = $this->createBrand();
        $party = $this->createParty();
        $this->as(self::USER_FULL)->postJson("/crm/brands/{$brand['brandId']}/toggle")->assertOk();

        $this->as(self::USER_FULL)->postJson('/crm/party-brand-categories', [
            'partyId' => $party['partyId'], 'brandId' => $brand['brandId'],
        ])->assertStatus(422)->assertJson(['success' => false]);
    }

    public function test_party_card_count_follows_active_rows(): void
    {
        $brand = $this->createBrand();
        $party = $this->createParty();
        $row = $this->defineBrand($party['partyId'], $brand['brandId'])->json('partyBrandCategoryId');
        $this->assertSame(1, $this->activeBrandCount($party['partyId']));

        $this->as(self::USER_FULL)->postJson("/crm/party-brand-categories/{$row}/toggle")->assertOk();
        $this->assertSame(0, $this->activeBrandCount($party['partyId']));
    }

    /* ==================================================================== */
    /*  Permission                                                           */
    /* ==================================================================== */

    public function test_brand_endpoints_require_permissions(): void
    {
        $brand = $this->createBrand();
        $party = $this->createParty();

        $this->as($this->permissionlessUser())->get('/crm/brands-page')->assertStatus(403);
        $this->as($this->permissionlessUser())->get("/crm/brands/{$brand['brandId']}")->assertStatus(403);
        $this->as($this->permissionlessUser())->getJson('/crm/brands')->assertStatus(403);
        $this->as($this->permissionlessUser())->postJson('/crm/brands', ['name' => $this->uniqueName()])->assertStatus(403);
        $this->as($this->permissionlessUser())->postJson("/crm/brands/{$brand['brandId']}/toggle")->assertStatus(403);
        $this->as($this->permissionlessUser())->getJson("/crm/party-brand-categories?partyId={$party['partyId']}")->assertStatus(403);
        $this->as($this->permissionlessUser())->postJson('/crm/party-brand-categories', ['partyId' => $party['partyId'], 'brandId' => $brand['brandId']])->assertStatus(403);
    }
}
