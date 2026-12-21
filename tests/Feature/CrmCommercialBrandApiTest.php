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

    public function test_brand_details_require_role_and_preserve_operational_relationships(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'P252 revised '.bin2hex(random_bytes(6));
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $category = (int) $this->postJson('/crm/product-categories', ['displayName' => $tag])->assertOk()->json('productCategoryId');
        foreach ([null, 'CUSTOMER', 'SUPPLIER', 'SALES_AGENT'] as $role) {
            $party = (int) $this->postJson('/crm/parties', ['partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.($role ?? 'CRM'), 'commercialRole' => $role])->assertOk()->json('partyId');
            $market = "/crm/parties/{$party}/customer-market";
            $detail = ['partyId' => $party, 'brandId' => $brand, 'productCategoryId' => $category, 'sharePercent' => 25, 'entryDate' => '2025-01-01', 'exitDate' => '2030-01-01'];
            $marketInput = ['brands' => [], 'categories' => [$category], 'expectedBrands' => [], 'expectedCategories' => []];
            if ($role === null) {
                $this->getJson($market)->assertOk()->assertJsonPath('brands', []);
                $this->postJson($market, $marketInput)->assertUnprocessable();
                $this->postJson('/crm/party-brand-categories', $detail)->assertUnprocessable()->assertJsonPath('message', 'ابتدا نقش تجاری طرف‌حساب را مشخص کنید.');
                $this->postJson("/crm/parties/{$party}/commercial-brands", ['brandId' => $brand, 'relationship' => 'CUSTOMER'])->assertUnprocessable();
                $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Crm_SavePartyBrandCategory @PartyID=?,@BrandID=?,@ProductCategoryID=?,@UserID=2', [$party, $brand, $category])->Success);
                $this->assertSame(0, (int) DB::scalar('SELECT COUNT(*) FROM dbo.CrmPartyBrands WHERE PartyID=?', [$party]));
                continue;
            }
            if ($role === 'CUSTOMER') {
                $this->postJson($market, $marketInput)->assertOk();
            } else {
                $this->postJson($market, $marketInput)->assertUnprocessable();
                $this->postJson('/crm/party-brand-categories', $detail)->assertUnprocessable();
                $this->postJson("/crm/parties/{$party}/commercial-brands", ['brandId' => $brand, 'relationship' => $role])->assertOk();
            }
            $id = (int) $this->postJson('/crm/party-brand-categories', $detail)->assertOk()->json('partyBrandCategoryId');
            $link = DB::selectOne('SELECT * FROM dbo.CrmPartyBrands WHERE PartyID=? AND BrandID=?', [$party, $brand]);
            $this->assertSame($role, $link->CommercialRelationship);
            $this->assertSame(0, (int) $link->DirectSalesEnabled);
            $this->assertSame($role, DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$party]));
            if ($role === 'CUSTOMER') {
                $this->getJson($market)->assertOk()->assertJsonPath('brands', [$brand])->assertJsonPath('categories', [$category]);
                $this->getJson("/crm/parties/{$party}/purchase-policy")->assertOk()->assertJsonPath('restrictBrands', false);
            }
            $this->postJson('/crm/party-brand-categories', array_replace($detail, ['partyBrandCategoryId' => $id, 'sharePercent' => 40]))->assertOk();
            $this->assertSame(40.0, (float) DB::scalar('SELECT SharePercent FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID=?', [$id]));
            $this->postJson("/crm/party-brand-categories/{$id}/toggle")->assertOk();
            $this->assertSame(0, (int) DB::scalar('SELECT IsActive FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID=?', [$id]));
            $this->postJson("/crm/party-brand-categories/{$id}/toggle")->assertOk();
            if ($role !== 'CUSTOMER') {
                $version = $this->getJson("/crm/parties/{$party}/commercial-brands")->assertOk()->json('items.0.CommercialVersion');
                $this->postJson("/crm/parties/{$party}/commercial-brands", ['brandId' => $brand, 'relationship' => $role, 'version' => $version, 'active' => false])->assertOk();
                $this->postJson('/crm/party-brand-categories', array_replace($detail, ['partyBrandCategoryId' => $id, 'sharePercent' => 50]))->assertOk();
                $this->assertSame(0, (int) DB::scalar('SELECT IsActive FROM dbo.CrmPartyBrands WHERE PartyBrandID=?', [$link->PartyBrandID]));
            }
            $this->postJson("/crm/delete/party-brand-category/{$id}")->assertOk();
            $this->assertSame(0, (int) DB::scalar('SELECT COUNT(*) FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID=?', [$id]));
            if ($role !== 'CUSTOMER') {
                $this->assertSame($role, DB::scalar('SELECT CommercialRelationship FROM dbo.CrmPartyBrands WHERE PartyBrandID=?', [$link->PartyBrandID]));
            }
        }
    }

    public function test_unclassified_legacy_brand_details_are_read_only(): void
    {
        $this->actingAs(User::findOrFail(2));
        $legacy = DB::selectOne('SELECT TOP(1) pb.PartyID,pb.BrandID,pb.PartyBrandID,d.PartyBrandCategoryID,d.ProductCategoryID,d.SharePercent FROM dbo.CrmParties p JOIN dbo.CrmPartyBrands pb ON pb.PartyID=p.PartyID JOIN dbo.CrmPartyBrandCategories d ON d.PartyBrandID=pb.PartyBrandID WHERE p.CommercialRole IS NULL ORDER BY d.PartyBrandCategoryID');
        if (!$legacy) {
            $this->markTestSkipped('No historical unclassified brand detail in the official development database.');
        }
        $party = (int) $legacy->PartyID;
        $id = (int) $legacy->PartyBrandCategoryID;
        $this->get("/crm/parties/{$party}")->assertOk();
        $this->postJson('/crm/party-brand-categories', ['partyBrandCategoryId' => $id, 'brandId' => (int) $legacy->BrandID, 'productCategoryId' => $legacy->ProductCategoryID, 'sharePercent' => 1])->assertUnprocessable();
        $this->postJson("/crm/party-brand-categories/{$id}/toggle")->assertUnprocessable();
        $this->postJson("/crm/delete/party-brand-category/{$id}")->assertUnprocessable();
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Crm_TogglePartyBrandCategoryActive ?,2', [$id])->Success);
        $this->assertSame(0, (int) DB::selectOne("EXEC dbo.sp_Crm_DeleteRecord 'PARTY_BRAND_CATEGORY',?,2", [$id])->Success);
        $this->assertSame((float) $legacy->SharePercent, (float) DB::scalar('SELECT SharePercent FROM dbo.CrmPartyBrandCategories WHERE PartyBrandCategoryID=?', [$id]));
    }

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

    public function test_typed_brand_cannot_be_resolved_as_legacy_and_orderability_filter_reports_all_issues(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'Brand orderability '.bin2hex(random_bytes(6));
        $supplier = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag, 'commercialRole' => 'SUPPLIER',
        ])->assertOk()->json('partyId');
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $link = $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
        ])->assertOk()->json();
        $product = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2', [$supplier, $tag, $tag, $link['partyBrandId']])->ProductID;
        DB::statement("EXEC dbo.sp_SetCommerceProductPackaging ?,NULL,0,'[]',2", [$product]);
        $this->getJson('/commerce/products/'.$product)->assertOk()
            ->assertJsonPath('orderability.OrderabilityStatus', 'PACKAGING_MISSING');
        $status = DB::selectOne('SELECT * FROM dbo.fn_CommerceProductOrderability(?)', [$product]);
        $this->assertSame(1, (int) $status->PackagingMissing);
        $this->assertSame(1, (int) $status->BasePriceMissing);
        $this->assertSame(0, (int) $status->CatalogEligible);
        // Both issue filters must find the same product even when only one is its primary status.
        foreach (['PACKAGING_MISSING', 'BASE_PRICE_MISSING'] as $issue) {
            $this->getJson('/commerce/products/data?'.http_build_query([
                'search' => $tag, 'page' => 1, 'size' => 10, 'sort' => 'name', 'descending' => 0, 'filters' => ['orderability' => [$issue]],
            ]))->assertOk()->assertJsonPath('total', 1)->assertJsonPath('items.0.ProductID', (string) $product);
        }
        foreach (range(1, 11) as $index) {
            DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2', [$supplier, $tag.'-'.str_pad((string) $index, 2, '0', STR_PAD_LEFT), $tag.' '.$index, $link['partyBrandId']]);
        }
        foreach ([[], ['orderability' => ['BASE_PRICE_MISSING']]] as $filters) {
            $query = ['search' => $tag, 'size' => 10, 'sort' => 'code', 'descending' => 1, 'filters' => $filters];
            $firstPage = $this->getJson('/commerce/products/data?'.http_build_query($query + ['page' => 1]))->assertOk()->assertJsonPath('total', 12)->assertJsonCount(10, 'items')->json('items');
            $secondPage = $this->getJson('/commerce/products/data?'.http_build_query($query + ['page' => 2]))->assertOk()->assertJsonPath('total', 12)->assertJsonCount(2, 'items')->json('items');
            $codes = array_column([...$firstPage, ...$secondPage], 'ProductCode');
            $sorted = $codes;
            rsort($sorted, SORT_STRING);
            $this->assertSame($sorted, $codes);
            $this->assertCount(12, array_unique($codes));
        }
        $selection = [['partyBrandId' => (int) $link['partyBrandId'], 'version' => $link['version']]];
        $path = "/crm/parties/{$supplier}/commercial-brands/resolve-legacy";
        $this->postJson($path, ['mode' => 'PREVIEW', 'selection' => $selection])->assertOk()->assertJsonPath('items.0.ReasonCode', 'ALREADY_TYPED');
        $this->postJson($path, ['mode' => 'APPLY', 'expectedRole' => 'SUPPLIER', 'selection' => $selection])->assertConflict();
        $this->assertSame('SUPPLIER', DB::scalar('SELECT CommercialRelationship FROM dbo.CrmPartyBrands WHERE PartyBrandID=?', [$link['partyBrandId']]));
        $this->actingAs(User::findOrFail($this->permissionlessUser()));
        $this->postJson($path, ['mode' => 'PREVIEW', 'selection' => $selection])->assertForbidden();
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

    public function test_customer_market_permissions_are_enforced_by_both_api_and_sql(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'Market permission '.bin2hex(random_bytes(6));
        $party = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag, 'commercialRole' => 'CUSTOMER',
        ])->assertOk()->json('partyId');
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $category = (int) $this->postJson('/crm/product-categories', ['displayName' => $tag])->assertOk()->json('productCategoryId');
        $viewer = $this->createUserWithoutRoles();
        $manager = $this->createUserWithoutRoles();
        $denied = $this->permissionlessUser();
        $this->grantPermissionsTo($viewer, ['CRM_VIEW']);
        $this->grantPermissionsTo($manager, ['CRM_VIEW', 'CRM_MANAGE_PARTIES']);
        $url = "/crm/parties/{$party}/customer-market";
        $payload = ['brands' => [$brand], 'categories' => [$category], 'expectedBrands' => [], 'expectedCategories' => []];
        $this->actingAs(User::findOrFail($denied))->getJson($url)->assertForbidden();
        $this->postJson($url, $payload)->assertForbidden();
        $this->actingAs(User::findOrFail($viewer))->getJson($url)->assertOk()->assertJsonPath('brands', [])->assertJsonPath('categories', []);
        $this->postJson($url, $payload)->assertForbidden();
        $statements = [
            ['EXEC dbo.sp_Crm_GetCustomerMarketAssociations ?,?', [$party, $denied]],
            ['EXEC dbo.sp_Crm_SaveCustomerMarketAssociations ?,?,?,?,?,?', [$party, $viewer, json_encode([$brand]), json_encode([$category]), '[]', '[]']],
            ['EXEC dbo.sp_Crm_SaveCustomerMarketAssociations ?,?,?,?,?,?', [$party, $denied, json_encode([$brand]), json_encode([$category]), '[]', '[]']],
        ];
        foreach ($statements as [$statement, $bindings]) {
            try {
                DB::select($statement, $bindings);
                $this->fail('Customer market SQL accepted an unauthorized actor.');
            } catch (\Illuminate\Database\QueryException $error) {
                $this->assertSame(51031, (int) $error->errorInfo[1]);
            }
        }
        $this->actingAs(User::findOrFail($manager))->getJson($url)->assertOk()->assertJsonPath('brands', [])->assertJsonPath('categories', []);
        $this->postJson($url, $payload)->assertOk();
        $this->actingAs(User::findOrFail($viewer))->getJson($url)->assertOk()->assertJsonPath('brands', [$brand])->assertJsonPath('categories', [$category]);
        $this->actingAs(User::findOrFail($manager))->getJson("/crm/parties/{$party}/purchase-policy")->assertOk()
            ->assertJsonPath('restrictBrands', false)->assertJsonPath('restrictCategories', false);
    }

    public function test_commercial_brand_lifecycle_preserves_settings_and_enforces_existing_permissions(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $suffix = bin2hex(random_bytes(6));
        $supplier = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => 'Brand lifecycle '.$suffix, 'commercialRole' => 'SUPPLIER',
        ])->assertOk()->json('partyId');
        $brand = (int) $this->postJson('/crm/brands', ['name' => 'Brand lifecycle '.$suffix])->assertOk()->json('brandId');
        $area = DB::selectOne('SELECT TOP (1) ProvinceID,CountyID FROM dbo.CrmCounties WHERE IsActive=1 ORDER BY CountyID');
        $url = "/crm/parties/{$supplier}/commercial-brands";
        $input = ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            'areas' => [['provinceId' => (int) $area->ProvinceID, 'countyId' => (int) $area->CountyID]]];
        $created = $this->postJson($url, $input)->assertOk()->json();
        $id = (int) $created['partyBrandId'];
        $version = $created['version'];
        $deleteUrl = "$url/$id/delete";
        $status = ['brandId' => $brand, 'relationship' => 'SUPPLIER'];
        $viewer = $this->createUserWithoutRoles();
        $manager = $this->createUserWithoutRoles();
        $deleter = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($viewer, ['CRM_VIEW']);
        $this->grantPermissionsTo($manager, ['CRM_VIEW', 'CRM_MANAGE_PARTIES']);
        $this->grantPermissionsTo($deleter, ['CRM_VIEW', 'CRM_DELETE']);
        $this->actingAs(User::findOrFail($viewer))->getJson($url)->assertOk()->assertJsonCount(1, 'items');
        $this->postJson($url, $status + ['active' => false, 'version' => $version])->assertForbidden();
        $this->postJson($deleteUrl, ['version' => $version])->assertForbidden();
        $this->actingAs(User::findOrFail($deleter))->postJson($url, $status + ['active' => false, 'version' => $version])->assertForbidden();
        $this->actingAs(User::findOrFail($manager))->postJson($deleteUrl, ['version' => $version])->assertForbidden();
        foreach ([
            ['EXEC dbo.sp_Crm_GetCommercialBrands ?,?', [$supplier, $this->permissionlessUser()]],
            ['DECLARE @v binary(8)=CONVERT(binary(8),?,1); EXEC dbo.sp_Crm_SaveCommercialBrand ?,?,?,?,@v,0,N\'[]\',0', [$version, $supplier, $brand, 'SUPPLIER', $viewer]],
            ['DECLARE @v binary(8)=CONVERT(binary(8),?,1); EXEC dbo.sp_Crm_DeleteCommercialBrand ?,?,?,@v', [$version, $supplier, $id, $manager]],
        ] as [$statement, $bindings]) {
            try {
                DB::select($statement, $bindings);
                $this->fail('A SQL operation bypassed CRM permissions.');
            } catch (\Illuminate\Database\QueryException $error) {
                $this->assertSame(51031, (int) $error->errorInfo[1]);
            }
        }
        $edited = $this->postJson($url, array_replace($input, ['areas' => [['provinceId' => (int) $area->ProvinceID, 'countyId' => null]], 'version' => $version]))->assertOk()->json('version');
        $disabled = $this->postJson($url, $status + ['active' => false, 'version' => $edited])->assertOk()->json('version');
        $link = $this->getJson($url)->assertOk()->json('items.0');
        $this->assertFalse((bool) $link['IsActive']);
        $this->assertTrue((bool) $link['DirectSalesEnabled']);
        $this->assertEquals([['provinceId' => (int) $area->ProvinceID, 'countyId' => null]], json_decode($link['SalesAreas'], true));
        $this->postJson($url, $status + ['active' => true, 'version' => $edited])->assertConflict();
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Crm_TogglePartyBrandActive ?,?', [$id, $manager])->Success);
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Crm_SavePartyBrand ?,?,?', [$supplier, $brand, $manager])->Success);
        $this->assertSame(0, (int) DB::selectOne('EXEC dbo.sp_Crm_SyncPartyBrands ?,?,?', [$supplier, (string) $brand, $manager])->Success);
        $this->assertSame('0', (string) DB::scalar('SELECT IsActive FROM dbo.CrmPartyBrands WHERE PartyBrandID=?', [$id]));
        $enabled = $this->postJson($url, $status + ['active' => true, 'version' => $disabled])->assertOk()->json('version');
        $this->getJson($url)->assertOk()->assertJsonPath('items.0.IsActive', '1');
        $this->actingAs(User::findOrFail($deleter))->postJson($deleteUrl, ['version' => $disabled])->assertConflict();
        $this->postJson($deleteUrl, ['version' => $enabled])->assertOk();
        $this->getJson($url)->assertOk()->assertJsonCount(0, 'items');
        $this->assertSame('0', (string) DB::scalar('SELECT COUNT(*) FROM dbo.CrmPartyBrandSalesAreas WHERE PartyBrandID=?', [$id]));
        $this->assertSame('1', (string) DB::scalar('SELECT COUNT(*) FROM dbo.CrmBrands WHERE BrandID=?', [$brand]));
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
