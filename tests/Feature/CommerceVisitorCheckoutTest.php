<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\Push\Contracts\PushTransport;
use App\Services\Push\PushDispatcher;
use App\Services\Push\PushStore;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\Feature\Push\FakePushTransport;
use Tests\TestCase;

final class CommerceVisitorCheckoutTest extends TestCase
{
    use CreatesPermissionlessUser;
    use DatabaseTransactions;

    public function test_customer_picker_limits_initial_rows_but_searches_the_entire_authorized_scope(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'P253 '.bin2hex(random_bytes(5));
        $party = fn ($role, $name) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$name, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $seller = $party('SUPPLIER', 'seller');
        $customers = [];
        for ($i = 1; $i <= 8; $i++) {
            $customers[] = $party('CUSTOMER', 'customer '.$i . ($i === 8 ? ' یکان' : ''));
        }
        $outside = $party('CUSTOMER', 'customer 9');
        $place = DB::selectOne('SELECT TOP(1) p.ProvinceID,co.CountyID,c.CityID FROM dbo.CrmProvinces p JOIN dbo.CrmCounties co ON co.ProvinceID=p.ProvinceID AND co.IsActive=1 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1 WHERE p.IsActive=1 ORDER BY p.ProvinceID,co.CountyID,c.CityID');
        $addressTitle = (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1');
        foreach ([...$customers, $outside] as $customer) {
            $this->postJson('/crm/addresses', [
                'partyId' => $customer, 'addressTitleId' => $addressTitle, 'provinceId' => (int) $place->ProvinceID,
                'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => $tag,
            ])->assertOk();
        }
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.' brand'])->assertOk()->json('brandId');
        $this->postJson("/crm/parties/{$seller}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]],
        ])->assertOk();
        $person = (int) $this->postJson('/crm/persons', [
            'titleId' => (int) DB::scalar('SELECT MIN(TitleID) FROM dbo.CrmTitles WHERE IsActive=1'),
            'firstName' => 'Marketer', 'lastName' => $tag,
        ])->assertOk()->json('personId');
        $relation = (int) $this->postJson('/crm/relations', ['partyId' => $seller, 'personId' => $person, 'roleIds' => []])->assertOk()->json('relationId');
        $roles = array_map('intval', array_column(DB::select("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='MARKETER'"), 'ContactRoleID'));
        $username = 'p253-'.bin2hex(random_bytes(6));
        $password = bin2hex(random_bytes(16));
        $account = $this->postJson("/crm/relations/{$relation}/commercial-account", [
            'active' => true, 'allBrands' => true, 'roleIds' => $roles, 'partyBrandIds' => [],
            'username' => $username, 'password' => $password,
            'customerRule' => ['mode' => 'SELECTED', 'brands' => [], 'customers' => $customers],
        ])->assertOk()->json();
        $actor = (int) $account['account']['UserID'];

        // The default is the legacy 50-row limit, so compare it to the new five-row path on identical data.
        $measure = function (?int $size) use ($actor) {
            $times = [];
            for ($i = 0; $i < 10; $i++) {
                $start = hrtime(true);
                $rows = $size === null
                    ? DB::select('EXEC dbo.sp_GetVisitorAuthorizedCustomers ?,?,?', [$actor, null, null])
                    : DB::select('EXEC dbo.sp_GetVisitorAuthorizedCustomers ?,?,?,NULL,?', [$actor, null, null, $size]);
                $times[] = (hrtime(true) - $start) / 1e6;
            }
            sort($times);
            return [$rows, round(($times[4] + $times[5]) / 2, 2), strlen(json_encode($rows, JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR))];
        };
        [$legacy, $legacyMs, $legacyBytes] = $measure(null);
        [$initial, $initialMs, $initialBytes] = $measure(5);
        $this->assertSame($customers, array_map('intval', array_column($legacy, 'PartyID')));
        $this->assertSame(array_slice($customers, 0, 5), array_map('intval', array_column($initial, 'PartyID')));
        fwrite(STDOUT, "\nP253 legacy: ".count($legacy)." rows, {$legacyBytes} bytes, {$legacyMs} ms median; initial: ".count($initial)." rows, {$initialBytes} bytes, {$initialMs} ms median\n");

        auth()->logout();
        $this->post('/visitor/login', ['UserName' => $username, 'Password' => $password])->assertRedirect('/visitor/app');
        $first = $this->getJson('/visitor/customers')->assertOk()->assertJsonCount(5)->json();
        $this->assertSame(array_slice($customers, 0, 5), array_map('intval', array_column($first, 'PartyID')));
        $match = $this->getJson('/visitor/customers?'.http_build_query(['search' => $tag.' customer 8']))
            ->assertOk()->assertJsonCount(1)->json('0.PartyID');
        $this->assertSame($customers[7], (int) $match);
        $normalized = $this->getJson('/visitor/customers?'.http_build_query(['search' => 'يكان']))->assertOk()
            ->assertJsonCount(1)->json('0.PartyID');
        $this->assertSame($customers[7], (int) $normalized);
        $this->getJson('/visitor/customers?'.http_build_query(['search' => (string) $outside]))->assertOk()->assertExactJson([]);
        $this->getJson('/visitor/customers?'.http_build_query(['search' => '   ']))->assertOk()->assertExactJson($first);
        $this->getJson('/visitor/customers?'.http_build_query(['search' => $tag]))->assertOk()->assertJsonCount(8);
    }

    public function test_mixed_commercial_relationships_preserve_supplier_identity_and_category_scope(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $tag = 'P251 '.bin2hex(random_bytes(5));
        $party = fn ($role, $name) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$name, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $seller = $party('SUPPLIER', 'mixed seller');
        $suppliers = [$seller, $party('SUPPLIER', 'other supplier'), $party('SALES_AGENT', 'reverse mixed supplier')];
        $customer = $party('CUSTOMER', 'customer');
        $outside = $party('CUSTOMER', 'outside');
        $place = DB::selectOne('SELECT TOP(1) p.ProvinceID,co.CountyID,c.CityID FROM dbo.CrmProvinces p JOIN dbo.CrmCounties co ON co.ProvinceID=p.ProvinceID AND co.IsActive=1 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1 WHERE p.IsActive=1 ORDER BY p.ProvinceID,co.CountyID,c.CityID');
        $areas = [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]];
        $this->postJson('/crm/addresses', ['partyId' => $customer, 'addressTitleId' => (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1'),
            'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => $tag])->assertOk();
        $categories = array_map(fn ($name) => (int) $this->postJson('/crm/product-categories', ['displayName' => $tag.' '.$name])->assertOk()->json('productCategoryId'), ['own category', 'represented category']);
        $brands = $products = $links = [];
        foreach ($suppliers as $index => $supplier) {
            $brands[] = $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.' brand '.$index])->assertOk()->json('brandId');
            $ownerLink = $this->postJson("/crm/parties/{$supplier}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true, 'areas' => $areas])->assertOk()->json();
            if ($index > 0) {
                $conflict = $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'areas' => $areas])->assertConflict();
                $this->assertStringContainsString($tag.' '.($index === 1 ? 'other supplier' : 'reverse mixed supplier'), $conflict->json('message'));
                $links[] = $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SALES_AGENT', 'areas' => $areas])->assertOk()->json();
            } else {
                $links[] = $ownerLink;
            }
            $category = $categories[$index === 0 ? 0 : 1];
            $this->postJson('/crm/party-brand-categories', ['partyId' => $supplier, 'brandId' => $brand, 'productCategoryId' => $category])->assertOk();
            $products[] = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,?,1,2', [$supplier, $tag.'-'.$index, $tag.' item '.$index, $ownerLink['partyBrandId'], $category])->ProductID;
        }
        $this->assertSame('SUPPLIER', DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$seller]));
        $this->assertSame('SALES_AGENT', DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$suppliers[2]]));
        $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brands[0], 'relationship' => 'SALES_AGENT', 'version' => $links[0]['version']])->assertConflict();
        $this->postJson("/crm/parties/{$customer}/commercial-brands", ['brandId' => $brands[1], 'relationship' => 'SALES_AGENT'])->assertUnprocessable();
        $this->postJson("/crm/parties/{$seller}/agent-category-policy", ['categories' => [$categories[1]], 'version' => null])->assertOk();
        $unit = (int) collect(DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$products[0]])[1])->firstWhere('Position', 0)->PackagingTypeID;
        $price = $this->postJson('/commerce/pricing', ['effectiveFrom' => now('Asia/Tehran')->toDateString(), 'description' => $tag,
            'items' => array_map(fn ($id) => ['productId' => $id, 'priceType' => 'SALE_BASE', 'amount' => '100'], $products)])->assertOk()->json('document');
        foreach (['SUBMIT','APPROVE'] as $action) {
            $price = $this->postJson('/commerce/pricing/'.$price['DocumentID'].'/status', ['action' => $action, 'revision' => $price['Revision']])->assertOk()->json('document');
        }
        foreach ($products as $index => $product) {
            $this->approveOffers($tag.' offer '.$index, $product, $unit, $brands[$index], $index === 1 ? [(int) $place->ProvinceID] : []);
        }
        $person = (int) $this->postJson('/crm/persons', ['titleId' => (int) DB::scalar('SELECT MIN(TitleID) FROM dbo.CrmTitles WHERE IsActive=1'), 'firstName' => 'Marketer', 'lastName' => $tag])->assertOk()->json('personId');
        $relation = (int) $this->postJson('/crm/relations', ['partyId' => $seller, 'personId' => $person, 'roleIds' => []])->assertOk()->json('relationId');
        $roles = array_map('intval', array_column(DB::select("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code IN ('MARKETER','PURCHASE_OPERATOR')"), 'ContactRoleID'));
        $username = 'p251-'.bin2hex(random_bytes(6));
        $password = bin2hex(random_bytes(16));
        $account = $this->postJson("/crm/relations/{$relation}/commercial-account", ['active' => true, 'allBrands' => true, 'roleIds' => $roles, 'partyBrandIds' => [],
            'username' => $username, 'password' => $password, 'customerRule' => ['mode' => 'SELECTED', 'brands' => [], 'customers' => [$customer]]])->assertOk()->json();
        $actor = (int) $account['account']['UserID'];
        $this->assertCount(3, $account['brands']);
        $this->assertEqualsCanonicalizing($products, array_map('intval', array_column(DB::select('SELECT ProductID FROM dbo.fn_CrmCommercialSalesProducts(?)', [$actor]), 'ProductID')));
        $this->assertEqualsCanonicalizing(array_slice($brands, 1), array_map('intval', array_column(DB::select('SELECT BrandID FROM dbo.fn_VisitorPurchaseBrands(?)', [$actor]), 'BrandID')));
        $accessUrl = "/crm/relations/{$relation}/commercial-access";
        $accessSettings = ['active' => true, 'allBrands' => true, 'roleIds' => $roles, 'partyBrandIds' => []];
        $version = $account['settings']['AccessVersion'];
        $onlyOwn = $this->postJson($accessUrl, $accessSettings + ['categoryIds' => [$categories[0]], 'version' => $version])->assertOk()->json('version');
        $this->assertSame([$products[0]], array_map('intval', array_column(DB::select('SELECT ProductID FROM dbo.fn_CrmCommercialSalesProducts(?)', [$actor]), 'ProductID')));
        $this->postJson($accessUrl, $accessSettings + ['categoryIds' => $categories, 'version' => $onlyOwn])->assertOk();
        $this->assertCount(3, DB::select('SELECT ProductID FROM dbo.fn_CrmCommercialSalesProducts(?)', [$actor]));
        auth()->logout();
        $this->post('/visitor/login', ['UserName' => $username, 'Password' => $password])->assertRedirect('/visitor/app');
        $this->getJson('/visitor/catalog?'.http_build_query(['party' => $customer, 'search' => $tag]))->assertOk()->assertJsonPath('total', 3);
        $this->getJson('/visitor/catalog?'.http_build_query(['party' => $outside, 'search' => $tag]))->assertForbidden();
        $items = array_map(fn ($product) => ['productId' => $product, 'unitId' => $unit, 'quantity' => 3], $products);
        $input = ['party' => $customer, 'payment' => 'CASH', 'items' => $items];
        $quote = $this->postJson('/visitor/calculate', $input)->assertOk()->assertJsonCount(3, 'orders')->json();
        $this->assertSame(900, array_sum(array_column(array_column($quote['orders'], 'summary'), 'GrossRial')));
        $this->assertSame(30, array_sum(array_column(array_column($quote['orders'], 'summary'), 'LineDiscountRial')));
        $this->assertSame(870, array_sum(array_column(array_column($quote['orders'], 'summary'), 'PayableRial')));
        $this->assertSame(3, array_sum(array_map(fn ($group) => count($group['awards']), $quote['orders'])));
        $request = $input + ['quote' => $quote['quote'], 'requestId' => $quote['requestId']];
        $receipt = $this->postJson('/visitor/confirm', $request)->assertOk()->assertJsonCount(1, 'orders')->json('orders.0');
        $this->postJson('/visitor/confirm', $request)->assertOk()->assertJsonPath('orders.0.OrderID', $receipt['OrderID']);
        $order = DB::selectOne('SELECT OperationalSellerPartyID,PricingSnapshot FROM dbo.CommerceOrders WHERE OrderID=?', [$receipt['OrderID']]);
        $this->assertSame($seller, (int) $order->OperationalSellerPartyID);
        $segments = json_decode($order->PricingSnapshot, true, flags: JSON_THROW_ON_ERROR)['segments'];
        $this->assertEqualsCanonicalizing($suppliers, array_map('intval', array_column(array_column($segments, 'group'), 'SupplierPartyID')));
        $this->getJson('/visitor/orders?'.http_build_query(['page'=>1,'orderIds'=>[$receipt['OrderID']]]))->assertOk()->assertJsonPath('total', 1)->assertJsonCount(3,'orders.0.details.segments');

        $purchaseInput = ['operation' => 'purchase', 'party' => $seller, 'brand' => $brands[1], 'payment' => 'CASH', 'items' => [$items[1]]];
        $ineligible = $this->postJson('/visitor/calculate', $purchaseInput + ['provinceId' => (int) $place->ProvinceID])->assertOk()->json('orders.0');
        $this->assertSame(300, (int) $ineligible['summary']['PayableRial']);
        $this->assertSame(0, (int) $ineligible['summary']['LineDiscountRial']);
        $this->assertEmpty($ineligible['awards']);
        $this->actingAs($admin)->postJson('/crm/addresses', [
            'partyId' => $seller, 'addressTitleId' => (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1'),
            'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => $tag,
        ])->assertOk();
        $purchase = $this->actingAs(User::findOrFail($actor))->postJson('/visitor/calculate', $purchaseInput)->assertOk()->json();
        $this->assertSame($seller, (int) $purchase['orders'][0]['group']['CustomerPartyID']);
        $this->assertSame(290, (int) $purchase['orders'][0]['summary']['PayableRial']);
        $this->assertSame(10, (int) $purchase['orders'][0]['summary']['LineDiscountRial']);
        $this->assertSame(1, (int) $purchase['orders'][0]['awards'][0]['GiftQuantity']);
        $purchaseId = $this->postJson('/visitor/confirm', $purchaseInput + ['requestId' => $purchase['requestId'], 'quote' => $purchase['quote']])
            ->assertOk()->json('orders.0.OrderID');
        $this->assertSame(290, (int) DB::scalar('SELECT PayableRial FROM dbo.CommerceOrders WHERE OrderID=?', [$purchaseId]));
        $this->assertSame(1, (int) DB::scalar("SELECT SUM(Quantity) FROM dbo.CommerceOrderLines WHERE OrderID=? AND LineKind='GIFT'", [$purchaseId]));
        $this->actingAs($admin);
        $this->get('/commerce/received-orders?'.http_build_query(['orderIds'=>[$receipt['OrderID']], 'agents'=>[$seller]]))->assertOk()->assertInertia(fn ($page) => $page->where('total',1));
        // Changing the company default must keep the original three relationship rows and effective seller scope.
        $this->postJson('/crm/parties', ['partyId' => $seller, 'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' mixed seller', 'commercialRole' => 'SALES_AGENT', 'expectedCommercialRole' => 'SUPPLIER'])->assertOk();
        $this->assertEqualsCanonicalizing(['SUPPLIER','SALES_AGENT','SALES_AGENT'], array_column(DB::select('SELECT CommercialRelationship FROM dbo.CrmPartyBrands WHERE PartyID=?', [$seller]), 'CommercialRelationship'));
        $this->assertCount(3, DB::select('SELECT ProductID FROM dbo.fn_CrmCommercialSalesProducts(?)', [$actor]));
        foreach (['CUSTOMER', null] as $incompatibleRole) {
            $this->postJson('/crm/parties', ['partyId' => $seller, 'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' mixed seller', 'commercialRole' => $incompatibleRole, 'expectedCommercialRole' => 'SALES_AGENT'])->assertUnprocessable();
        }
        $this->assertSame('SALES_AGENT', DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$seller]));
        $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brands[0], 'relationship' => 'SUPPLIER', 'active' => false, 'version' => $links[0]['version']])->assertOk();
        $this->assertCount(2, DB::select('SELECT ProductID FROM dbo.fn_CrmCommercialSalesProducts(?)', [$actor]));
        $this->actingAs(User::findOrFail($actor));
        $this->postJson('/visitor/calculate', $input)->assertUnprocessable();
    }

    public function test_customer_purchase_restrictions_are_independent_and_rechecked_for_all_order_takers(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $tag = 'Purchase policy '.bin2hex(random_bytes(5));
        $party = fn ($role) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$role, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $customer = $party('CUSTOMER');
        $supplier = $party('SUPPLIER');
        $place = DB::selectOne('SELECT TOP(1) p.ProvinceID,co.CountyID,c.CityID FROM dbo.CrmProvinces p JOIN dbo.CrmCounties co ON co.ProvinceID=p.ProvinceID AND co.IsActive=1 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1 WHERE p.IsActive=1 ORDER BY p.ProvinceID,co.CountyID,c.CityID');
        $this->postJson('/crm/addresses', [
            'partyId' => $customer, 'addressTitleId' => (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1'),
            'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => $tag,
        ])->assertOk();
        $marketUrl = "/crm/parties/{$customer}/customer-market";
        $policyUrl = "/crm/parties/{$customer}/purchase-policy";
        $this->getJson($policyUrl)->assertOk()->assertJsonPath('restrictBrands', false)->assertJsonPath('restrictCategories', false);
        $category = fn ($name, $parent = null) => (int) $this->postJson('/crm/product-categories', [
            'displayName' => $tag.' '.$name, 'parentCategoryId' => $parent,
        ])->assertOk()->json('productCategoryId');
        $parent = $category('parent');
        $categories = [$category('child', $parent), $category('other')];
        $brands = $products = [];
        foreach ([0, 1] as $i) {
            $brands[] = $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.' brand '.$i])->assertOk()->json('brandId');
            $link = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
                'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]],
            ])->assertOk()->json('partyBrandId');
            foreach ($categories as $j => $cat) {
                $this->postJson('/crm/party-brand-categories', ['partyId' => $supplier, 'brandId' => $brand, 'productCategoryId' => $cat])->assertOk();
                $products[] = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,?,1,2', [$supplier, $tag."-{$i}{$j}", $tag." {$i}{$j}", $link, $cat])->ProductID;
            }
        }
        [, $levels] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$products[0]]);
        $unit = (int) collect($levels)->firstWhere('Position', 0)->PackagingTypeID;
        foreach ($products as $product) {
            DB::selectOne('EXEC dbo.sp_SetCommerceProductShopVisibility ?,1,1,0,1,2', [$product]);
        }
        $price = $this->postJson('/commerce/pricing', [
            'effectiveFrom' => now('Asia/Tehran')->subDay()->toDateString(), 'description' => $tag,
            'items' => array_map(fn ($id) => ['productId' => $id, 'priceType' => 'SALE_BASE', 'amount' => '100'], $products),
        ])->assertOk()->json('document');
        foreach (['SUBMIT','APPROVE'] as $action) {
            $price = $this->postJson('/commerce/pricing/'.$price['DocumentID'].'/status', ['action' => $action, 'revision' => $price['Revision']])->assertOk()->json('document');
        }
        $this->postJson($marketUrl, ['brands' => [], 'categories' => $categories, 'expectedBrands' => [], 'expectedCategories' => []])->assertOk();
        $this->getJson($marketUrl)->assertOk()->assertJsonPath('brands', [])->assertJsonPath('categories', $categories);
        $this->postJson($marketUrl, ['brands' => $brands, 'categories' => [], 'expectedBrands' => [], 'expectedCategories' => $categories])->assertOk();
        $this->getJson($marketUrl)->assertOk()->assertJsonPath('brands', $brands)->assertJsonPath('categories', []);
        $this->postJson($marketUrl, ['brands' => $brands, 'categories' => [$categories[1]], 'expectedBrands' => $brands, 'expectedCategories' => []])->assertOk();
        $this->getJson($marketUrl)->assertOk()->assertJsonPath('brands', $brands)->assertJsonPath('categories', [$categories[1]]);
        $this->getJson($policyUrl)->assertOk()->assertJsonPath('restrictBrands', false)->assertJsonPath('restrictCategories', false);

        $direct = $this->permissionlessUser();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$direct, $customer]);
        $title = (int) DB::scalar('SELECT MIN(TitleID) FROM dbo.CrmTitles WHERE IsActive=1');
        $actors = [['id' => $direct, 'operator' => false, 'role' => 'direct']];
        foreach (['buyer', 'MARKETER', 'SALES_OPERATOR'] as $role) {
            $isBuyer = $role === 'buyer';
            $person = (int) $this->postJson('/crm/persons', ['titleId' => $title, 'firstName' => $role, 'lastName' => $tag])->assertOk()->json('personId');
            $relation = (int) $this->postJson('/crm/relations', ['partyId' => $isBuyer ? $customer : $supplier, 'personId' => $person, 'roleIds' => []])->assertOk()->json('relationId');
            $roleIds = $isBuyer ? [] : [(int) DB::scalar('SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code=?', [$role])];
            $account = $this->postJson("/crm/relations/{$relation}/commercial-account", [
                'active' => true, 'allBrands' => true, 'roleIds' => $roleIds, 'partyBrandIds' => [],
                'username' => 'purchase-policy-'.bin2hex(random_bytes(6)), 'password' => bin2hex(random_bytes(16)),
            ])->assertOk()->json('account');
            if (! $isBuyer) {
                $this->postJson("/crm/parties/{$supplier}/people/{$person}/order-customers/rules", [
                    'action' => 'SAVE', 'mode' => 'SELECTED', 'active' => true, 'brands' => [], 'customers' => [$customer],
                ])->assertOk();
            }
            $actors[] = ['id' => (int) $account['UserID'], 'operator' => ! $isBuyer, 'role' => $role];
        }
        $assertCatalog = function (array $expected) use ($actors, $customer, $tag): void {
            foreach ($actors as $actor) {
                $this->actingAs(User::findOrFail($actor['id']));
                $query = ['search' => $tag] + ($actor['operator'] ? ['party' => $customer] : []);
                $response = $this->getJson('/visitor/catalog?'.http_build_query($query));
                $this->assertSame(200, $response->status(), $actor['role'].': '.$response->json('message'));
                $items = $response->assertJsonPath('total', count($expected))->json('items');
                $this->assertEqualsCanonicalizing($expected, array_column($items, 'ProductID'));
                if ($actor['operator']) {
                    $this->getJson('/visitor/home-catalog')->assertForbidden();
                } else {
                    $this->assertHomeCatalogEquivalent();
                }
            }
        };
        $assertCatalog($products);
        $this->actingAs(User::findOrFail($direct));
        $orderInput = ['payment' => 'CASH', 'requestId' => (string) Str::uuid(), 'items' => [['productId' => $products[1], 'unitId' => $unit, 'quantity' => 1]]];
        $oldQuote = $this->postJson('/visitor/calculate', $orderInput)->assertOk()->json();
        $oldReceipt = $this->postJson('/visitor/confirm', $orderInput + ['quote' => $oldQuote['quote']])->assertOk()->json('orders.0.OrderID');
        $newInput = array_replace($orderInput, ['requestId' => (string) Str::uuid()]);
        $pendingQuote = $this->postJson('/visitor/calculate', $newInput)->assertOk()->json();
        $setPolicy = function (bool $restrictBrands, bool $restrictCategories, array $allowedBrands, array $allowedCategories) use ($admin, $policyUrl): void {
            $this->actingAs($admin);
            $version = $this->getJson($policyUrl)->assertOk()->json('version');
            $this->postJson($policyUrl, ['restrictBrands' => $restrictBrands, 'restrictCategories' => $restrictCategories,
                'brands' => $allowedBrands, 'categories' => $allowedCategories, 'version' => $version])->assertOk();
        };
        $setPolicy(true, false, [$brands[0]], []);
        $assertCatalog([$products[0], $products[1]]);
        $this->actingAs($admin);
        // Keep only the prohibited brand in CRM. The allowed brand must remain orderable even without analytical association.
        $this->postJson($marketUrl, ['brands' => [$brands[1]], 'categories' => [$categories[1]], 'expectedBrands' => $brands, 'expectedCategories' => [$categories[1]]])->assertOk();
        $this->getJson($marketUrl)->assertOk()->assertJsonPath('brands', [$brands[1]]);
        $assertCatalog([$products[0], $products[1]]);
        $this->actingAs($admin);
        $this->postJson($marketUrl, ['brands' => $brands, 'categories' => [$categories[1]], 'expectedBrands' => [$brands[1]], 'expectedCategories' => [$categories[1]]])->assertOk();
        $setPolicy(false, true, [], [$parent]);
        $assertCatalog([$products[0], $products[2]]);
        $setPolicy(true, true, [$brands[0]], [$parent]);
        $assertCatalog([$products[0]]);
        $this->actingAs(User::findOrFail($direct));
        $this->getJson('/visitor/home-catalog')->assertOk()
            ->assertJsonPath('initial.total', 1)->assertJsonPath('featured.total', 1)->assertJsonPath('recent.total', 1)
            ->assertJsonPath('featured.items.0.ProductID', $products[0]);
        foreach ($actors as $actor) {
            $this->actingAs(User::findOrFail($actor['id']));
            $input = ['payment' => 'CASH', 'items' => [['productId' => $products[1], 'unitId' => $unit, 'quantity' => 1]]]
                + ($actor['operator'] ? ['party' => $customer, 'brand' => $brands[0]] : []);
            $this->postJson('/visitor/calculate', $input)->assertForbidden();
            $allowed = array_replace($input, ['items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]], 'PreviewDocumentID' => 1]);
            $this->postJson('/visitor/calculate', $allowed)->assertUnprocessable()->assertJsonValidationErrors('PreviewDocumentID');
            $this->get('/commerce/order-simulator')->assertForbidden();
        }
        $this->actingAs(User::findOrFail($direct));
        $this->postJson('/visitor/confirm', $newInput + ['quote' => $pendingQuote['quote']])->assertForbidden();
        $this->getJson('/visitor/orders')->assertOk()->assertJsonPath('0.OrderID', $oldReceipt);
        $requestId = (string) Str::uuid();
        try {
            DB::selectResultSets("EXEC dbo.sp_SaveCommerceCheckout ?,?,?,'SHOP',?,'CASH',NULL,?", [$direct, $requestId, hash('sha256', $requestId), $customer, json_encode($pendingQuote['orders'], JSON_THROW_ON_ERROR)]);
            $this->fail('Final SQL persistence accepted a prohibited product.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(51335, (int) $error->errorInfo[1]);
        }
        $this->assertEmpty(DB::select('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$direct, $requestId]));
        $this->getJson('/visitor/products/'.$products[1].'/offers')->assertNotFound();
        $this->getJson($policyUrl)->assertForbidden();
        $this->postJson($policyUrl, [])->assertForbidden();
        $this->actingAs($admin);
        $this->approveOffers($tag, $products[0], $unit, $brands[0]);
        $type = (int) $this->postJson('/crm/classification/party-types', ['displayName' => $tag.' special price'])->assertOk()->json('partyTypeId');
        $this->postJson('/crm/classifications', ['partyId' => $customer, 'partyTypeId' => $type])->assertOk();
        $savedPack = DB::selectOne('EXEC dbo.sp_SavePackagingType NULL,?,NULL,1,2', [$tag.' home pack']);
        $this->assertSame(1, (int) $savedPack->Success);
        $pack = (int) collect(DB::select('EXEC dbo.sp_GetPackagingTypes'))->firstWhere('Name', $tag.' home pack')->PackagingTypeID;
        DB::statement('EXEC dbo.sp_SavePackagingTemplate NULL,?,1,?,2', [
            $tag.' home pack', json_encode([['packagingTypeId' => $pack, 'factor' => 3]], JSON_THROW_ON_ERROR),
        ]);
        $template = (int) DB::scalar('SELECT TemplateID FROM dbo.PackagingTemplates WHERE Name=?', [$tag.' home pack']);
        DB::statement('EXEC dbo.sp_SetCommerceProductPackaging ?,?,1,?,2', [$products[0], $template, '[0,1]']);
        $this->actingAs(User::findOrFail($direct));
        $staleInput = ['payment' => 'CASH', 'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]]];
        $staleQuote = $this->postJson('/visitor/calculate', $staleInput)->assertOk()->json();
        $this->actingAs($admin);
        $replacement = $this->postJson('/commerce/pricing', [
            'effectiveFrom' => now('Asia/Tehran')->toDateString(), 'description' => $tag.' revised',
            'items' => [
                ['productId' => $products[0], 'priceType' => 'SALE_BASE', 'amount' => '250'],
                ['productId' => $products[0], 'priceType' => 'SALE_CONDITIONAL', 'amount' => '175', 'ruleType' => 'CUSTOMER', 'customerTypes' => [$type]],
                ['productId' => $products[0], 'priceType' => 'SALE_CONDITIONAL', 'amount' => '150', 'ruleType' => 'QUANTITY', 'quantityOperator' => 'GTE', 'minQuantity' => '3'],
                ['productId' => $products[0], 'priceType' => 'SALE_CONDITIONAL', 'amount' => '125', 'ruleType' => 'COMBINED', 'quantityOperator' => 'GT', 'minQuantity' => '3', 'customerTypes' => [$type]],
            ],
        ])->assertOk()->json('document');
        foreach (['SUBMIT', 'APPROVE'] as $action) {
            $replacement = $this->postJson('/commerce/pricing/'.$replacement['DocumentID'].'/status', [
                'action' => $action, 'revision' => $replacement['Revision'],
            ])->assertOk()->json('document');
        }
        $this->actingAs(User::findOrFail($direct));
        $this->postJson('/visitor/confirm', $staleInput + ['requestId' => $staleQuote['requestId'], 'quote' => $staleQuote['quote']])->assertConflict();
        $this->assertEmpty(DB::select('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$direct, $staleQuote['requestId']]));
        $home = $this->assertHomeCatalogEquivalent();
        $this->assertSame('250', $home['initial']['items'][0]['BaseSaleAmount']);
        $this->assertTrue($home['featured']['items'][0]['HasGift']);
        $this->assertTrue($home['featured']['items'][0]['HasDiscount']);
        $this->assertArrayNotHasKey('HasGift', $home['recent']['items'][0]);
        $this->assertContains($pack, array_column($home['initial']['items'][0]['units'], 'PackagingTypeID'));
        $quote = $this->postJson('/visitor/calculate', [
            'payment' => 'CASH', 'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]],
        ])->assertOk();
        $this->assertSame(175, (int) $quote->json('orders.0.summary.GrossRial'));
        foreach ([[$unit, 3, 0, 'QUANTITY', 450], [$pack, 1, 1, 'COMBINED', 500]] as [$packaging, $quantity, $extra, $reason, $gross]) {
            $basket = [['productId' => $products[0], 'unitId' => $packaging, 'quantity' => $quantity]];
            if ($extra) {
                $basket[] = ['productId' => $products[0], 'unitId' => $unit, 'quantity' => $extra];
            }
            $payload = json_encode($basket, JSON_THROW_ON_ERROR);
            [$legacyPrice, $legacyUnits] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?,?,?', [
                $direct, $products[0], null, null, null, $customer, $payload, 'SHOP',
            ]);
            [$batchPrice, $batchUnits] = DB::selectResultSets('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?,?,?,?,?', [
                $direct, null, null, null, null, $customer, $payload, 'SHOP', 1, $brands[0],
            ]);
            $this->assertSame($products[0], (int) $batchPrice[0]->ProductID);
            unset($batchPrice[0]->ProductID);
            foreach ($batchUnits as $row) {
                unset($row->ProductID);
            }
            $this->assertEquals($legacyPrice, $batchPrice);
            $this->assertEquals($legacyUnits, $batchUnits);
            $priced = $this->postJson('/visitor/calculate', ['payment' => 'CASH', 'items' => $basket])->assertOk()
                ->assertJsonPath('orders.0.lines.0.Price.PriceReason', $reason);
            $this->assertSame($gross, (int) $priced->json('orders.0.summary.GrossRial'));
        }
        $policyInput = ['payment' => 'CASH', 'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 3]]];
        foreach (['gifts' => 'CommerceGiftDocuments', 'discounts' => 'CommerceDiscountDocuments'] as $path => $table) {
            $oldPolicyQuote = $this->postJson('/visitor/calculate', $policyInput)->assertOk()->json();
            $document = (int) DB::scalar("SELECT DocumentID FROM dbo.{$table} WHERE Description=?", [$tag]);
            $this->assertGreaterThan(0, $document);
            $ruleTable = $path === 'gifts' ? 'CommerceGiftRules' : 'CommerceDiscountRules';
            $rule = (int) DB::scalar("SELECT RuleID FROM dbo.{$ruleTable} WHERE DocumentID=?", [$document]);
            $this->assertContains($rule, array_map('intval', array_column(
                $this->getJson('/visitor/products/'.$products[0].'/offers')->assertOk()->json($path), 'RuleID'
            )));
            $this->actingAs($admin);
            $this->postJson('/commerce/'.$path.'/documents/'.$document.'/status', ['status' => 'CANCELLED'])->assertOk();
            $this->actingAs(User::findOrFail($direct));
            $this->postJson('/visitor/confirm', $policyInput + [
                'requestId' => $oldPolicyQuote['requestId'], 'quote' => $oldPolicyQuote['quote'],
            ])->assertConflict();
            $this->assertEmpty(DB::select('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$direct, $oldPolicyQuote['requestId']]));
            $this->assertNotContains($rule, array_map('intval', array_column(
                $this->getJson('/visitor/products/'.$products[0].'/offers')->assertOk()->json($path), 'RuleID'
            )));
            $this->assertHomeCatalogEquivalent();
        }
        $productLink = (int) DB::scalar('SELECT PartyBrandID FROM dbo.CommerceProducts WHERE ProductID=?', [$products[0]]);
        $saveMinimum = fn ($minimum) => DB::selectOne('EXEC dbo.sp_SaveCommerceProduct ?,?,?,?,NULL,NULL,NULL,?,?,1,2,?,1', [
            $products[0], $supplier, $tag.'-00', $tag.' 00', $productLink, $categories[0], $minimum,
        ]);
        $saveMinimum(4);
        $this->postJson('/visitor/calculate', $policyInput)->assertUnprocessable();
        $this->postJson('/visitor/calculate', ['payment' => 'CASH', 'items' => [
            ['productId' => $products[0], 'unitId' => $pack, 'quantity' => 1],
            ['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1],
        ]])->assertOk()->assertJsonPath('orders.0.complete', true);
        $saveMinimum(null);
        $maxQuantity = $this->postJson('/visitor/calculate', ['payment' => 'CASH', 'items' => [[
            'productId' => $products[0], 'unitId' => $unit, 'quantity' => 2147483647,
        ]]])->assertOk();
        $this->assertSame(125 * 2147483647, (int) $maxQuantity->json('orders.0.summary.GrossRial'));
        $this->postJson('/visitor/calculate', ['payment' => 'CASH', 'items' => [[
            'productId' => $products[0], 'unitId' => $unit, 'quantity' => 2147483648,
        ]]])->assertUnprocessable();
        DB::selectOne('EXEC dbo.sp_SetCommerceProductShopVisibility ?,0,0,1,1,2', [$products[0]]);
        $emptySections = $this->assertHomeCatalogEquivalent();
        $this->assertSame(['items' => [], 'total' => 0], $emptySections['featured']);
        $this->assertSame(['items' => [], 'total' => 0], $emptySections['recent']);
        DB::selectOne('EXEC dbo.sp_SetCommerceProductShopVisibility ?,1,1,0,0,2', [$products[0]]);
        $this->actingAs($admin);
        $emptyBrand = (int) $this->postJson('/crm/brands', ['name' => $tag.' empty brand'])->assertOk()->json('brandId');
        $setPolicy(true, false, [$emptyBrand], []);
        $this->actingAs(User::findOrFail($direct));
        $empty = $this->assertHomeCatalogEquivalent();
        $this->assertSame(['items' => [], 'total' => 0], $empty['initial']);
        $this->assertSame(['items' => [], 'total' => 0], $empty['featured']);
        $this->assertSame(['items' => [], 'total' => 0], $empty['recent']);
        $this->actingAs($admin);
        $this->postJson($policyUrl, ['restrictBrands' => true, 'restrictCategories' => false, 'brands' => [], 'categories' => []])->assertUnprocessable();
        $setPolicy(false, false, [], []);
        $assertCatalog($products);
        $this->actingAs($admin);
        $this->getJson($marketUrl)->assertOk()->assertJsonPath('brands', $brands)->assertJsonPath('categories', [$categories[1]]);

        // Historical orders alone must not prevent a role change after active incompatible access is resolved.
        $historyName = $tag.' history-only';
        $historyCustomer = (int) $this->postJson('/crm/parties', ['partyNature' => 'INDIVIDUAL', 'officialName' => $historyName, 'commercialRole' => 'CUSTOMER'])->assertOk()->json('partyId');
        $historyUser = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$historyUser, $historyCustomer]);
        $this->actingAs(User::findOrFail($historyUser));
        $historyInput = ['payment' => 'CASH', 'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]]];
        $historyQuote = $this->postJson('/visitor/calculate', $historyInput)->assertOk()->json();
        $historyOrder = (int) $this->postJson('/visitor/confirm', $historyInput + ['requestId' => $historyQuote['requestId'], 'quote' => $historyQuote['quote']])->assertOk()->json('orders.0.OrderID');
        $before = DB::selectOne('SELECT * FROM dbo.CommerceOrders WHERE OrderID=?', [$historyOrder]);
        $this->actingAs($admin);
        $change = ['partyId' => $historyCustomer, 'partyNature' => 'INDIVIDUAL', 'officialName' => $historyName, 'commercialRole' => 'SUPPLIER', 'expectedCommercialRole' => 'CUSTOMER'];
        $this->postJson('/crm/parties', $change)->assertUnprocessable()->assertJsonPath('message', 'حساب مستقیم فعال این طرف‌حساب با نقش تجاری جدید سازگار نیست. ابتدا وضعیت دسترسی آن را تعیین تکلیف کنید.');
        DB::selectOne('EXEC dbo.sp_ToggleUserActive @UserID=?,@ModifyUser=2', [$historyUser]);
        $this->postJson('/crm/parties', $change)->assertOk();
        $this->assertEquals($before, DB::selectOne('SELECT * FROM dbo.CommerceOrders WHERE OrderID=?', [$historyOrder]));
        $this->assertSame($historyCustomer, (int) DB::scalar('SELECT CrmPartyID FROM dbo.Users WHERE UserID=?', [$historyUser]));
        $this->actingAs(User::findOrFail($historyUser));
        $this->getJson('/visitor/home-catalog')->assertUnauthorized();
    }

    private function assertHomeCatalogEquivalent(): array
    {
        $initial = $this->getJson('/visitor/catalog?size=2')->assertOk()->json();
        $featured = $this->getJson('/visitor/catalog?section=featured&preview=1')->assertOk()->json();
        $recent = $this->getJson('/visitor/catalog?section=recent&preview=1')->assertOk()->json();
        $section = fn ($catalog, $withBadges = false) => [
            'items' => $withBadges ? $catalog['items'] : array_map(
                fn ($item) => array_diff_key($item, ['HasGift' => true, 'HasDiscount' => true]), $catalog['items']
            ),
            'total' => $catalog['total'],
        ];
        $home = $this->getJson('/visitor/home-catalog')->assertOk()->json();
        $this->assertEquals([
            'initial' => $section($initial), 'featured' => $section($featured, true), 'recent' => $section($recent),
            'brands' => $initial['brands'], 'categories' => $initial['categories'],
        ], $home);
        $this->assertLessThanOrEqual(2, count($home['initial']['items']));
        $this->assertLessThanOrEqual(6, count($home['featured']['items']));
        $this->assertLessThanOrEqual(6, count($home['recent']['items']));

        return $home;
    }

    public function test_one_submission_creates_one_order_per_seller_and_scopes_orders_and_facets(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'Seller checkout '.bin2hex(random_bytes(5));
        $party = fn ($role, $suffix) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$suffix, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $sellers = array_map(fn ($number) => $party('SUPPLIER', 'supplier '.$number), [1, 2, 3]);
        $customer = $party('CUSTOMER', 'customer');
        $linkedUser = function (int $partyId): int {
            $userId = $this->createUserWithoutRoles();
            DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$userId, $partyId]);
            return $userId;
        };
        $buyer = $linkedUser($customer);
        $products = $brands = [];
        foreach ([$sellers[0], ...$sellers] as $index => $seller) {
            $brands[] = $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.' brand '.$index])->assertOk()->json('brandId');
            $link = (int) $this->postJson("/crm/parties/{$seller}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER',
            ])->assertOk()->json('partyBrandId');
            $products[] = (int) DB::selectOne(
                'EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2',
                [$seller, $tag.'-'.$index, $tag.' item '.$index, $link]
            )->ProductID;
        }
        [, $levels] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$products[0]]);
        $unit = (int) collect($levels)->firstWhere('Position', 0)->PackagingTypeID;
        $price = $this->postJson('/commerce/pricing', [
            'effectiveFrom' => now('Asia/Tehran')->toDateString(), 'description' => $tag,
            'items' => array_map(fn ($id) => ['productId' => $id, 'priceType' => 'SALE_BASE', 'amount' => '100'], $products),
        ])->assertOk()->json('document');
        foreach (['SUBMIT','APPROVE'] as $action) {
            $price = $this->postJson('/commerce/pricing/'.$price['DocumentID'].'/status', [
                'action' => $action, 'revision' => $price['Revision'],
            ])->assertOk()->json('document');
        }
        foreach ($products as $index => $product) {
            $this->approveOffers($tag.' offer '.$index, $product, $unit, $brands[$index]);
        }

        $this->actingAs(User::findOrFail($buyer));
        $items = array_map(fn ($product) => ['productId' => $product, 'unitId' => $unit, 'quantity' => 3], $products);
        $confirm = function (array $chosen, int $brandCount, int $sellerCount): array {
            $input = ['payment' => 'CASH','requestId' => (string) Str::uuid(), 'items' => $chosen];
            $quote = $this->postJson('/visitor/calculate', $input)->assertOk()->assertJsonCount($brandCount,'orders')->json();
            $request = $input + ['quote' => $quote['quote']];
            $orders = $this->postJson('/visitor/confirm', $request)->assertOk()->assertJsonCount($sellerCount,'orders')->json('orders');
            $this->assertSame(array_fill(0, $sellerCount, 'PENDING'), array_column($orders, 'Status'));
            $this->assertSame(array_column($orders,'OrderID'),
                array_column($this->postJson('/visitor/confirm', $request)->assertOk()->json('orders'), 'OrderID'));
            $quoted = array_column($quote['orders'], 'summary');
            foreach (['GrossRial','PayableRial','LineDiscountRial','OrderDiscountRial'] as $amount) {
                $this->assertSame(array_sum(array_column($quoted, $amount)), array_sum(array_column($orders, $amount)));
            }
            $this->assertSame($brandCount * 300, array_sum(array_column($quoted, 'GrossRial')));
            $this->assertGreaterThanOrEqual($brandCount * 10, array_sum(array_column($quoted, 'LineDiscountRial')));
            $this->assertSame(
                array_sum(array_map(fn ($group) => count($group['awards']), $quote['orders'])),
                array_sum(array_column($orders,'GiftLineCount'))
            );
            return $orders;
        };
        $confirm(array_slice($items, 0, 1), 1, 1);
        $confirm(array_slice($items, 0, 2), 2, 1);
        $confirm([$items[0], $items[2]], 2, 2);
        $receipt = $confirm($items, 4, 3);
        $ids = array_column($receipt, 'OrderID');
        $this->assertSame($sellers, array_map('intval', array_column(DB::select(
            'SELECT OperationalSellerPartyID FROM dbo.CommerceOrders WHERE OrderID IN (?,?,?) ORDER BY OperationalSellerPartyID', $ids
        ), 'OperationalSellerPartyID')));
        $first = DB::selectOne(
            'SELECT OrderID FROM dbo.CommerceOrders WHERE OrderID IN (?,?,?) AND OperationalSellerPartyID=?',
            [...$ids,$sellers[0]]
        )->OrderID;
        $this->getJson('/visitor/orders?'.http_build_query(['page'=>1,'orderIds'=>$ids]))
            ->assertOk()->assertJsonPath('total',3)->assertJsonCount(3,'orders')
            ->assertJsonCount(3, 'options.sellers');
        $receiptOnlyUrl = '/visitor/orders?'.http_build_query(['page' => 1, 'orderIds' => $ids, 'receiptOnly' => 1]);
        $this->getJson($receiptOnlyUrl)->assertOk()->assertJsonPath('total', 3)
            ->assertJsonCount(3, 'orders')->assertJsonCount(0, 'options');
        $this->getJson('/visitor/orders?page=1&receiptOnly=1')->assertOk()
            ->assertJsonCount(3, 'options.sellers');
        $this->getJson('/visitor/orders/seller-options?search='.$sellers[0])->assertOk()
            ->assertJsonFragment(['value' => $sellers[0]]);
        $this->getJson('/visitor/orders?page=1&remoteSellerOptions=1')->assertOk()
            ->assertJsonMissingPath('options.sellers');
        $sellerReceipt = collect($receipt)->firstWhere('OrderID',$first);
        $discount = (string) ((int) $sellerReceipt['LineDiscountRial'] + (int) $sellerReceipt['OrderDiscountRial']);
        $this->getJson('/visitor/orders?'.http_build_query(['page'=>1,'sellers'=>[$sellers[0]],'orderIds'=>$ids]))
            ->assertOk()->assertJsonPath('total',1)->assertJsonPath('orders.0.OrderID',$first)
            ->assertJsonPath('orders.0.ItemCount',2)->assertJsonPath('orders.0.DiscountRial',$discount)
            ->assertJsonCount(2,'orders.0.details.segments');
        $this->getJson('/visitor/orders?'.http_build_query([
            'page' => 1, 'sellers' => [$sellers[0]], 'orderIds' => $ids, 'receiptOnly' => 1,
        ]))->assertOk()->assertJsonPath('total', 1)->assertJsonPath('orders.0.OrderID', $first)
            ->assertJsonPath('orders.0.DiscountRial', $discount)->assertJsonCount(0, 'options');
        $this->getJson('/visitor/orders/'.$first.'/repeat')->assertOk()->assertJsonCount(2);
        $this->assertSame(['BUY'=>'2','GIFT'=>'2'],array_column(DB::select(
            'SELECT LineKind,CONVERT(varchar(20),COUNT(*)) Total FROM dbo.CommerceOrderLines WHERE OrderID=? GROUP BY LineKind', [$first]
        ),'Total','LineKind'));

        $this->actingAs(User::findOrFail(2));
        $title = (int) DB::scalar('SELECT MIN(TitleID) FROM dbo.CrmTitles WHERE IsActive=1');
        $buyers = [];
        foreach (['First', 'Second', 'Outside', 'Third', 'Inactive'] as $name) {
            $gallery = $name === 'Outside' ? $party('CUSTOMER', 'outside gallery') : $customer;
            $person = (int) $this->postJson('/crm/persons', [
                'titleId' => $title, 'firstName' => $name, 'lastName' => $tag,
            ])->assertOk()->json('personId');
            $relation = (int) $this->postJson('/crm/relations', [
                'partyId' => $gallery, 'personId' => $person, 'roleIds' => [],
            ])->assertOk()->json('relationId');
            $url = "/crm/relations/{$relation}/commercial-account";
            $this->getJson($url)->assertOk()->assertJsonPath('account.UserID', null);
            $password = bin2hex(random_bytes(16));
            $username = 'gallery-'.strtolower($name).'-'.bin2hex(random_bytes(5));
            $state = ['active' => true, 'allBrands' => true, 'roleIds' => [], 'partyBrandIds' => []];
            $account = $this->postJson($url, $state + compact('username', 'password'))->assertOk()->json();
            $buyers[$name] = ['id' => (int) $account['account']['UserID'], 'url' => $url,
                'version' => $account['settings']['AccessVersion'], 'gallery' => $gallery];
            auth()->logout();
            $this->post('/visitor/login', ['UserName' => $username, 'Password' => $password])->assertRedirect('/visitor/app');
            $this->get('/visitor/app')->assertOk()->assertViewHas('boot', fn ($boot) => $boot['customer']['PartyID'] === $gallery);
            if (in_array($name, ['First', 'Second', 'Outside'], true)) {
                $buyers[$name]['order'] = $confirm([$items[0]], 1, 1)[0]['OrderID'];
            }
            $this->actingAs(User::findOrFail(2));
        }
        $managedIds = array_column($buyers, 'order');
        $historyUrl = '/visitor/orders?'.http_build_query(['page' => 1, 'orderIds' => [...$ids, ...$managedIds]]);
        foreach (['First', 'Second'] as $name) {
            $this->actingAs(User::findOrFail($buyers[$name]['id']));
            $history = $this->getJson($historyUrl)->assertOk()->assertJsonPath('total', 5)->json('orders');
            $this->assertEqualsCanonicalizing([...$ids, $buyers['First']['order'], $buyers['Second']['order']], array_column($history, 'OrderID'));
            $this->assertContains('First '.$tag, array_column($history, 'RegisteredByName'));
            $this->assertContains('Second '.$tag, array_column($history, 'RegisteredByName'));
            $this->getJson('/visitor/orders/'.$buyers['Outside']['order'].'/repeat')->assertNotFound();
        }
        $this->actingAs(User::findOrFail(2));
        $testBuyer = $buyers['First'];
        $this->postJson($testBuyer['url'], [
            'userId' => $testBuyer['id'], 'active' => false, 'allBrands' => true,
            'roleIds' => [], 'partyBrandIds' => [], 'version' => $testBuyer['version'],
        ])->assertOk()->assertJsonPath('account.AccountActive', '1');
        $this->actingAs(User::findOrFail($testBuyer['id']))->getJson($historyUrl)->assertForbidden();
        $this->actingAs(User::findOrFail($buyers['Second']['id']))->getJson($historyUrl)->assertOk()->assertJsonPath('total', 5);
        $this->actingAs(User::findOrFail($buyer));
        $directHistory = $this->getJson($historyUrl.'&receiptOnly=1')->assertOk()
            ->assertJsonPath('total', 5)->assertJsonCount(0, 'options')->json('orders');
        $this->assertEqualsCanonicalizing([...$ids, $buyers['First']['order'], $buyers['Second']['order']], array_column($directHistory, 'OrderID'));
        $this->getJson('/visitor/orders?'.http_build_query([
            'page' => 1, 'orderIds' => [$buyers['Outside']['order']], 'receiptOnly' => 1,
        ]))->assertOk()->assertJsonPath('total', 0)->assertJsonPath('orders', [])->assertJsonCount(0, 'options');
        $this->getJson('/visitor/orders?'.http_build_query([
            'page' => 1, 'orderIds' => ['9999999999999999999'], 'receiptOnly' => 1,
        ]))->assertOk()->assertJsonPath('total', 0)->assertJsonPath('orders', [])->assertJsonCount(0, 'options');

        $pricing = $this->postJson('/visitor/calculate',['payment'=>'CASH','items'=>$items])->assertOk()->json('orders');
        $save = fn (string $id, array $snapshots) => DB::selectResultSets(
            "EXEC dbo.sp_SaveCommerceCheckout ?,?,?,'SHOP',?,'CASH',NULL,?",
            [$buyer,$id,hash('sha256',$id),$customer,json_encode($snapshots,JSON_THROW_ON_ERROR)]
        );
        $invalid = $pricing;
        $invalid[3]['awards'][0]['GiftProductID'] = 2147483647;
        $failedRequest = (string) Str::uuid();
        $before = DB::scalar('SELECT COUNT(*) FROM dbo.CommerceOrders');
        try {
            $save($failedRequest, $invalid);
            $this->fail('The second part of the checkout should violate the product foreign key.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(547, (int) $error->errorInfo[1]);
        }
        $this->assertEquals($before, DB::scalar('SELECT COUNT(*) FROM dbo.CommerceOrders'));
        $this->assertEmpty(DB::select('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$buyer,$failedRequest]));

        $menu = (string) DB::scalar("SELECT MenuID FROM dbo.Menu WHERE Url='/commerce/received-orders'");
        $role = (int) DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@CreateUser=2', [$tag.' reader'])->RoleID;
        DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=2',[$role,$menu]);
        $sellerViewers = [];
        $received = fn (array $filters = []) => $this->get('/commerce/received-orders?'.http_build_query($filters));
        foreach (array_slice($sellers, 0, 2) as $seller) {
            $viewer = $linkedUser($seller);
            $sellerViewers[] = $viewer;
            DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2',[$viewer,(string)$role]);
            $this->actingAs(User::findOrFail($viewer));
            $received(['orderIds'=>$ids])->assertOk()->assertInertia(fn (Assert $page) => $page
                ->component('Commerce/ReceivedOrders')->where('total',1)
                ->where('orders.0.SellerID',(string) $seller)->has('options.sellers',1));
            $foreignSeller = $seller === $sellers[0] ? $sellers[1] : $sellers[0];
            $received(['sellers'=>[$foreignSeller]])->assertOk()->assertInertia(fn (Assert $page) => $page->where('total',0));
            $this->getJson('/commerce/received-orders/party-options?kind=sellers&search='.$seller)->assertOk()
                ->assertJsonPath('items.0.value', $seller);
            $this->getJson('/commerce/received-orders/party-options?kind=sellers&search='.$foreignSeller)->assertOk()
                ->assertJsonCount(0, 'items');
        }
        $noGlobal = $this->createUserWithoutRoles();
        DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2',[$noGlobal,(string)$role]);
        $this->actingAs(User::findOrFail($noGlobal));
        $received()->assertForbidden();

        $this->actingAs(User::findOrFail(2));
        for ($number = 0; $number < 101; $number++) {
            $save((string) Str::uuid(), [$pricing[0]]);
        }
        $received(['customers'=>[$customer], 'page'=>1, 'size'=>100])->assertOk()
            ->assertInertia(fn (Assert $page) => $page->where('total',110)->has('orders',100));
        $received(['customers'=>[$customer], 'order'=>$first, 'page'=>1])
            ->assertOk()->assertInertia(fn (Assert $page) => $page->where('total',1)->where('orders.0.OrderID',$first));
        $day = DB::scalar('SELECT CONVERT(char(10),s.CreatedAt,23) FROM dbo.CommerceCheckoutSubmissions s
            JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID WHERE o.OrderID=?', [$first]);
        $dayCount = (int) DB::scalar('SELECT COUNT(*) FROM dbo.CommerceCheckoutSubmissions s
            JOIN dbo.CommerceOrders o ON o.SubmissionID=s.SubmissionID
            WHERE s.CustomerPartyID=? AND CONVERT(date,s.CreatedAt)=?', [$customer, $day]);
        $received(['customers' => [$customer], 'from' => $day, 'through' => $day, 'page' => 1, 'size' => 1])
            ->assertOk()->assertInertia(fn (Assert $page) => $page->where('total', $dayCount)->has('orders', 1));
        $received(['order' => $first, 'from' => $day, 'through' => $day])
            ->assertOk()->assertInertia(fn (Assert $page) => $page->where('orders.0.OrderID', $first));
        $before = \Illuminate\Support\Carbon::parse($day)->subDay()->toDateString();
        $this->getJson('/commerce/received-orders?'.http_build_query(['from' => $day, 'through' => $before]))
            ->assertUnprocessable()->assertJsonValidationErrors(['through']);

        $permissionIds = DB::select("SELECT PermissionID FROM dbo.Permissions WHERE PermissionCode IN (
            'COMMERCE_ORDERS_APPROVE','COMMERCE_ORDERS_REJECT','COMMERCE_ORDERS_RETURN')");
        $this->assertCount(3, $permissionIds);
        $this->assertEquals(1, DB::selectOne('EXEC dbo.sp_SaveRolePermissions ?,?,2', [
            $role, implode(',', array_column($permissionIds, 'PermissionID')),
        ])->Success);
        $this->actingAs(User::findOrFail($sellerViewers[0]));
        $detail = "/commerce/received-orders/{$first}";
        $this->getJson($detail)->assertOk()->assertJsonPath('status', 'PENDING')->assertJsonPath('version', 0);
        $snapshot = DB::scalar('SELECT PricingSnapshot FROM dbo.CommerceOrders WHERE OrderID=?', [$first]);

        config(['push.enabled' => true, 'push.vapid.public_key' => 'test-public', 'push.vapid.private_key' => 'test-private',
            'push.vapid.subject' => 'mailto:test@example.com']);
        $transport = new FakePushTransport();
        $this->app->instance(PushTransport::class, $transport);
        $push = app(PushStore::class);
        $endpoints = [];
        foreach ([$buyer, ...array_column($buyers, 'id')] as $id) {
            $endpoint = 'https://fcm.googleapis.com/fcm/send/'.bin2hex(random_bytes(12));
            $this->assertSame(1, (int) $push->saveSubscription($id, $endpoint, 'test-key', 'test-auth', 'aes128gcm', null)->Success);
            $endpoints[$id] = $endpoint;
        }
        DB::selectOne('EXEC dbo.sp_ToggleUserActive @UserID=?, @ModifyUser=?', [$buyers['Inactive']['id'], 2]);
        $this->assertFalse((bool) User::findOrFail($buyers['Inactive']['id'])->IsActive);
        $push->activate(true, resetBoundary: true);
        foreach (['APPROVED', 'PENDING', 'REJECTED', 'PENDING', 'REJECTED'] as $version => $status) {
            $payload = ['version' => $version, 'status' => $status,
                'reason' => $status === 'APPROVED' ? null : 'توضیح آزمون '.$version, 'requestId' => (string) Str::uuid()];
            $this->patchJson($detail.'/status', $payload)->assertOk()->assertJsonPath('replayed', false);
            $this->patchJson($detail.'/status', $payload)->assertOk()->assertJsonPath('replayed', true);
            $this->getJson($detail)->assertOk()->assertJsonPath('status', $status)
                ->assertJsonPath('version', $version + 1)->assertJsonCount($version + 1, 'history');
        }
        $this->assertSame($snapshot, DB::scalar('SELECT PricingSnapshot FROM dbo.CommerceOrders WHERE OrderID=?', [$first]));
        $this->assertEquals(2, DB::scalar("SELECT COUNT(*) FROM dbo.CommerceOrders WHERE OrderID IN (?,?,?) AND OrderStatus='PENDING'", $ids));
        $this->actingAs(User::findOrFail($buyer));
        $this->getJson('/visitor/orders?'.http_build_query(['page' => 1, 'status' => 'REJECTED', 'orderIds' => $ids]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonPath('orders.0.OrderID', $first)
            ->assertJsonPath('orders.0.RejectionReason', 'توضیح آزمون 4');
        $notices = DB::select('EXEC dbo.sp_GetUserNotifications @UserID=?', [$buyer]);
        $this->assertCount(5, array_filter($notices, fn ($notice) => str_starts_with($notice->Subject, "سفارش {$first} ·")));
        app(PushDispatcher::class)->run('order-status-fixture');
        $this->assertCount(5, $transport->sentTo($endpoints[$buyer]));
        foreach (['First' => 0, 'Inactive' => 0, 'Outside' => 0, 'Second' => 5, 'Third' => 5] as $name => $count) {
            $notices = DB::select('EXEC dbo.sp_GetUserNotifications @UserID=?', [$buyers[$name]['id']]);
            $this->assertCount($count, array_filter($notices, fn ($notice) => str_starts_with($notice->Subject, "سفارش {$first} ·")), $name);
            $this->assertCount($count, $transport->sentTo($endpoints[$buyers[$name]['id']]), $name);
        }
    }

    public function test_customer_checkout_on_sql_server_supports_large_baskets_and_replays(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'Visitor checkout '.bin2hex(random_bytes(5));
        $party = fn ($role) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$role,
            'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $supplier = $party('SUPPLIER');
        $customer = $party('CUSTOMER');
        $actor = $this->permissionlessUser();
        DB::statement('EXEC dbo.sp_SetUserCrmLink @UserID=?, @UserType=?, @CrmPersonID=NULL, @CrmPartyID=?, @ModifyUser=?',
            [$actor, 'PARTY', $customer, 2]);
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $link = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SUPPLIER',
        ])->assertOk()->json('partyBrandId');

        $products = [];
        for ($number = 1; $number <= 50; $number++) {
            $products[] = (int) DB::selectOne(
                'EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2',
                [$supplier, $tag.'-'.$number, $tag.' '.$number, $link]
            )->ProductID;
        }
        [, $levels] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$products[0]]);
        $unit = (int) collect($levels)->firstWhere('Position', 0)->PackagingTypeID;

        $price = $this->postJson('/commerce/pricing', [
            'effectiveFrom' => now('Asia/Tehran')->toDateString(),
            'description' => $tag,
            'items' => array_map(fn ($id) => ['productId' => $id, 'priceType' => 'SALE_BASE', 'amount' => '100'], $products),
        ])->assertOk()->json('document');
        $url = '/commerce/pricing/'.$price['DocumentID'].'/status';
        foreach (['SUBMIT', 'APPROVE'] as $action) {
            $price = $this->postJson($url, ['action' => $action, 'revision' => $price['Revision']])
                ->assertOk()->json('document');
        }
        $this->approveOffers($tag, $products[0], $unit, $brand);

        $this->actingAs(User::findOrFail($actor));
        $this->getJson('/visitor/catalog?'.http_build_query(['search' => $tag, 'brands' => [$brand]]))
            ->assertOk()->assertJsonPath('total', 50)->assertJsonCount(24, 'items');
        $offers = $this->getJson('/visitor/products/'.$products[0].'/offers')->assertOk()
            ->assertJsonPath('gifts.0.Tiers.0.GiftQuantity', 1)->json();
        $this->assertTrue(collect($offers['discounts'])->contains(fn ($rule) => $rule['Kind'] === 'RIAL'
            && $rule['AppliesTo'] === 'LINE' && (float) $rule['Tiers'][0]['DiscountValue'] === 10.0));

        $expectedOrderIds = [];
        $expectedCounts = [];
        foreach ([5, 10, 20, 50] as $count) {
            $input = ['payment' => 'CASH', 'requestId' => (string) Str::uuid(), 'items' => array_map(
                fn ($id) => ['productId' => $id, 'unitId' => $unit, 'quantity' => 3],
                array_slice($products, 0, $count),
            )];
            $start = hrtime(true);
            $quote = $this->postJson('/visitor/calculate', $input)->assertOk()
                ->assertJsonPath('orders.0.complete', true)->assertJsonPath('requestId', $input['requestId'])
                ->assertJsonCount($count, 'orders.0.lines')->json();
            $calculateMs = (hrtime(true) - $start) / 1e6;
            $summary = array_map('intval', $quote['orders'][0]['summary']);
            $this->assertSame(300 * $count, $summary['GrossRial']);
            $this->assertSame(10, $summary['LineDiscountRial']);
            $this->assertSame($summary['GrossRial'] - $summary['LineDiscountRial'] - $summary['OrderDiscountRial'], $summary['PayableRial']);
            $financial = $quote['orders'][0]['financial'];
            $this->assertCount($count, $financial);
            $this->assertSame([1, $products[0], $unit, 300, 10, 290], array_map('intval',
                array_map(fn ($column) => $financial[0][$column], ['LineID', 'ProductID', 'UnitID', 'Gross', 'LineDiscount', 'NetRial'])));
            $this->assertSame(1, (int) $quote['orders'][0]['awards'][0]['GiftQuantity']);
            $this->assertSame($products[0], (int) $quote['orders'][0]['awards'][0]['GiftProductID']);
            $secondQuote = $this->postJson('/visitor/calculate', $input)->assertOk()
                ->assertJsonPath('requestId', $input['requestId'])->json('quote');
            $start = hrtime(true);
            $confirmation = $input + ['quote' => $quote['quote'], 'requestId' => $quote['requestId']];
            $result = $this->postJson('/visitor/confirm', $confirmation)->assertOk()->assertJsonCount(1, 'orders')->json();
            $confirmMs = (hrtime(true) - $start) / 1e6;
            $orderId = $result['orders'][0]['OrderID'];

            $this->postJson('/visitor/confirm', $confirmation)->assertOk()->assertJsonPath('orders.0.OrderID', $orderId);
            $this->postJson('/visitor/confirm', array_replace($confirmation, ['quote' => $secondQuote]))
                ->assertOk()->assertJsonPath('orders.0.OrderID', $orderId);
            $tampered = $confirmation;
            $tampered['items'][0]['quantity']++;
            $this->postJson('/visitor/confirm', $tampered)->assertUnprocessable();
            $expectedOrderIds[] = $orderId;
            $expectedCounts[$orderId] = [$count, $quote['orders'][0]['summary']['PayableRial']];
            fwrite(STDOUT, sprintf("\nVisitor SQL checkout %d items: calculate %.0f ms, confirm %.0f ms\n", $count, $calculateMs, $confirmMs));
        }
        $lastOrderId = $expectedOrderIds[array_key_last($expectedOrderIds)];
        $orders = $this->getJson('/visitor/orders')->assertOk()->assertJsonCount(4)->json();
        $this->assertEqualsCanonicalizing($expectedOrderIds, array_column($orders, 'OrderID'));
        $purchases = $this->getJson('/visitor/orders/purchases')->assertOk()->assertJsonCount(24)
            ->assertJsonPath('0.orderId', $lastOrderId)->assertJsonPath('0.productId', $products[0])
            ->assertJsonPath('0.quantity', 3)->json();
        $this->assertArrayNotHasKey('UnitPrice', $purchases[0]);
        $this->getJson('/visitor/orders/'.$lastOrderId.'/repeat?'.http_build_query(['product' => $products[0], 'unit' => $unit]))
            ->assertOk()->assertJsonCount(1)->assertJsonPath('0.productId', $products[0])->assertJsonPath('0.quantity', 3);
        $this->getJson('/visitor/orders/'.$lastOrderId.'/repeat?'.http_build_query(['product' => $products[0], 'unit' => 2147483647]))
            ->assertNotFound();
        foreach ($orders as $order) {
            [$count, $amount] = $expectedCounts[$order['OrderID']];
            $this->assertCount($count, $order['details']['lines']);
            $this->assertSame([$unit], array_values(array_unique(array_map('intval', array_column($order['details']['lines'], 'UnitID')))));
            $this->assertSame([3], array_values(array_unique(array_map('intval', array_column($order['details']['lines'], 'Quantity')))));
            $this->assertSame((string) $amount, (string) $order['PayableRial']);
            $stored = DB::select(
                'SELECT LineKind, COUNT(*) AS Total, SUM(Quantity) AS Quantity FROM dbo.CommerceOrderLines WHERE OrderID=? GROUP BY LineKind',
                [$order['OrderID']]
            );
            $this->assertEquals(['BUY' => $count, 'GIFT' => 1], array_column($stored, 'Total', 'LineKind'));
            $this->assertEquals(['BUY' => 3 * $count, 'GIFT' => 1], array_column($stored, 'Quantity', 'LineKind'));

            $repeat = $this->getJson('/visitor/orders/'.$order['OrderID'].'/repeat')->assertOk()->assertJsonCount($count)->json();
            $this->assertSame([$unit], array_values(array_unique(array_column($repeat, 'unitId'))));
            $this->assertSame([3], array_values(array_unique(array_column($repeat, 'quantity'))));
            $this->assertArrayNotHasKey('UnitPrice', $repeat[0]);
        }

        // Another customer cannot use the first customer's quote or access their orders.
        $otherCustomer = $this->actingAs(User::findOrFail(2))->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' other customer', 'commercialRole' => 'CUSTOMER',
        ])->assertOk()->json('partyId');
        $otherActor = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?, @UserType='PARTY', @CrmPartyID=?, @ModifyUser=2",
            [$otherActor, $otherCustomer]);
        $this->actingAs(User::findOrFail($otherActor));
        $this->getJson('/visitor/orders')->assertOk()->assertExactJson([]);
        $this->getJson('/visitor/orders/purchases')->assertOk()->assertExactJson([]);
        $this->getJson('/visitor/orders/'.$lastOrderId.'/repeat')->assertNotFound();
        $this->postJson('/visitor/confirm', $confirmation)->assertUnprocessable();
        $this->actingAs(User::findOrFail($actor));
        $this->postJson('/visitor/confirm', $confirmation)->assertOk()->assertJsonPath('orders.0.OrderID', $lastOrderId);
        $this->getJson('/visitor/orders')->assertOk()->assertJsonCount(4);

        $this->assertPackagingAndAwards($tag, $products[0], $unit);
    }

    private function assertPackagingAndAwards(string $tag, int $product, int $baseUnit): void
    {
        $packName = $tag.' pack';
        $cartonName = $tag.' carton';
        foreach ([$packName, $cartonName] as $name) {
            $saved = DB::selectOne('EXEC dbo.sp_SavePackagingType NULL,?,NULL,1,2', [$name]);
            $this->assertSame(1, (int) $saved->Success);
        }
        $units = collect(DB::select('EXEC dbo.sp_GetPackagingTypes'))->keyBy('Name');
        $pack = (int) $units[$packName]->PackagingTypeID;
        $carton = (int) $units[$cartonName]->PackagingTypeID;
        $levels = [
            ['packagingTypeId' => $pack, 'factor' => 3],
            ['packagingTypeId' => $carton, 'factor' => 4],
        ];
        DB::statement('EXEC dbo.sp_SavePackagingTemplate NULL,?,1,?,2', [
            $tag, json_encode($levels, JSON_THROW_ON_ERROR),
        ]);
        $template = DB::table('PackagingTemplates')->where('Name', $tag)->value('TemplateID');
        $this->assertNotNull($template);
        DB::statement('EXEC dbo.sp_SetCommerceProductPackaging ?,?,1,?,2', [$product, $template, '[0,1,2]']);

        $this->getJson('/visitor/catalog?'.http_build_query(['search' => $tag.'-1']))
            ->assertOk()->assertJsonFragment(['PackagingTypeID' => $pack, 'BaseUnits' => '3'])
            ->assertJsonFragment(['PackagingTypeID' => $carton, 'BaseUnits' => '12']);
        $calculate = fn (int $unit, int $quantity) => $this->postJson('/visitor/calculate', [
            'payment' => 'CASH', 'items' => [['productId' => $product, 'unitId' => $unit, 'quantity' => $quantity]],
        ])->assertOk()->assertJsonPath('orders.0.complete', true);
        $calculate($baseUnit, 2)->assertJsonCount(0, 'orders.0.awards');
        foreach ([[$baseUnit, 12], [$pack, 4], [$carton, 1]] as [$unit, $quantity]) {
            $order = $calculate($unit, $quantity)->assertJsonCount(1, 'orders.0.awards')->json('orders.0');
            $this->assertSame(1200, (int) $order['summary']['GrossRial']);
            $this->assertSame(10, (int) $order['summary']['LineDiscountRial']);
            $this->assertSame(1, (int) $order['awards'][0]['GiftQuantity']);
        }
    }

    public function test_inclusive_gift_ranges_match_preview_checkout_and_persisted_gifts(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $tag = 'P267 '.bin2hex(random_bytes(5));
        $date = now('Asia/Tehran')->toDateString();
        $party = fn ($role) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$role, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $supplier = $party('SUPPLIER');
        $customer = $party('CUSTOMER');
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $link = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
        ])->assertOk()->json('partyBrandId');
        $product = (int) DB::scalar('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2', [$supplier, $tag, $tag, $link]);
        $unit = (int) collect(DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$product])[1])->firstWhere('Position', 0)->PackagingTypeID;
        $packIds = [];
        foreach (['pack', 'carton'] as $name) {
            $label = $tag.' '.$name;
            DB::selectOne('EXEC dbo.sp_SavePackagingType NULL,?,NULL,1,2', [$label]);
            $packIds[] = (int) collect(DB::select('EXEC dbo.sp_GetPackagingTypes'))->firstWhere('Name', $label)->PackagingTypeID;
        }
        DB::statement('EXEC dbo.sp_SavePackagingTemplate NULL,?,1,?,2', [$tag, json_encode(array_map(
            fn ($id) => ['packagingTypeId' => $id, 'factor' => 1000000], $packIds
        ), JSON_THROW_ON_ERROR)]);
        $template = (int) DB::scalar('SELECT TemplateID FROM dbo.PackagingTemplates WHERE Name=?', [$tag]);
        DB::statement('EXEC dbo.sp_SetCommerceProductPackaging ?,?,1,?,2', [$product, $template, '[0,1,2]']);
        $carton = $packIds[1];
        $price = $this->postJson('/commerce/pricing', ['effectiveFrom' => $date, 'description' => $tag,
            'items' => [['productId' => $product, 'priceType' => 'SALE_BASE', 'amount' => '100']],
        ])->assertOk()->json('document');
        foreach (['SUBMIT', 'APPROVE'] as $action) {
            $price = $this->postJson('/commerce/pricing/'.$price['DocumentID'].'/status', [
                'action' => $action, 'revision' => $price['Revision'],
            ])->assertOk()->json('document');
        }
        $newDocument = fn ($label) => '/commerce/gifts/documents/'.$this->postJson('/commerce/gifts/documents', [
            'description' => $tag.' '.$label, 'startsOn' => $date,
        ])->assertOk()->json('DocumentID');
        $newModel = fn ($label, $ranges) => (int) $this->postJson('/commerce/gifts/models', [
            'title' => $tag.' '.$label, 'method' => 'TIERED',
            'tiers' => array_map(fn ($range) => array_combine(['min', 'max', 'gift'], $range), $ranges),
        ])->assertOk()->json('ModelVersionID');
        $rule = ['brand' => $brand, 'active' => true, 'products' => [$product], 'types' => [], 'activities' => [],
            'scope' => 'SINGLE', 'giftProduct' => $product];
        $primary = $newDocument('unit ranges');
        $version = $newModel('unit ranges', [[1, 10, 1], [11, 44, 6], [45, 100, 10], [101, 999999999, 20]]);
        $this->postJson($primary.'/rules', $rule + ['version' => $version, 'priority' => 3, 'purchaseUnit' => $unit, 'giftUnit' => $unit])->assertOk();
        $this->postJson($primary.'/status', ['status' => 'APPROVED'])->assertOk();
        $item = fn ($quantity, $unitId) => ['productId' => $product, 'unitId' => $unitId, 'quantity' => $quantity];
        $evaluate = fn ($items) => DB::selectResultSets('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?', [
            2, $customer, $brand, $date, json_encode($items, JSON_THROW_ON_ERROR), 'CASH',
        ])[0];
        foreach ([1 => 1, 10 => 1, 11 => 6, 30 => 6, 44 => 6, 45 => 10, 100 => 10, 101 => 20, 999999999 => 20] as $qty => $gift) {
            $this->assertSame([$gift], array_map('intval', array_column($evaluate([$item($qty, $unit)]), 'GiftQuantity')));
        }
        $this->assertSame([], $evaluate([$item(1000000000, $unit)]));

        $ranges = $newDocument('carton ranges');
        $wide = $newModel('carton ranges', [[2, 3, 5], [5, 999999999, 7]]);
        $fallback = $newModel('fallback range', [[4, 4, 2]]);
        $this->postJson($ranges.'/rules', $rule + ['version' => $wide, 'priority' => 1, 'purchaseUnit' => $carton, 'giftUnit' => $carton])->assertOk();
        $this->postJson($ranges.'/rules', $rule + ['version' => $fallback, 'priority' => 2, 'purchaseUnit' => $carton, 'giftUnit' => $unit])->assertOk();
        $preview = fn ($items) => $this->postJson('/commerce/order-simulator/calculate', [
            'party' => $customer, 'date' => $date, 'payment' => 'CASH', 'items' => $items,
            'preview' => ['kind' => 'gift', 'document' => (int) basename($ranges)],
        ])->assertOk()->json('previewGroups.0.result');
        $draft = $preview([$item(4, $carton)]);
        $this->assertSame('OUTSIDE_TIER_RANGES', $draft['diagnostics'][0]['Evaluations'][0]['Outcome']);
        $this->assertSame('2', $draft['awards'][0]['GiftQuantity']);
        $this->assertSame([], $evaluate([$item(4, $carton)]));
        $this->postJson($ranges.'/status', ['status' => 'APPROVED'])->assertOk();
        $this->assertSame($draft['awards'], $preview([$item(4, $carton)])['awards']);
        $this->assertEmpty($evaluate([$item(1, $carton)]));
        $this->assertSame(['5'], array_column($evaluate([$item(3, $carton)]), 'GiftQuantity'));
        $this->assertEmpty($evaluate([$item(3, $carton), $item(1, $unit)]));
        $this->assertSame(['7'], array_column($evaluate([$item(5, $carton), $item(1, $unit)]), 'GiftQuantity'));
        $largeAward = $evaluate([$item(999999999, $carton)])[0];
        $this->assertSame('999999999000000000000', $largeAward->ParticipatingBaseQuantity);
        $this->assertSame('7000000000000', $largeAward->GiftBaseQuantity);
        $this->assertEmpty($evaluate([$item(999999999, $carton), $item(1, $unit)]));

        $buyer = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$buyer, $customer]);
        $role = (int) DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@CreateUser=2', [$tag.' shop access'])->RoleID;
        $menu = (string) DB::scalar("SELECT MenuID FROM dbo.Menu WHERE Url='/commerce/products'");
        DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=2', [$role, $menu]);
        DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2', [$buyer, (string) $role]);
        $input = ['payment' => 'CASH', 'items' => [$item(44, $unit)]];
        $this->actingAs(User::findOrFail($buyer))->getJson("/visitor/products/{$product}/offers")->assertOk()
            ->assertJsonFragment(['MinQuantity' => 11, 'MaxQuantity' => 44, 'GiftQuantity' => 6]);
        $this->get("/shop/products/{$product}")->assertOk()->assertInertia(fn (Assert $page) =>
            $page->where('gifts', fn ($gifts) => collect($gifts)->pluck('Tiers')->collapse()
                ->contains(fn ($tier) => $tier['MinQuantity'] === 11 && $tier['MaxQuantity'] === 44))
        );
        $shop = $this->postJson('/shop/checkout/calculate', $input)->assertOk()->json('orders.0');
        $calculated = $this->postJson('/visitor/calculate', $input)->assertOk()->json();
        $this->assertSame($shop['awards'], $calculated['orders'][0]['awards']);
        $this->assertSame($shop['summary'], $calculated['orders'][0]['summary']);
        $this->assertSame('6', $calculated['orders'][0]['awards'][0]['GiftQuantity']);
        $this->assertSame(4400, (int) $calculated['orders'][0]['summary']['PayableRial']);
        $order = $this->postJson('/visitor/confirm', $input + ['requestId' => $calculated['requestId'], 'quote' => $calculated['quote']])
            ->assertOk()->json('orders.0.OrderID');
        $this->assertSame(6, (int) DB::scalar("SELECT SUM(Quantity) FROM dbo.CommerceOrderLines WHERE OrderID=? AND LineKind='GIFT'", [$order]));
        $this->assertSame(4400, (int) DB::scalar('SELECT PayableRial FROM dbo.CommerceOrders WHERE OrderID=?', [$order]));
    }

    public function test_province_rules_preserve_preview_checkout_and_document_creation_time(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $tag = 'Rule preview '.bin2hex(random_bytes(5));
        $date = now('Asia/Tehran')->toDateString();
        $party = fn ($role, $suffix) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$suffix, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $supplier = $party('SUPPLIER', 'supplier');
        $other = $party('SUPPLIER', 'other supplier');
        $customer = $party('CUSTOMER', 'customer');
        $locations = DB::table('CrmCities as city')->join('CrmCounties as county', 'county.CountyID', '=', 'city.CountyID')
            ->join('CrmProvinces as province', 'province.ProvinceID', '=', 'county.ProvinceID')
            ->where('city.IsActive', 1)->where('county.IsActive', 1)->where('province.IsActive', 1)
            ->select('province.ProvinceID', 'county.CountyID', 'city.CityID')->orderBy('province.ProvinceID')->orderBy('city.CityID')
            ->get()->unique('ProvinceID')->take(3)->values();
        $this->assertCount(3, $locations);
        $addressTitle = DB::table('CrmAddressTitles')->where('IsActive', 1)->value('AddressTitleID');
        $provinceList = [(int) $locations[0]->ProvinceID, (int) $locations[1]->ProvinceID];
        $address = fn ($location, $id = null) => [
            'partyId' => $customer, 'addressId' => $id, 'addressTitleId' => $addressTitle,
            'provinceId' => $location->ProvinceID, 'countyId' => $location->CountyID, 'cityId' => $location->CityID,
            'addressText' => $tag,
        ];

        $category = (int) $this->postJson('/crm/product-categories', ['displayName' => $tag])->assertOk()->json('productCategoryId');
        $products = $brands = [];
        foreach ([$supplier, $other] as $seller) {
            $brands[] = $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.' '.$seller])->assertOk()->json('brandId');
            $link = (int) $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SUPPLIER'])->assertOk()->json('partyBrandId');
            $this->postJson('/crm/party-brand-categories', ['partyId' => $seller, 'brandId' => $brand, 'productCategoryId' => $category])->assertOk();
            $products[] = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,?,1,2', [$seller, $tag.' '.$seller, $tag.' '.$seller, $link, $category])->ProductID;
        }
        [, $levels] = DB::selectResultSets('EXEC dbo.sp_GetCommerceProduct ?', [$products[0]]);
        $unit = (int) collect($levels)->firstWhere('Position', 0)->PackagingTypeID;
        $packIds = [];
        foreach (['shrink', 'carton'] as $name) {
            DB::selectOne('EXEC dbo.sp_SavePackagingType NULL,?,NULL,1,2', [$tag.' '.$name]);
            $packIds[] = (int) collect(DB::select('EXEC dbo.sp_GetPackagingTypes'))->firstWhere('Name', $tag.' '.$name)->PackagingTypeID;
        }
        DB::statement('EXEC dbo.sp_SavePackagingTemplate NULL,?,1,?,2', [$tag, json_encode([
            ['packagingTypeId' => $packIds[0], 'factor' => 3], ['packagingTypeId' => $packIds[1], 'factor' => 2],
        ], JSON_THROW_ON_ERROR)]);
        $template = (int) DB::scalar('SELECT TemplateID FROM dbo.PackagingTemplates WHERE Name=?', [$tag]);
        DB::statement('EXEC dbo.sp_SetCommerceProductPackaging ?,?,1,?,2', [$products[0], $template, '[0,1,2]']);
        $price = $this->postJson('/commerce/pricing', ['effectiveFrom' => $date, 'description' => $tag,
            'items' => array_map(fn ($product) => ['productId' => $product, 'priceType' => 'SALE_BASE', 'amount' => '100'], $products),
        ])->assertOk()->json('document');
        foreach (['SUBMIT', 'APPROVE'] as $action) {
            $price = $this->postJson('/commerce/pricing/'.$price['DocumentID'].'/status', ['action' => $action, 'revision' => $price['Revision']])->assertOk()->json('document');
        }
        $header = ['description' => $tag, 'startsOn' => $date];
        $discountDoc = (int) $this->postJson('/commerce/discounts/documents', $header)->assertOk()->json('DocumentID');
        $giftDoc = (int) $this->postJson('/commerce/gifts/documents', $header)->assertOk()->json('DocumentID');
        $conditions = ['brand' => $brands[0], 'priority' => 1, 'active' => true, 'products' => [$products[0]], 'types' => [], 'activities' => [], 'suppliers' => [$supplier], 'categories' => [$category], 'provinces' => $provinceList];
        $percent = $this->postJson('/commerce/discounts/models', ['title' => $tag.' percent', 'method' => 'TIERED', 'kind' => 'PERCENT', 'basis' => 'QUANTITY', 'tiers' => [['threshold' => 3, 'value' => 10], ['threshold' => 6, 'value' => 20]]])->assertOk()->json('ModelVersionID');
        $fixed = $this->postJson('/commerce/discounts/models', ['title' => $tag.' fixed', 'method' => 'FIXED', 'kind' => 'RIAL', 'basis' => 'QUANTITY', 'tiers' => [['threshold' => 0, 'value' => 5]]])->assertOk()->json('ModelVersionID');
        $discountUrl = "/commerce/discounts/documents/{$discountDoc}";
        $this->postJson($discountUrl.'/rules', $conditions + ['version' => $percent, 'appliesTo' => 'LINE', 'payment' => 'CASH', 'minQuantity' => 3, 'minAmount' => '300'])->assertOk();
        $this->postJson($discountUrl.'/rules', array_replace($conditions, ['priority' => 2, 'version' => $fixed, 'appliesTo' => 'ORDER', 'payment' => 'CASH']))->assertOk();
        $this->postJson($discountUrl.'/rules', array_replace($conditions, ['brand' => $brands[1], 'products' => [$products[1]], 'suppliers' => [$other], 'provinces' => [], 'version' => $fixed, 'appliesTo' => 'LINE', 'payment' => 'CASH']))->assertOk();
        $rules = $this->getJson($discountUrl)->assertOk()->json('rules');
        $discountRule = (int) $rules[0]['RuleID'];
        $edit = $conditions + ['version' => $percent, 'appliesTo' => 'LINE', 'payment' => 'CASH', 'minQuantity' => 3, 'minAmount' => '300'];
        $legacy = array_diff_key($edit, ['provinces' => true]);
        $this->putJson($discountUrl.'/rules/'.$discountRule, $legacy)->assertOk();
        $this->assertSame($provinceList, array_map('intval', array_column($this->getJson($discountUrl)->assertOk()->json('rules.0.RuleProvinces'), 'ProvinceID')));
        $this->putJson($discountUrl.'/rules/'.$discountRule, array_replace($edit, ['provinces' => []]))->assertOk();
        $this->getJson($discountUrl)->assertOk()->assertJsonPath('rules.0.RuleProvinces', []);
        $this->putJson($discountUrl.'/rules/'.$discountRule, $edit)->assertOk();
        $otherDraft = (int) $this->postJson('/commerce/discounts/documents', ['description' => $tag.' unrelated draft', 'startsOn' => $date])->assertOk()->json('DocumentID');
        $this->postJson("/commerce/discounts/documents/{$otherDraft}/rules", $conditions + ['version' => $fixed, 'appliesTo' => 'LINE', 'payment' => 'CASH'])->assertOk();
        $giftVersion = $this->postJson('/commerce/gifts/models', ['title' => $tag.' gift', 'method' => 'TIERED',
            'tiers' => [['min' => 3, 'max' => 5, 'gift' => 1], ['min' => 6, 'max' => 2147483647, 'gift' => 2]],
        ])->assertOk()->json('ModelVersionID');
        $giftUrl = "/commerce/gifts/documents/{$giftDoc}";
        $this->postJson($giftUrl.'/rules', $conditions + ['version' => $giftVersion, 'scope' => 'SINGLE', 'purchaseUnit' => $unit, 'giftProduct' => $products[0], 'giftUnit' => $unit])->assertOk();
        $this->postJson($giftUrl.'/rules', array_replace($conditions, ['priority' => 2, 'version' => $giftVersion, 'scope' => 'SINGLE', 'purchaseUnit' => $unit, 'giftProduct' => $products[0], 'giftUnit' => $unit]))->assertOk();
        foreach ($packIds as $giftUnit) {
            $this->postJson($giftUrl.'/rules', array_replace($conditions, ['version' => $giftVersion, 'scope' => 'SINGLE', 'purchaseUnit' => $unit, 'giftProduct' => $products[0], 'giftUnit' => $giftUnit]))->assertOk();
        }
        $items = [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 6], ['productId' => $products[1], 'unitId' => $unit, 'quantity' => 2]];
        $input = ['party' => $customer, 'date' => $date, 'payment' => 'CASH', 'items' => $items];
        $simulate = fn ($kind, $document, $extra = [], $payload = []) => $this->postJson('/commerce/order-simulator/calculate', array_replace($input, $payload, ['preview' => ['kind' => $kind, 'document' => $document] + $extra]))->assertOk()->json('previewGroups');
        $missing = $simulate('discount', $discountDoc);
        $this->assertFalse((bool) $missing[0]['result']['diagnostics'][0]['ProvinceOK']);
        $this->assertTrue((bool) $missing[0]['result']['diagnostics'][0]['ProvinceMissing']);
        $this->assertSame('0', $missing[0]['result']['summary']['LineDiscountRial']);
        $this->assertSame('5', $missing[1]['result']['summary']['LineDiscountRial']);
        $missingGift = $simulate('gift', $giftDoc);
        $this->assertFalse((bool) $missingGift[0]['result']['diagnostics'][0]['ProvinceOK']);
        $this->assertEmpty($missingGift[0]['result']['awards']);
        $primary = (int) $this->postJson('/crm/addresses', $address($locations[2]))->assertOk()->json('addressId');
        $this->postJson('/crm/addresses', $address($locations[0]))->assertOk();
        $excluded = $simulate('discount', $discountDoc, [], ['provinceId' => $locations[0]->ProvinceID]);
        $this->assertFalse((bool) $excluded[0]['result']['diagnostics'][0]['ProvinceOK']);
        $this->assertFalse((bool) $excluded[0]['result']['diagnostics'][0]['ProvinceMissing']);
        $this->postJson('/crm/addresses', $address($locations[1], $primary))->assertOk();
        $documents = [$discountUrl => $discountDoc, $giftUrl => $giftDoc];
        $created = [];
        $creator = implode(' ', array_filter([trim((string) $admin->FirstName), trim((string) $admin->LastName)])) ?: null;
        foreach ($documents as $url => $id) {
            $data = $this->getJson($url)->assertOk()->json();
            $created[$url] = $data['document']['CreatedAt'];
            $this->assertSame($creator, $data['document']['CreatedByFullName']);
            $this->assertNull($data['document']['ApprovedAt']);
            $this->assertNull($data['document']['ApprovedByFullName']);
            $this->assertSame($provinceList, array_map('intval', array_column($data['rules'][0]['RuleProvinces'], 'ProvinceID')));
            $this->putJson($url, $header)->assertOk();
            $this->getJson($url)->assertOk()->assertJsonPath('document.CreatedAt', $created[$url]);
            $dateQuery = http_build_query(['search' => $tag, 'createdFrom' => substr($created[$url], 0, 10),
                'createdThrough' => substr($created[$url], 0, 10), 'createdTime' => substr($created[$url], 11, 8), 'sort' => 'createdTime']);
            $rows = $this->getJson(dirname($url).'?'.$dateQuery)->assertOk()->json('items');
            $this->assertSame($created[$url], collect($rows)->firstWhere('DocumentID', $id)['CreatedAt']);
        }
        $draft = $simulate('discount', $discountDoc, ['rule' => $discountRule]);
        $all = $simulate('discount', $discountDoc);
        $this->assertSame($draft, $all);
        $this->assertNotContains($otherDraft, array_column($draft[0]['result']['discounts'], 'DocumentID'));
        $this->assertCount(2, $draft);
        $this->assertCount(3, $draft[0]['result']['diagnostics']);
        $this->assertSame('APPLIED', $draft[0]['result']['diagnostics'][0]['Evaluations'][0]['Outcome']);
        $this->assertSame('600', $draft[0]['result']['diagnostics'][0]['Evaluations'][0]['MatchedAmount']);
        $this->assertSame('120', $draft[0]['result']['summary']['LineDiscountRial']);
        foreach ([[$packIds[0], 2], [$packIds[1], 1]] as [$package, $quantity]) {
            $pack = $simulate('discount', $discountDoc, [], ['items' => [array_replace($items[0], ['unitId' => $package, 'quantity' => $quantity])]]);
            $this->assertSame($draft[0]['result']['summary'], $pack[0]['result']['summary']);
            $this->assertSame('6', $pack[0]['result']['diagnostics'][0]['Evaluations'][0]['MatchedQuantity']);
        }
        $this->assertSame('5', $draft[1]['result']['summary']['LineDiscountRial']);
        $appliedFixed = collect($draft[1]['result']['discounts'])->first(fn ($rule) => (int) $rule['DocumentID'] === $discountDoc && $rule['Kind'] === 'RIAL');
        $this->assertNotNull($appliedFixed);
        $this->assertSame('APPLIED', collect($draft[1]['result']['diagnostics'])->firstWhere('RuleID', $appliedFixed['RuleID'])['Evaluations'][0]['Outcome']);
        $this->assertFalse((bool) $draft[1]['result']['diagnostics'][0]['ProductConditions'][0]['SupplierOK']);
        $small = $simulate('discount', $discountDoc, [], ['items' => [array_replace($items[0], ['quantity' => 2])]]);
        $this->assertSame('MIN_QUANTITY', $small[0]['result']['diagnostics'][0]['Evaluations'][0]['Outcome']);
        $this->assertSame('DRAFT', $this->getJson($discountUrl)->assertOk()->json('document.Status'));
        $this->postJson('/commerce/order-simulator/calculate', $input + ['preview' => ['kind' => 'discount', 'document' => $discountDoc, 'rule' => 2147483647]])->assertNotFound();
        $this->postJson('/commerce/order-simulator/calculate', $input + ['preview' => ['kind' => 'gift', 'document' => 2147483647]])->assertNotFound();
        $buyer = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$buyer, $customer]);
        $this->actingAs(User::findOrFail($buyer));
        $this->getJson($discountUrl)->assertForbidden();
        $this->getJson(dirname($giftUrl))->assertForbidden();
        $checkout = ['payment' => 'CASH', 'items' => $items];
        $before = $this->postJson('/visitor/calculate', $checkout)->assertOk()->json('orders');
        $this->assertNotContains($discountDoc, array_column($before[0]['discounts'], 'DocumentID'));
        $this->assertNotContains($giftDoc, array_column($before[0]['awards'], 'DocumentID'));
        $this->postJson('/visitor/calculate', $checkout + ['PreviewDocumentID' => $discountDoc])->assertUnprocessable();
        $this->postJson('/commerce/order-simulator/calculate', $input + ['preview' => ['kind' => 'discount', 'document' => $discountDoc]])->assertForbidden();
        try {
            DB::selectResultSets('EXEC dbo.sp_ResolveCommerceDiscounts ?,?,?,?,?,?,NULL,?', [$buyer, $customer, $brands[0], $date, 'CASH', json_encode([array_replace($items[0], ['unitPrice' => '100'])]), $discountDoc]);
            $this->fail('A user without simulator permission accessed draft rules in SQL Server.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(51280, (int) $error->errorInfo[1]);
        }
        $this->actingAs($admin);
        try {
            DB::selectResultSets('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?,?,?', [2, $customer, $brands[0], $date, json_encode([$items[0]]), 'CASH', 'SHOP', $giftDoc]);
            $this->fail('A checkout channel accepted a preview document.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(51280, (int) $error->errorInfo[1]);
        }
        $this->postJson($discountUrl.'/status', ['status' => 'APPROVED'])->assertOk();
        $this->assertSame($draft, $simulate('discount', $discountDoc));
        $gift = $simulate('gift', $giftDoc);
        $this->assertSame('APPLIED', $gift[0]['result']['diagnostics'][0]['Evaluations'][0]['Outcome']);
        $this->assertSame('PRIORITY', collect($gift[0]['result']['diagnostics'])->firstWhere('Priority', 2)['Evaluations'][0]['Outcome']);
        $this->assertEqualsCanonicalizing([$unit, ...$packIds], array_column($gift[0]['result']['awards'], 'GiftUnitID'));
        $this->assertSame('2', $gift[0]['result']['awards'][0]['GiftQuantity']);
        $this->assertSame('DRAFT', $this->getJson($giftUrl)->assertOk()->json('document.Status'));
        $this->postJson($giftUrl.'/status', ['status' => 'APPROVED'])->assertOk();
        foreach ($created as $url => $timestamp) {
            $this->getJson($url)->assertOk()->assertJsonPath('document.CreatedAt', $timestamp);
        }

        $approved = $simulate('gift', $giftDoc);
        $this->assertSame($gift, $approved);
        $this->actingAs(User::findOrFail($buyer));
        $quote = $this->postJson('/visitor/calculate', $checkout)->assertOk()->json();
        $catalog = '/visitor/catalog?'.http_build_query(['search' => $tag]);
        $catalogItems = $this->getJson($catalog)->assertOk()->json('items');
        $eligibleBadges = collect($catalogItems)->firstWhere('ProductID', $products[0]);
        $this->assertTrue($eligibleBadges['HasGift']);
        $this->assertTrue($eligibleBadges['HasDiscount']);
        $this->getJson('/visitor/products/'.$products[0].'/offers')->assertOk()
            ->assertJsonFragment(['RuleID' => (string) $discountRule]);

        foreach ($gift as $previewGroup) {
            $brandId = $previewGroup['group']['BrandID'];
            $live = collect($quote['orders'])->first(fn ($row) => (int) $row['group']['BrandID'] === $brandId);
            foreach (['GrossRial','PayableRial','LineDiscountRial','OrderDiscountRial'] as $field) {
                $this->assertSame((int) $previewGroup['result']['summary'][$field], (int) $live['summary'][$field]);
            }
            $this->assertEquals(array_column($previewGroup['result']['awards'], 'GiftQuantity'), array_column($live['awards'], 'GiftQuantity'));
        }
        $this->postJson('/visitor/confirm', $checkout + ['quote' => $quote['quote'], 'requestId' => $quote['requestId'], 'preview' => ['kind' => 'discount', 'document' => $discountDoc]])->assertUnprocessable();
        $this->actingAs($admin)->postJson('/crm/addresses', $address($locations[2], $primary))->assertOk();
        $this->actingAs(User::findOrFail($buyer))->postJson('/visitor/confirm',
            $checkout + ['quote' => $quote['quote'], 'requestId' => $quote['requestId'], 'provinceId' => $locations[1]->ProvinceID])->assertConflict();
        $excludedQuote = $this->postJson('/visitor/calculate', $checkout + ['provinceId' => $locations[1]->ProvinceID])->assertOk()->json();
        $rejectedBadges = collect($this->getJson($catalog)->assertOk()->json('items'))->firstWhere('ProductID', $products[0]);
        $this->assertFalse($rejectedBadges['HasGift']);
        $this->assertFalse($rejectedBadges['HasDiscount']);
        $this->getJson('/visitor/products/'.$products[0].'/offers')->assertOk()
            ->assertJsonMissing(['RuleID' => (string) $discountRule]);

        $this->assertNotContains($discountDoc, array_column($excludedQuote['orders'][0]['discounts'], 'DocumentID'));
        $this->assertNotContains($giftDoc, array_column($excludedQuote['orders'][0]['awards'], 'DocumentID'));
        $this->actingAs($admin)->postJson('/crm/addresses', $address($locations[0], $primary))->assertOk();
        $this->actingAs(User::findOrFail($buyer));
        $this->postJson('/visitor/confirm', $checkout + ['quote' => $quote['quote'], 'requestId' => $quote['requestId']])->assertOk()->assertJsonCount(2, 'orders');

        $this->actingAs($admin);
        foreach ([$discountUrl => 'Discount', $giftUrl => 'Gift'] as $url => $kind) {
            $list = dirname($url);
            $approvedDoc = $this->getJson($url)->assertOk()->assertJsonPath('document.Status', 'APPROVED')
                ->assertJsonPath('document.ApprovedByFullName', $creator)->json('document');
            $this->assertNotEmpty($approvedDoc['ApprovedAt']);
            $this->postJson($url.'/status', ['status' => 'CANCELLED'])->assertOk();
            $this->getJson($url)->assertOk()->assertJsonPath('document.Status', 'CANCELLED')
                ->assertJsonPath('document.CreatedAt', $created[$url])
                ->assertJsonPath('document.CreatedByFullName', $creator)
                ->assertJsonPath('document.ApprovedAt', $approvedDoc['ApprovedAt'])
                ->assertJsonPath('document.ApprovedByFullName', $creator);

            $draftId = $this->postJson($list, array_replace($header, ['description' => $tag.' cancellation before approval']))
                ->assertOk()->json('DocumentID');
            $this->postJson($list.'/'.$draftId.'/status', ['status' => 'CANCELLED'])->assertOk();
            $this->getJson($list.'/'.$draftId)->assertOk()->assertJsonPath('document.Status', 'CANCELLED')
                ->assertJsonPath('document.ApprovedAt', null)->assertJsonPath('document.ApprovedByFullName', null);

            $stamp = $approvedDoc['ApprovedAt'];
            $filters = ['search' => $tag, 'statuses' => ['CANCELLED'], 'sort' => 'approvedTime',
                'createdBySearch' => $creator, 'approvedBySearch' => $creator,
                'approvedFrom' => substr($stamp, 0, 10), 'approvedThrough' => substr($stamp, 0, 10), 'approvedTime' => substr($stamp, 11, 8),
            ];
            $this->getJson($list.'?'.http_build_query($filters))->assertOk()->assertJsonPath('total', 1)
                ->assertJsonPath('items.0.ApprovedAt', $stamp)->assertJsonPath('items.0.ApprovedByFullName', $creator);
            $this->getJson($list.'?'.http_build_query(array_replace($filters, ['approvedBySearch' => $tag])))->assertOk()->assertJsonPath('total', 0);
            $this->getJson($list.'?'.http_build_query(['search' => $tag, 'statuses' => ['CANCELLED'], 'sort' => 'approved']))
                ->assertOk()->assertJsonPath('total', 2)->assertJsonPath('items.0.ApprovedAt', $stamp)
                ->assertJsonPath('items.1.ApprovedAt', null)->assertJsonPath('items.1.ApprovedByFullName', null);
            $legacy = DB::select("EXEC dbo.sp_GetCommerce{$kind}Documents 2");
            $blank = DB::select("EXEC dbo.sp_GetCommerce{$kind}Documents 2,1,20,?", ['   ']);
            $this->assertNotEmpty($legacy);
            $this->assertEquals($legacy, $blank);
        }
    }

    private function approveOffers(string $tag, int $product, int $unit, int $brand, array $provinces = []): void
    {
        $header = ['description' => $tag, 'startsOn' => now('Asia/Tehran')->toDateString()];
        $conditions = ['brand' => $brand, 'priority' => 1, 'active' => true, 'products' => [$product], 'types' => [], 'activities' => [], 'provinces' => $provinces];
        $version = $this->postJson('/commerce/gifts/models', [
            'title' => $tag, 'method' => 'TIERED', 'tiers' => [['min' => 3, 'max' => 2147483647, 'gift' => 1]],
        ])->assertOk()->json('ModelVersionID');
        $document = $this->postJson('/commerce/gifts/documents', $header)->assertOk()->json('DocumentID');
        $this->postJson("/commerce/gifts/documents/{$document}/rules", $conditions + [
            'version' => $version, 'scope' => 'SINGLE', 'purchaseUnit' => $unit, 'giftProduct' => $product, 'giftUnit' => $unit,
        ])->assertOk();
        $this->postJson("/commerce/gifts/documents/{$document}/status", ['status' => 'APPROVED'])->assertOk();

        $version = $this->postJson('/commerce/discounts/models', [
            'title' => $tag, 'method' => 'FIXED', 'kind' => 'RIAL', 'basis' => 'QUANTITY', 'tiers' => [['threshold' => 0, 'value' => 10]],
        ])->assertOk()->json('ModelVersionID');
        $document = $this->postJson('/commerce/discounts/documents', $header)->assertOk()->json('DocumentID');
        $this->postJson("/commerce/discounts/documents/{$document}/rules", $conditions + [
            'version' => $version, 'appliesTo' => 'LINE', 'payment' => 'CASH',
        ])->assertOk();
        $this->postJson("/commerce/discounts/documents/{$document}/status", ['status' => 'APPROVED'])->assertOk();
    }
}
