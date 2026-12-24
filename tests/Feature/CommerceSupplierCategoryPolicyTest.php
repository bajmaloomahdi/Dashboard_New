<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CommerceSupplierCategoryPolicyTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    private function supplier(): int
    {
        $this->actingAs(User::findOrFail(2));

        return (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => 'P262 '.Str::uuid(), 'commercialRole' => 'SUPPLIER',
            'identifierNumber' => (string) random_int(10_000_000_000, 99_999_999_999),
        ])->assertOk()->json('partyId');
    }

    private function category(?int $parent = null, bool $visible = true): int
    {
        return (int) $this->postJson('/crm/product-categories', [
            'displayName' => 'P262 '.Str::uuid(), 'parentCategoryId' => $parent, 'showInShopAndVisitor' => $visible,
        ])->assertOk()->json('productCategoryId');
    }

    private function policyUrl(int $party): string
    {
        return "/crm/parties/{$party}/supplier-category-policy";
    }

    private function lookup(int $party, ?int $brand = null): array
    {
        $query = http_build_query(['party' => $party, 'partyBrand' => $brand, 'includeCategoryPolicy' => 1]);
        $data = $this->getJson('/commerce/products/lookups?'.$query)->assertOk()->json();
        return [$data['requiresCategory'], array_map('intval', array_column($data['categories'], 'value'))];
    }

    private function fields(int $party, ?int $category, string $code): array
    {
        return ['SupplierPartyID' => $party, 'ProductCategoryID' => $category, 'ProductCode' => $code, 'Name' => $code, 'IsActive' => true];
    }

    public function test_scope_tracks_only_explicit_nodes_and_clear_retains_its_version(): void
    {
        $party = $this->supplier();
        $root = $this->category();
        $child = $this->category($root, visible: false);
        $sibling = $this->category($root);
        $url = $this->policyUrl($party);
        $this->getJson($url)->assertOk()->assertJsonPath('version', null)->assertJsonPath('categories', []);
        [$required, $initial] = $this->lookup($party);
        $this->assertFalse($required);
        $this->assertContains($child, $initial);

        $version = $this->postJson($url, ['categories' => [$root], 'version' => null])->assertOk()->json('version');
        $this->getJson($url)->assertOk()->assertJsonPath('categories', [$root]);
        [$required, $scoped] = $this->lookup($party);
        $this->assertTrue($required);
        $this->assertEqualsCanonicalizing([$root, $child, $sibling], $scoped);
        $this->postJson($url, ['categories' => [], 'version' => null])->assertConflict();
        $this->postJson("/crm/delete/product-category/{$root}")->assertUnprocessable();
        $next = $this->postJson($url, ['categories' => [$child], 'version' => $version])->assertOk()->json('version');
        $this->assertSame([true, [$child]], $this->lookup($party));
        $this->postJson($url, ['categories' => [], 'version' => $next])->assertOk();
        $this->assertDatabaseHas('CrmSupplierCategoryPolicies', ['PartyID' => $party]);
        $this->assertDatabaseMissing('CrmSupplierAllowedCategories', ['PartyID' => $party]);
        $this->assertFalse($this->lookup($party)[0]);
        $this->postJson("/crm/delete/party/{$party}")->assertOk();
        $this->assertDatabaseMissing('CrmSupplierCategoryPolicies', ['PartyID' => $party]);
    }

    public function test_brand_changes_keep_category_and_preview_blocks_a_conflicting_policy(): void
    {
        $party = $this->supplier();
        $parent = $this->category();
        $child = $this->category($parent, visible: false);
        $other = $this->category();
        $links = [];
        foreach (['a', 'b'] as $name) {
            $brand = (int) $this->postJson('/crm/brands', ['name' => $name.' '.Str::uuid()])->assertOk()->json('brandId');
            $links[] = (int) $this->postJson("/crm/parties/{$party}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            ])->assertOk()->json('partyBrandId');
        }
        $legacy = (int) $this->postJson('/commerce/products', $this->fields($party, null, 'legacy'))->assertOk()->json('ProductID');
        $url = $this->policyUrl($party);
        $version = $this->postJson($url, ['categories' => [$parent], 'version' => null])->assertOk()->json('version');
        $this->putJson("/commerce/products/{$legacy}", $this->fields($party, null, 'legacy-edited'))->assertOk();
        $this->assertSame($this->lookup($party, $links[0]), $this->lookup($party, $links[1]));
        $fields = $this->fields($party, $child, 'P262-conflict');
        $product = (int) $this->postJson('/commerce/products', $fields + ['PartyBrandID' => $links[0]])->assertOk()->json('ProductID');
        $this->putJson("/commerce/products/{$product}", $fields + ['PartyBrandID' => $links[1]])->assertOk();
        $this->postJson($url.'/preview', ['categories' => [$other]])->assertOk()
            ->assertJsonPath('conflictCount', 1)->assertJsonPath('conflicts.0.ProductCode', 'P262-conflict');
        $this->postJson($url, ['categories' => [$other], 'version' => $version])->assertUnprocessable()
            ->assertJsonPath('conflicts.0.ProductCode', 'P262-conflict');
        $this->getJson($url)->assertOk()->assertJsonPath('version', $version)->assertJsonPath('categories', [$parent]);
        $this->assertDatabaseHas('CommerceProducts', [
            'ProductID' => $product, 'PartyBrandID' => $links[1], 'ProductCategoryID' => $child, 'IsActive' => 1,
        ]);
        $this->assertDatabaseHas('CrmProductCategories', ['ProductCategoryID' => $child, 'ShowInShopAndVisitor' => 0]);
        $this->assertSame(0, DB::table('CrmPartyBrandCategories')->whereIn('PartyBrandID', $links)->count());
        $catalog = $this->getJson('/shop/catalog?'.http_build_query(['search' => 'P262-conflict', 'categories' => [$parent]]))
            ->assertOk()->assertJsonPath('total', 1)
            ->assertJsonPath('items.0.HasGift', false)->assertJsonPath('items.0.HasDiscount', false);
        $this->assertSame($product, (int) $catalog->json('items.0.ProductID'));
        $visible = array_map('intval', array_column($catalog->json('categories'), 'ProductCategoryID'));
        $this->assertContains($parent, $visible);
        $this->assertNotContains($child, $visible);
        $this->get('/shop/products/'.$product)->assertOk();
    }

    public function test_catalog_api_rejects_an_out_of_scope_assignment(): void
    {
        $party = $this->supplier();
        $allowed = $this->category();
        $other = $this->category();
        $this->postJson($this->policyUrl($party), ['categories' => [$allowed], 'version' => null])->assertOk();
        $this->postJson('/commerce/products', $this->fields($party, $other, 'forbidden'))
            ->assertUnprocessable()->assertJsonValidationErrors('ProductCategoryID');
    }

    public function test_direct_sql_rejects_enabling_a_legacy_product_without_a_category(): void
    {
        $party = $this->supplier();
        $category = $this->category();
        $product = (int) $this->postJson('/commerce/products', array_replace(
            $this->fields($party, null, 'inactive'), ['IsActive' => false],
        ))->assertOk()->json('ProductID');
        $this->postJson($this->policyUrl($party), ['categories' => [$category], 'version' => null])->assertOk();
        try {
            DB::selectOne('EXEC dbo.sp_SaveCommerceProduct ?,?,?,?,NULL,NULL,NULL,NULL,NULL,1,2',
                [$product, $party, 'inactive', 'inactive']);
            $this->fail('A restricted product was activated without a category.');
        } catch (QueryException $error) {
            $this->assertSame(51176, (int) $error->errorInfo[1]);
        }
    }

    public function test_direct_sql_rejects_an_out_of_scope_assignment(): void
    {
        $party = $this->supplier();
        $allowed = $this->category();
        $outside = $this->category();
        $this->postJson($this->policyUrl($party), ['categories' => [$allowed], 'version' => null])->assertOk();
        try {
            DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,NULL,?,1,2',
                [$party, 'sql-outside', 'sql-outside', $outside]);
            $this->fail('A direct SQL call assigned an out-of-scope category.');
        } catch (QueryException $error) {
            $this->assertSame(51176, (int) $error->errorInfo[1]);
        }
    }

    public function test_viewer_cannot_save_settings(): void
    {
        $party = $this->supplier();
        $viewer = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($viewer, ['CRM_VIEW']);
        $this->actingAs(User::findOrFail($viewer))->getJson($this->policyUrl($party))->assertOk();
        $this->postJson($this->policyUrl($party), ['categories' => [], 'version' => null])->assertForbidden();
        try {
            DB::selectOne('EXEC dbo.sp_Crm_SaveSupplierCategoryPolicy ?,?,?,NULL', [$viewer, $party, '[]']);
            $this->fail('A viewer wrote a supplier category policy directly in SQL.');
        } catch (QueryException $error) {
            $this->assertSame(51031, (int) $error->errorInfo[1]);
        }
        $this->assertDatabaseMissing('CrmSupplierCategoryPolicies', ['PartyID' => $party]);
    }
}
