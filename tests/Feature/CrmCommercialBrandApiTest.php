<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CrmCommercialBrandApiTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_commercial_brand_endpoints_require_crm_permission(): void
    {
        $this->actingAs(User::findOrFail($this->permissionlessUser()));

        $this->getJson('/crm/parties/1/commercial-brands')->assertForbidden();
        $this->postJson('/crm/parties/1/commercial-brands', [
            'brandId' => 1,
            'relationship' => 'SUPPLIER',
            'directSales' => true,
        ])->assertForbidden();
        $this->postJson('/crm/parties/1/commercial-brands', [
            'brandId' => 1, 'relationship' => 'CUSTOMER', 'active' => false,
        ])->assertForbidden();
    }

    public function test_commercial_relationship_is_required_before_any_write(): void
    {
        $this->actingAs(User::findOrFail(2))
            ->postJson('/crm/parties/1/commercial-brands', ['brandId' => 1])
            ->assertUnprocessable()
            ->assertJsonValidationErrors('relationship');
    }

    public function test_direct_sales_cannot_be_requested_for_an_agent(): void
    {
        $this->actingAs(User::findOrFail(2))
            ->postJson('/crm/parties/1/commercial-brands', [
                'brandId' => 1,
                'relationship' => 'SALES_AGENT',
                'directSales' => true,
            ])->assertUnprocessable()->assertJson(['success' => false]);
    }

    public function test_customer_brands_and_categories_are_independent_of_supplier_relationships(): void
    {
        $this->actingAs(User::findOrFail(2));
        $suffix = bin2hex(random_bytes(6));
        $partyId = $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => 'Customer brand test '.$suffix, 'commercialRole' => 'CUSTOMER',
        ])->assertOk()->json('partyId');
        $url = "/crm/parties/{$partyId}/commercial-brands";
        $brandIds = $categoryIds = [];
        foreach ([1, 2] as $index) {
            $brandIds[] = $this->postJson('/crm/brands', ['name' => "Customer brand {$suffix} {$index}"])->assertOk()->json('brandId');
            $categoryIds[] = $this->postJson('/crm/product-categories', ['displayName' => "Customer category {$suffix} {$index}"])->assertOk()->json('productCategoryId');
        }
        $first = ['brandId' => $brandIds[0], 'relationship' => 'CUSTOMER'];
        $this->postJson($url, $first + ['directSales' => true])->assertUnprocessable();
        $this->postJson($url, $first + ['areas' => [['provinceId' => 1]]])->assertUnprocessable();
        $version = $this->postJson($url, $first)->assertOk()->json('version');
        $this->postJson($url, ['brandId' => $brandIds[1], 'relationship' => 'CUSTOMER'])->assertOk();
        $this->get("/crm/parties/{$partyId}")->assertOk()->assertInertia(fn ($page) => $page->has('commercialBrands', 2)->has('brandCategories', 0));

        $categoryRows = [];
        foreach ($categoryIds as $categoryId) {
            $categoryRows[] = $this->postJson('/crm/party-brand-categories', [
                'partyId' => $partyId, 'brandId' => $brandIds[0], 'productCategoryId' => $categoryId,
            ])->assertOk()->json('partyBrandCategoryId');
        }
        $this->get("/crm/parties/{$partyId}")->assertOk()->assertInertia(fn ($page) => $page->has('commercialBrands', 2)->has('brandCategories', 2));
        [$supplierOptions, $brandOptions] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProductLookups @Search=?, @Party=?', ['Customer brand test '.$suffix, $partyId]);
        $this->assertCount(0, $supplierOptions);
        $this->assertCount(0, $brandOptions);

        $version = $this->postJson($url, $first + ['active' => false, 'version' => $version])->assertOk()->json('version');
        $links = collect($this->getJson($url)->assertOk()->json('items'));
        $this->assertCount(1, $links->filter(fn ($row) => (bool) $row['IsActive']));
        $categories = $this->getJson("/crm/party-brand-categories?partyId={$partyId}")->assertOk()->json('items');
        $this->assertCount(2, $categories);
        $this->assertSame(0, collect($categories)->filter(fn ($row) => (bool) $row['IsActive'])->count());
        $this->postJson('/crm/party-brand-categories', ['partyId' => $partyId, 'brandId' => $brandIds[0]])->assertUnprocessable();
        $this->postJson("/crm/party-brand-categories/{$categoryRows[0]}/toggle")->assertUnprocessable();
        $this->get("/crm/parties/{$partyId}")->assertOk()->assertInertia(fn ($page) => $page
            ->where('commercialBrands', fn ($rows) => collect($rows)->filter(fn ($row) => (bool) $row['IsActive'])->count() === 1));

        $this->postJson($url, $first + ['active' => true, 'version' => $version])->assertOk();
        $this->postJson("/crm/party-brand-categories/{$categoryRows[0]}/toggle")->assertOk();
        $this->get("/crm/parties/{$partyId}")->assertOk()->assertInertia(fn ($page) => $page
            ->where('commercialBrands', fn ($rows) => collect($rows)->filter(fn ($row) => (bool) $row['IsActive'])->count() === 2));
    }

    public function test_customer_brand_rejects_a_stale_update(): void
    {
        $this->actingAs(User::findOrFail(2));
        $suffix = bin2hex(random_bytes(6));
        $partyId = $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => 'Customer brand version '.$suffix, 'commercialRole' => 'CUSTOMER',
        ])->assertOk()->json('partyId');
        $brandId = $this->postJson('/crm/brands', ['name' => 'Customer brand version '.$suffix])->assertOk()->json('brandId');
        $url = "/crm/parties/{$partyId}/commercial-brands";
        $input = ['brandId' => $brandId, 'relationship' => 'CUSTOMER'];
        $version = $this->postJson($url, $input)->assertOk()->json('version');
        $this->postJson($url, $input + ['active' => false, 'version' => $version])->assertOk();
        $this->postJson($url, $input + ['active' => true, 'version' => $version])->assertConflict();
    }

    public function test_supplier_and_two_agents_can_share_a_brand_and_area_in_one_test_transaction(): void
    {
        $this->actingAs(User::findOrFail(2));
        $suffix = bin2hex(random_bytes(6));
        $province = DB::selectOne('SELECT TOP (1) ProvinceID FROM dbo.CrmCounties ORDER BY CountyID');
        $this->assertNotNull($province);
        $brandId = $this->postJson('/crm/brands', ['name' => 'Visitor test '.$suffix])->assertOk()->json('brandId');
        $depth = (int) DB::selectOne('SELECT @@TRANCOUNT AS Depth')->Depth;
        $this->assertGreaterThan(0, $depth);

        foreach (['SUPPLIER', 'SALES_AGENT', 'SALES_AGENT', 'CUSTOMER'] as $index => $role) {
            $partyId = $this->postJson('/crm/parties', [
                'partyNature' => 'INDIVIDUAL',
                'officialName' => 'Visitor test '.$suffix.' '.$index,
                'commercialRole' => $role,
            ])->assertOk()->json('partyId');
            $url = "/crm/parties/{$partyId}/commercial-brands";
            $input = [
                'brandId' => $brandId,
                'relationship' => $role,
                'areas' => $role === 'CUSTOMER' ? [] : [['provinceId' => (int) $province->ProvinceID, 'countyId' => null]],
            ];
            $version = $this->postJson($url, $input)->assertOk()->json('version');
            $this->assertMatchesRegularExpression('/^0x[0-9a-f]{16}$/i', $version);
            $this->assertSame($depth, (int) DB::selectOne('SELECT @@TRANCOUNT AS Depth')->Depth);
            $link = $this->getJson($url)->assertOk()->assertJsonCount(1, 'items')->json('items.0');
            $this->assertSame($version, $link['CommercialVersion']);
            $this->assertSame($role, $link['CommercialRelationship']);
            // A commercial brand counts even before any product category is assigned.
            $this->get("/crm/parties/{$partyId}")->assertOk()->assertInertia(fn ($page) => $page
                ->has('brandCategories', 0)
                ->has('commercialBrands', 1)
                ->where('commercialBrands.0.BrandID', fn ($value) => (int) $value === (int) $brandId)
                ->where('commercialBrands.0.IsActive', fn ($value) => (bool) $value));
            [$supplierOptions, $brandOptions] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceProductLookups @Search=?, @Party=?',
                ['Visitor test '.$suffix.' '.$index, $partyId]
            );
            $this->assertCount($role === 'SUPPLIER' ? 1 : 0, $supplierOptions);
            $this->assertCount($role === 'SUPPLIER' ? 1 : 0, $brandOptions);
            $this->assertEquals($input['areas'], json_decode($link['SalesAreas'] ?: '[]', true, flags: JSON_THROW_ON_ERROR));
            $this->assertFalse((bool) $link['DirectSalesEnabled']);
            if ($role === 'SUPPLIER') {
                $this->postJson($url, $input + ['version' => $link['CommercialVersion'], 'directSales' => true])->assertOk();
                $this->getJson($url)->assertOk()->assertJsonPath('items.0.DirectSalesEnabled', '1');
            }
        }
    }
}
