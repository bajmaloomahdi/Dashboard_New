<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CrmCommercialOperatorAccessTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    private function party(?string $role): int
    {
        return (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL',
            'officialName' => 'Visitor phase 2 '.bin2hex(random_bytes(6)),
            'commercialRole' => $role,
        ])->assertOk()->json('partyId');
    }

    private function relation(int $party, int $person, array $roles = []): int
    {
        return (int) $this->postJson('/crm/relations', [
            'partyId' => $party, 'personId' => $person, 'roleIds' => $roles,
        ])->assertOk()->json('relationId');
    }

    private function person(): int
    {
        $title = DB::selectOne('SELECT TOP (1) TitleID FROM dbo.CrmTitles WHERE IsActive=1 ORDER BY TitleID');

        return (int) $this->postJson('/crm/persons', [
            'titleId' => (int) $title->TitleID, 'firstName' => 'Visitor phase 2', 'lastName' => bin2hex(random_bytes(6)),
        ])->assertOk()->json('personId');
    }

    private function save(int $relation, bool $active, array $roles, ?string $version = null)
    {
        return $this->postJson("/crm/relations/{$relation}/commercial-access", [
            'active' => $active, 'allBrands' => true, 'roleIds' => $roles, 'partyBrandIds' => [], 'version' => $version,
        ]);
    }

    public function test_brand_deactivation_is_limited_to_the_relationship_and_preserves_existing_orders(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $customer = $this->party('CUSTOMER');
        $supplier = $this->party('SUPPLIER');
        $agents = [$this->party('SALES_AGENT'), $this->party('SALES_AGENT')];
        $tag = 'Brand lifecycle '.bin2hex(random_bytes(6));
        $brand = (int) $this->postJson('/crm/brands', ['name' => $tag])->assertOk()->json('brandId');
        $otherBrand = (int) $this->postJson('/crm/brands', ['name' => $tag.' other'])->assertOk()->json('brandId');
        $place = DB::selectOne('SELECT TOP(1) p.ProvinceID,co.CountyID,c.CityID FROM dbo.CrmProvinces p JOIN dbo.CrmCounties co ON co.ProvinceID=p.ProvinceID AND co.IsActive=1 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1 WHERE p.IsActive=1 ORDER BY p.ProvinceID,co.CountyID,c.CityID');
        $this->postJson('/crm/addresses', ['partyId' => $customer, 'addressTitleId' => (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1'),
            'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => $tag])->assertOk();
        $links = [];
        foreach ([$supplier, ...$agents] as $seller) {
            $links[$seller] = $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $brand,
                'relationship' => $seller === $supplier ? 'SUPPLIER' : 'SALES_AGENT', 'directSales' => $seller === $supplier,
                'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]]])->assertOk()->json();
        }
        $this->postJson("/crm/parties/{$agents[0]}/commercial-brands", ['brandId' => $otherBrand, 'relationship' => 'SALES_AGENT',
            'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]]])->assertOk();
        $product = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2', [$supplier, bin2hex(random_bytes(6)), $tag, (int) $links[$supplier]['partyBrandId']])->ProductID;
        $this->approveVisitorFixturePrice($product);
        $unit = (int) DB::scalar('SELECT PackagingTypeID FROM dbo.CommerceProductPackagingLevels WHERE ProductID=? AND Position=0', [$product]);
        $operators = [];
        foreach ($agents as $seller) {
            $relation = $this->relation($seller, $this->person());
            $account = $this->postJson("/crm/relations/{$relation}/commercial-account", ['active' => true, 'allBrands' => true,
                'roleIds' => [(int) DB::scalar("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='MARKETER'")], 'partyBrandIds' => [],
                'customerRule' => ['mode' => 'SELECTED', 'brands' => [], 'customers' => [$customer]],
                'username' => 'brand-lifecycle-'.bin2hex(random_bytes(6)), 'password' => bin2hex(random_bytes(16)),
            ])->assertOk()->json('account');
            $operators[$seller] = (int) $account['UserID'];
        }
        $buyer = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$buyer, $customer]);
        $marketUrl = "/crm/parties/{$customer}/customer-market";
        $policyUrl = "/crm/parties/{$customer}/purchase-policy";
        $this->postJson($marketUrl, ['brands' => [$brand], 'categories' => [], 'expectedBrands' => [], 'expectedCategories' => []])->assertOk();
        $this->postJson($policyUrl, ['restrictBrands' => true, 'restrictCategories' => false, 'brands' => [$brand], 'categories' => []])->assertOk();
        $policy = $this->getJson($policyUrl)->assertOk()->json();
        $this->postJson($marketUrl, ['brands' => [], 'categories' => [], 'expectedBrands' => [$brand], 'expectedCategories' => []])->assertOk();
        $this->getJson($policyUrl)->assertOk()->assertExactJson($policy);
        $catalog = '/visitor/catalog?'.http_build_query(['search' => $tag, 'party' => $customer]);
        $this->actingAs(User::findOrFail($buyer))->getJson('/visitor/catalog?'.http_build_query(['search' => $tag]))->assertOk()->assertJsonPath('total', 1);
        $input = ['party' => $customer, 'brand' => $brand, 'payment' => 'CASH', 'items' => [['productId' => $product, 'unitId' => $unit, 'quantity' => 1]]];
        $this->actingAs(User::findOrFail($operators[$agents[0]]))->getJson($catalog)->assertOk()->assertJsonPath('total', 1);
        $quote = $this->postJson('/visitor/calculate', $input)->assertOk()->json();
        $order = (int) $this->postJson('/visitor/confirm', $input + ['requestId' => $quote['requestId'], 'quote' => $quote['quote']])->assertOk()->json('orders.0.OrderID');
        $this->actingAs($admin);
        $agentUrl = "/crm/parties/{$agents[0]}/commercial-brands";
        $this->postJson($agentUrl.'/'.$links[$agents[0]]['partyBrandId'].'/delete', ['version' => $links[$agents[0]]['version']])->assertConflict()->assertJsonPath('message', 'این ارتباط به سوابق سفارش وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.');
        $disabled = $this->postJson($agentUrl, ['brandId' => $brand, 'relationship' => 'SALES_AGENT', 'active' => false, 'version' => $links[$agents[0]]['version']])->assertOk()->json('version');
        $this->assertSame([$otherBrand], array_map('intval', array_column(DB::select('SELECT BrandID FROM dbo.fn_CrmCommercialSalesBrands(?)', [$operators[$agents[0]]]), 'BrandID')));
        $this->actingAs(User::findOrFail($operators[$agents[0]]))->getJson($catalog)->assertOk()->assertJsonPath('total', 0);
        $this->postJson('/visitor/calculate', $input)->assertForbidden();
        $this->actingAs(User::findOrFail($operators[$agents[1]]))->getJson($catalog)->assertOk()->assertJsonPath('total', 1);
        $quote = $this->postJson('/visitor/calculate', $input)->assertOk()->json();
        $this->postJson('/visitor/confirm', $input + ['requestId' => $quote['requestId'], 'quote' => $quote['quote']])->assertOk();
        $this->actingAs($admin)->postJson($agentUrl, ['brandId' => $brand, 'relationship' => 'SALES_AGENT', 'active' => true, 'version' => $disabled])->assertOk();
        $this->actingAs(User::findOrFail($operators[$agents[0]]))->getJson($catalog)->assertOk()->assertJsonPath('total', 1);
        $this->actingAs($admin);
        $supplierUrl = "/crm/parties/{$supplier}/commercial-brands";
        $this->postJson($supplierUrl.'/'.$links[$supplier]['partyBrandId'].'/delete', ['version' => $links[$supplier]['version']])->assertConflict()->assertJsonPath('message', 'این ارتباط به کالاهای ثبت‌شده وابسته است. برای حفظ سوابق، ارتباط را غیرفعال کنید.');
        $off = $this->postJson($supplierUrl, ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'active' => false, 'version' => $links[$supplier]['version']])->assertOk()->json('version');
        $this->actingAs(User::findOrFail($buyer))->getJson('/visitor/catalog?'.http_build_query(['search' => $tag]))->assertOk()->assertJsonPath('total', 0);
        $this->getJson('/visitor/products/'.$product.'/offers')->assertNotFound();
        $this->assertSame(1, (int) DB::scalar('SELECT COUNT(*) FROM dbo.CommerceOrders WHERE OrderID=?', [$order]));
        $this->actingAs($admin)->postJson($supplierUrl, ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'active' => true, 'version' => $off])->assertOk();
        $this->actingAs(User::findOrFail($buyer))->getJson('/visitor/catalog?'.http_build_query(['search' => $tag]))->assertOk()->assertJsonPath('total', 1);
    }

    public function test_independent_account_permissions_and_multi_role_order_entry(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $actors = [];
        foreach (['view' => ['VISITOR_ACCOUNT_VIEW'], 'create' => ['VISITOR_ACCOUNT_CREATE'],
            'edit' => ['VISITOR_ACCOUNT_EDIT_ACCESS'], 'toggle' => ['VISITOR_ACCOUNT_TOGGLE_ACCESS'],
            'reset' => ['VISITOR_ACCOUNT_RESET_PASSWORD'], 'createActive' => ['VISITOR_ACCOUNT_CREATE', 'VISITOR_ACCOUNT_TOGGLE_ACCESS'],
            'crm' => ['CRM_MANAGE_PARTIES']] as $name => $codes) {
            $actors[$name] = $this->createUserWithoutRoles();
            $this->grantPermissionsTo($actors[$name], [...$codes, 'CRM_VIEW']);
        }
        $customer = $this->party('CUSTOMER');
        $customerPerson = $this->person();
        $customerRelation = $this->relation($customer, $customerPerson);
        $customerUrl = "/crm/relations/{$customerRelation}/commercial-account";
        $supplier = $this->party('SUPPLIER');
        $agent = $this->party('SALES_AGENT');
        $place = DB::selectOne('SELECT TOP(1) p.ProvinceID,co.CountyID,c.CityID FROM dbo.CrmProvinces p JOIN dbo.CrmCounties co ON co.ProvinceID=p.ProvinceID AND co.IsActive=1 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1 WHERE p.IsActive=1 ORDER BY p.ProvinceID,co.CountyID,c.CityID');
        $this->postJson('/crm/addresses', ['partyId' => $customer, 'addressTitleId' => (int) DB::scalar('SELECT MIN(AddressTitleID) FROM dbo.CrmAddressTitles WHERE IsActive=1'),
            'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID, 'addressText' => 'Independent visitor permission fixture'])->assertOk();
        $brand = (int) $this->postJson('/crm/brands', ['name' => 'Visitor permission '.bin2hex(random_bytes(6))])->assertOk()->json('brandId');
        $supplierLink = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]]])->assertOk()->json('partyBrandId');
        $this->postJson("/crm/parties/{$agent}/commercial-brands", ['brandId' => $brand, 'relationship' => 'SALES_AGENT',
            'areas' => [['provinceId' => (int) $place->ProvinceID, 'countyId' => null]]])->assertOk();
        $product = (int) DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2', [$supplier, bin2hex(random_bytes(6)), 'Visitor permission item', $supplierLink])->ProductID;
        $this->approveVisitorFixturePrice($product);
        $unit = (int) DB::scalar('SELECT PackagingTypeID FROM dbo.CommerceProductPackagingLevels WHERE ProductID=? AND Position=0', [$product]);
        $roleIds = array_map('intval', array_column(DB::select("SELECT Code,ContactRoleID FROM dbo.CrmContactRoles WHERE Code IN ('MARKETER','SALES_OPERATOR','PURCHASE_OPERATOR')"), 'ContactRoleID', 'Code'));
        $relations = [];
        foreach ([$supplier, $agent] as $seller) $relations[$seller] = $this->relation($seller, $this->person());

        $as = fn ($name) => $this->actingAs(User::findOrFail($actors[$name]));
        $credentials = ['username' => 'visitor-permission-'.bin2hex(random_bytes(6)), 'password' => bin2hex(random_bytes(16))];
        $base = ['active' => true, 'allBrands' => true, 'roleIds' => [], 'partyBrandIds' => []];
        foreach (['view', 'create', 'edit', 'toggle', 'reset', 'createActive', 'crm'] as $name) {
            $as($name)->get("/crm/parties/{$customer}")->assertOk()->assertInertia(fn ($page) => $page
                ->where('commercialAccountPermissions.view', $name === 'view')
                ->where('commercialAccountPermissions.create', in_array($name, ['create', 'createActive'], true))
                ->where('commercialAccountPermissions.edit', $name === 'edit')
                ->where('commercialAccountPermissions.toggle', in_array($name, ['toggle', 'createActive'], true))
                ->where('commercialAccountPermissions.reset', $name === 'reset'));
        }
        $as('crm')->getJson($customerUrl)->assertForbidden();
        $this->getJson($customerUrl.'/operation-context')->assertForbidden();
        $this->postJson($customerUrl, $base + $credentials)->assertForbidden();
        $as('view')->getJson($customerUrl)->assertOk()->assertJsonPath('account.UserID', null);
        $this->postJson($customerUrl, $base + $credentials)->assertForbidden();
        $as('create')->getJson($customerUrl)->assertForbidden();
        $this->getJson($customerUrl.'/operation-context')->assertOk()->assertJsonPath('account.UserName', null);
        $created = $this->postJson($customerUrl, $base + $credentials)->assertOk()->assertJsonPath('settings.IsActive', '0')->assertJsonPath('account.UserName', null)->json();
        $buyer = (int) $created['account']['UserID'];
        $this->assertSame([], DB::select('SELECT 1 FROM dbo.fn_VisitorCustomerScope(?)', [$buyer]));
        $this->grantPermissionsTo($buyer, ['CRM_VIEW']);

        $as('toggle')->getJson($customerUrl)->assertForbidden();
        $state = ['userId' => $buyer, 'editSettings' => false, 'version' => $created['settings']['AccessVersion']];
        $enabled = $this->postJson($customerUrl, $base + $state)->assertOk()->assertJsonPath('settings.IsActive', '1')->json();
        $this->assertSame($customer, (int) DB::scalar('SELECT PartyID FROM dbo.fn_VisitorCustomerScope(?)', [$buyer]));
        $disabled = $this->postJson($customerUrl, array_replace($base, ['active' => false]) + array_replace($state, ['version' => $enabled['settings']['AccessVersion']]))->assertOk()->assertJsonPath('settings.IsActive', '0')->json();
        $this->assertSame([], DB::select('SELECT 1 FROM dbo.fn_VisitorCustomerScope(?)', [$buyer]));
        $this->assertTrue((bool) User::findOrFail($buyer)->IsActive);
        $this->assertNotEmpty(DB::select('SELECT 1 FROM dbo.fn_UserHasPermission(?,?)', [$buyer, 'CRM_VIEW']));
        $this->postJson($customerUrl, $base + array_replace($state, ['version' => $disabled['settings']['AccessVersion']]))->assertOk();

        $as('view')->getJson($customerUrl)->assertOk()->assertJsonPath('account.UserName', $credentials['username']);
        $this->postJson($customerUrl.'/reset-password', ['userId' => $buyer])->assertForbidden();
        $as('reset')->getJson($customerUrl)->assertForbidden();
        $this->getJson($customerUrl.'/operation-context')->assertOk()->assertJsonPath('account.UserName', null);
        $this->postJson($customerUrl, $base + ['userId' => $buyer])->assertForbidden();
        $this->postJson($customerUrl.'/reset-password', ['userId' => $buyer])->assertOk()->assertHeader('Cache-Control', 'no-store, private');
        $this->assertTrue((bool) User::findOrFail($buyer)->MustChangePassword);

        $createdSellers = [];
        foreach ([$supplier, $agent] as $seller) {
            $url = '/crm/relations/'.$relations[$seller].'/commercial-account';
            $roles = [$roleIds['MARKETER'], $roleIds['SALES_OPERATOR']];
            if ($seller === $agent) $roles[] = $roleIds['PURCHASE_OPERATOR'];
            $login = ['username' => 'visitor-permission-'.bin2hex(random_bytes(6)), 'password' => bin2hex(random_bytes(16))];
            $payload = array_replace($base, ['roleIds' => $roles]) + $login + ['customerRule' => ['mode' => 'SELECTED', 'brands' => [], 'customers' => [$customer]]];
            $as('createActive')->postJson($url, $payload)->assertOk()->assertJsonPath('settings.IsActive', '1');
            $config = $this->getJson($url.'/operation-context')->assertOk()->json();
            $id = (int) $config['account']['UserID'];
            $this->assertEqualsCanonicalizing($roles, array_map('intval', array_column(array_filter($config['roles'], fn ($r) => (bool) $r['Selected']), 'ContactRoleID')));
            auth()->logout();
            $this->post('/visitor/login', ['UserName' => $login['username'], 'Password' => $login['password']])->assertRedirect('/visitor/app');
            $this->get('/visitor/app')->assertOk()->assertViewHas('boot', fn ($boot) => $boot['mode'] === 'operator');
            $order = ['payment' => 'CASH', 'party' => $customer, 'brand' => $brand, 'items' => [['productId' => $product, 'unitId' => $unit, 'quantity' => 1]]];
            $quote = $this->postJson('/visitor/calculate', $order)->assertOk()->json();
            $this->postJson('/visitor/confirm', $order + ['requestId' => $quote['requestId'], 'quote' => $quote['quote']])->assertOk()->assertJsonCount(1, 'orders');
            $createdSellers[$seller] = [$id, $config, $roles];
        }
        [$operator, $config, $roles] = $createdSellers[$supplier];
        $url = '/crm/relations/'.$relations[$supplier].'/commercial-account';
        $edit = ['userId' => $operator, 'active' => true, 'allBrands' => true, 'partyBrandIds' => [], 'roleIds' => [$roleIds['MARKETER']], 'version' => $config['settings']['AccessVersion'], 'editSettings' => true];
        $as('toggle')->postJson($url, $edit)->assertForbidden();
        $as('edit')->postJson($url, $edit)->assertOk();
        $updated = $this->getJson($url.'/operation-context')->assertOk()->json();
        $this->postJson($url, array_replace($edit, ['active' => false, 'version' => $updated['settings']['AccessVersion']]))->assertForbidden();
        $person = (int) $updated['account']['PersonID'];
        $as('crm')->postJson('/crm/relations', ['relationId' => $relations[$supplier], 'partyId' => $supplier, 'personId' => $person, 'roleIds' => $roles])->assertForbidden();
        $this->postJson('/crm/relations/'.$relations[$supplier].'/toggle')->assertForbidden();
        $this->postJson('/crm/relations/'.$relations[$supplier].'/commercial-access', ['active' => false, 'allBrands' => true, 'roleIds' => [], 'partyBrandIds' => [], 'version' => $updated['settings']['AccessVersion']])->assertForbidden();
        $this->postJson("/crm/parties/{$supplier}/people/{$person}/order-customers/rules", ['action' => 'SAVE', 'mode' => 'ALL', 'active' => true])->assertForbidden();

        foreach ([
            ['EXEC dbo.sp_Crm_GetCommercialUserAccount ?,?', [$actors['crm'], $relations[$supplier]], 51701],
            ['EXEC dbo.sp_Crm_SaveCommercialOperatorAccess ?,?,0,1,N\'[]\',N\'[]\',?', [$actors['crm'], $relations[$supplier], $updated['settings']['AccessVersion']], 51300],
            ['EXEC dbo.sp_Crm_ResetCommercialUserPassword ?,?,?,?', [$actors['view'], $relations[$supplier], $operator, 'invalid'], 51701],
            ['EXEC dbo.sp_Crm_SaveCommercialUserAccount ?,?,?,NULL,NULL,0,1,N\'[]\',N\'[]\',?', [$actors['view'], $relations[$supplier], $operator, $updated['settings']['AccessVersion']], 51701],
        ] as [$statement, $bindings, $code]) {
            try { DB::select($statement, $bindings); $this->fail('Unauthorized SQL operation succeeded.'); }
            catch (\Illuminate\Database\QueryException $error) { $this->assertSame($code, (int) $error->errorInfo[1]); }
        }
        $this->assertSame(1, (int) DB::scalar('SELECT IsActive FROM dbo.CrmCommercialOperatorAccess WHERE RelationID=?', [$relations[$supplier]]));
    }

    public function test_normal_relations_survive_activation_and_transfer_with_multiple_roles(): void
    {
        $this->actingAs(User::findOrFail(2));
        $person = $this->person();
        $seller1 = $this->relation($this->party('SALES_AGENT'), $person);
        $seller2 = $this->relation($this->party('SUPPLIER'), $person);
        $normal = [$this->relation($this->party(null), $person), $this->relation($this->party(null), $person)];
        $roles = array_map(fn ($row) => (int) $row->ContactRoleID, DB::select(
            "SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code IN ('MARKETER','SALES_OPERATOR')"
        ));
        $this->assertCount(2, $roles);

        $version = $this->save($seller1, true, $roles)->assertOk()->json('version');
        $this->assertMatchesRegularExpression('/^0x[0-9a-f]{16}$/i', $version);
        $this->getJson("/crm/relations/{$seller1}/commercial-access")->assertOk()
            ->assertJsonPath('settings.AccessVersion', $version);
        $this->getJson("/crm/relations/{$seller2}/commercial-access")->assertOk()
            ->assertJsonPath('settings.ActiveElsewhere', '1');
        $this->assertEqualsCanonicalizing($roles, array_map('intval', $this->getJson("/crm/relations/{$seller1}/roles")->assertOk()->json('roleIds')));

        $this->save($seller1, false, [], $version)->assertOk();
        $this->save($seller2, true, $roles)->assertOk();
        $this->assertSame([$seller2], array_map(fn ($row) => (int) $row->RelationID, DB::select(
            'SELECT RelationID FROM dbo.CrmCommercialOperatorAccess WHERE PersonID=? AND IsActive=1', [$person]
        )));
        foreach ([$seller1, $seller2, ...$normal] as $relation) {
            $this->assertSame(1, (int) DB::selectOne('SELECT IsActive FROM dbo.CrmPartyPersonRelations WHERE RelationID=?', [$relation])->IsActive);
        }
    }

    public function test_crm_manages_supplier_and_representative_accounts_without_adding_unrelated_access(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $supplier = $this->party('SUPPLIER');
        $agent = $this->party('SALES_AGENT');
        $brand = (int) $this->postJson('/crm/brands', [
            'name' => 'CRM account '.bin2hex(random_bytes(6)),
        ])->assertOk()->json('brandId');
        $supplierBrand = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
        ])->assertOk()->json('partyBrandId');
        $agentBrand = (int) $this->postJson("/crm/parties/{$agent}/commercial-brands", [
            'brandId' => $brand, 'relationship' => 'SALES_AGENT',
        ])->assertOk()->json('partyBrandId');
        $roles = array_column(DB::select("SELECT Code,ContactRoleID FROM dbo.CrmContactRoles
            WHERE Code IN ('SALES_OPERATOR','MARKETER','PURCHASE_OPERATOR')"), 'ContactRoleID', 'Code');
        $existing = $this->createUserWithoutRoles();
        $password = bin2hex(random_bytes(16));
        $this->post('/users', ['UserName' => 'internal-'.bin2hex(random_bytes(6)), 'Password' => $password])
            ->assertRedirect('/users')->assertSessionHasNoErrors();

        foreach (['SALES_OPERATOR', 'MARKETER', 'MARKETER', 'PURCHASE_OPERATOR'] as $scenario => $role) {
            $person = $this->person();
            $purchasing = $role === 'PURCHASE_OPERATOR';
            $relation = $this->relation($purchasing ? $agent : $supplier, $person);
            $url = "/crm/relations/{$relation}/commercial-account";
            $payload = ['active' => true, 'allBrands' => false, 'roleIds' => [(int) $roles[$role]],
                'partyBrandIds' => [$purchasing ? $agentBrand : $supplierBrand]];
            if ($scenario === 1) {
                DB::selectOne("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='INTERNAL',@CrmPersonID=?,@ModifyUser=2", [$existing, $person]);
                $hash = DB::scalar('SELECT PasswordHash FROM dbo.Users WHERE UserID=?', [$existing]);
                $result = $this->postJson($url, $payload + ['userId' => $existing])->assertOk()->json();
                $this->assertSame($existing, (int) $result['account']['UserID']);
                $this->assertSame($hash, DB::scalar('SELECT PasswordHash FROM dbo.Users WHERE UserID=?', [$existing]));
                $this->assertSame('INTERNAL', DB::scalar('SELECT UserType FROM dbo.Users WHERE UserID=?', [$existing]));
            } else {
                $username = 'operator-'.bin2hex(random_bytes(6));
                $credentials = compact('username', 'password');
                if (!$purchasing) {
                    $this->postJson($url, array_replace($payload, ['partyBrandIds' => [$agentBrand]]) + $credentials)
                        ->assertUnprocessable();
                    $this->assertFalse(User::where('UserName', $username)->exists());
                }
                $result = $this->postJson($url, $payload + $credentials)->assertOk()->json();
            }
            $id = (int) $result['account']['UserID'];
            $this->actingAs(User::findOrFail($id));
            $this->get('/visitor/app')->assertOk()->assertViewHas('boot', function ($boot) use ($purchasing, $brand) {
                return $boot['mode'] === 'operator'
                    && array_column($boot[$purchasing ? 'purchaseBrands' : 'brands'], 'BrandID') === [$brand];
            });
            $this->getJson($url)->assertForbidden();
            $this->get('/users')->assertForbidden();
            $this->actingAs($admin);
            if ($purchasing) {
                $reset = $this->postJson($url.'/reset-password', ['userId' => $id])->assertOk()
                    ->assertHeader('Cache-Control', 'no-store, private')->json('temporaryPassword');
                $this->assertMatchesRegularExpression('/^[a-f0-9]{32}$/', $reset);
                $this->assertTrue((bool) User::findOrFail($id)->MustChangePassword);
                auth()->logout();
                $this->post('/visitor/login', ['UserName' => $result['account']['UserName'], 'Password' => $reset])
                    ->assertRedirect(route('profile.change-password'));
            }
        }
    }

    public function test_user_without_crm_management_cannot_read_or_save_operator_access(): void
    {
        $this->actingAs(User::findOrFail($this->permissionlessUser()));
        $this->getJson('/crm/relations/1/commercial-access')->assertForbidden();
        $this->save(1, true, [1])->assertForbidden();
    }

    public function test_supplier_brand_requires_direct_sales_and_roles_do_not_grant_user_permissions(): void
    {
        $this->actingAs(User::findOrFail(2));
        $person = $this->person();
        $supplier = $this->party('SUPPLIER');
        $relation = $this->relation($supplier, $person);
        $brand = (int) $this->postJson('/crm/brands', [
            'name' => 'Visitor phase 2 '.bin2hex(random_bytes(6)),
        ])->assertOk()->json('brandId');
        $relationship = ['brandId' => $brand, 'relationship' => 'SUPPLIER'];
        $brandUrl = "/crm/parties/{$supplier}/commercial-brands";
        $version = $this->postJson($brandUrl, $relationship)->assertOk()->json('version');
        $actor = $this->permissionlessUser();
        DB::statement('EXEC dbo.sp_SetUserCrmLink @UserID=?, @UserType=?, @CrmPersonID=?, @CrmPartyID=NULL, @ModifyUser=?',
            [$actor, 'PERSON', $person, 2]);
        $role = (int) DB::selectOne("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='101'")->ContactRoleID;
        $this->save($relation, true, [$role])->assertOk();
        $scope = fn () => DB::select('SELECT BrandID FROM dbo.fn_CrmCommercialSalesBrands(?)', [$actor]);
        $this->assertSame([], $scope());
        $this->postJson($brandUrl, $relationship + ['version' => $version, 'directSales' => true])->assertOk();
        $this->assertSame([$brand], array_map(fn ($row) => (int) $row->BrandID, $scope()));
        foreach (['COMMERCE_ORDERS_VIEW_ALL', 'COMMERCE_PRICING_VIEW', 'COMMERCE_GIFT_VIEW', 'COMMERCE_DISCOUNT_VIEW'] as $permission) {
            $this->assertSame([], DB::select('SELECT 1 FROM dbo.fn_UserHasPermission(?,?)', [$actor, $permission]));
        }
        DB::update('UPDATE dbo.Users SET IsActive=0 WHERE UserID=?', [$actor]);
        $this->assertSame([], $scope());
    }

    public function test_customer_lookup_intersects_selected_brand_seller_and_primary_address(): void
    {
        $this->actingAs(User::findOrFail(2));
        $person = $this->person();
        $seller = $this->party('SALES_AGENT');
        $relation = $this->relation($seller, $person);
        $places = DB::select(
            'SELECT p.ProvinceID, place.CountyID, place.CityID FROM dbo.CrmProvinces p
             CROSS APPLY (SELECT TOP(1) co.CountyID,c.CityID FROM dbo.CrmCounties co
                 JOIN dbo.CrmCities c ON c.CountyID=co.CountyID AND c.IsActive=1
                 WHERE co.ProvinceID=p.ProvinceID AND co.IsActive=1 ORDER BY co.CountyID,c.CityID) place
             WHERE p.IsActive=1 ORDER BY p.ProvinceID'
        );
        $this->assertGreaterThanOrEqual(2, count($places));
        $addressTitle = DB::selectOne('SELECT TOP (1) AddressTitleID FROM dbo.CrmAddressTitles WHERE IsActive=1 ORDER BY AddressTitleID');
        $this->assertNotNull($addressTitle);
        $inside = $this->party('CUSTOMER');
        $outside = $this->party('CUSTOMER');
        $missing = $this->party('CUSTOMER');
        foreach ([$inside => $places[0], $outside => $places[1]] as $customer => $place) {
            $this->postJson('/crm/addresses', [
                'partyId' => $customer, 'addressTitleId' => (int) $addressTitle->AddressTitleID,
                'provinceId' => (int) $place->ProvinceID, 'countyId' => (int) $place->CountyID, 'cityId' => (int) $place->CityID,
                'addressText' => 'Visitor phase 2 fixture',
            ])->assertOk();
        }

        $brandIds = $links = [];
        $supplier = $this->party('SUPPLIER');
        $products = $barcodes = [];
        for ($i = 0; $i < 2; $i++) {
            $brandIds[] = $brand = (int) $this->postJson('/crm/brands', [
                'name' => 'Visitor phase 2 '.bin2hex(random_bytes(6)),
            ])->assertOk()->json('brandId');
            $links[] = (int) $this->postJson("/crm/parties/{$seller}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SALES_AGENT',
                'areas' => [['provinceId' => (int) $places[$i]->ProvinceID, 'countyId' => null]],
            ])->assertOk()->json('partyBrandId');
            $supplierLink = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER',
            ])->assertOk()->json('partyBrandId');
            $barcodes[] = $barcode = (string) random_int(1000000000000, 9999999999999);
            $products[] = (int) DB::selectOne(
                'EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,?,NULL,?,NULL,1,2',
                [$supplier, bin2hex(random_bytes(6)), 'Visitor phase 2 item', $barcode, $supplierLink]
            )->ProductID;
        }
        $actor = $this->permissionlessUser();
        DB::statement('EXEC dbo.sp_SetUserCrmLink @UserID=?, @UserType=?, @CrmPersonID=?, @CrmPartyID=NULL, @ModifyUser=?',
            [$actor, 'PERSON', $person, 2]);
        $salesRole = (int) DB::selectOne("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='SALES_OPERATOR'")->ContactRoleID;
        $this->postJson("/crm/relations/{$relation}/commercial-access", [
            'active' => true, 'allBrands' => false, 'roleIds' => [$salesRole], 'partyBrandIds' => [$links[0]],
        ])->assertOk();

        $this->assertSame([$brandIds[0]], array_map(fn ($row) => (int) $row->BrandID, DB::select(
            'SELECT BrandID FROM dbo.fn_CrmCommercialSalesBrands(?)', [$actor]
        )));
        DB::insert("INSERT dbo.CrmOrderCustomerRules(CrmPersonID,BrandID,ScopeSupplierPartyID,AccessMode,IsActive,CreatedBy)
            VALUES(?,?,NULL,'ALL',1,2)", [$person, $brandIds[0]]);
        $lookup = fn (int $party, ?int $brand = null) => DB::select(
            'EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=?, @BrandID=?, @PartyID=?', [$actor, $brand, $party]
        );
        $this->assertSame([], $lookup($inside), 'An unscoped legacy rule must not grant access.');
        $legacy = (int) DB::selectOne(
            'SELECT RuleID FROM dbo.CrmOrderCustomerRules WHERE CrmPersonID=? AND BrandID=?', [$person, $brandIds[0]]
        )->RuleID;
        $this->postJson("/crm/parties/{$seller}/people/{$person}/order-customers/rules", [
            'action' => 'ASSIGN', 'rule' => $legacy,
        ])->assertOk();
        $this->assertSame($seller, (int) DB::selectOne(
            'SELECT ScopeSupplierPartyID FROM dbo.CrmOrderCustomerRules WHERE RuleID=?', [$legacy]
        )->ScopeSupplierPartyID);

        $this->postJson("/crm/parties/{$seller}/people/{$person}/order-customers/rules", [
            'action' => 'SAVE', 'mode' => 'ALL', 'active' => true, 'brands' => [],
        ])->assertOk();
        $this->assertSame([$inside], array_map(fn ($row) => (int) $row->PartyID, $lookup($inside)));
        $this->assertSame([], $lookup($outside));
        $this->assertSame([], $lookup($missing));
        $this->assertSame([], $lookup($inside, $brandIds[1]));
        [$visibleBrands, , $visibleItems] = DB::selectResultSets(
            'EXEC dbo.sp_GetCommerceMarketerCheckoutOptions @Actor=?', [$actor]
        );
        $this->assertSame([$brandIds[0]], array_map(fn ($row) => (int) $row->BrandID, $visibleBrands));
        $this->assertSame([$products[0]], array_map(fn ($row) => (int) $row->ProductID, $visibleItems));

        $unit = (int) DB::selectOne(
            'SELECT PackagingTypeID FROM dbo.CommerceProductPackagingLevels WHERE ProductID=? AND Position=0', [$products[0]]
        )->PackagingTypeID;
        $basket = fn (int $product) => json_encode([['productId' => $product, 'unitId' => $unit, 'quantity' => 1]], JSON_THROW_ON_ERROR);
        $checkout = fn (int $product, int $customer) => DB::selectResultSets(
            "EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel='MARKETER'",
            [$actor, $basket($product), $customer]
        );
        [$groups] = $checkout($products[0], $inside);
        $this->assertSame($seller, (int) $groups[0]->OperationalSellerPartyID);
        $this->assertSame($supplier, (int) $groups[0]->SupplierPartyID);
        $submission = [[
            'group' => $groups[0], 'summary' => ['PayableRial' => '100'],
            'items' => json_decode($basket($products[0]), true, flags: JSON_THROW_ON_ERROR), 'awards' => [],
        ]];
        $saveCheckout = function (string $requestId, array $groups) use ($actor, $inside) {
            $sets = DB::selectResultSets(
                "EXEC dbo.sp_SaveCommerceCheckout @Actor=?, @RequestID=?, @InputHash=?, @Channel='MARKETER',
                 @Party=?, @Payment='CASH', @Notes=NULL, @Orders=?",
                [$actor, $requestId, hash('sha256', $requestId), $inside, json_encode($groups, JSON_THROW_ON_ERROR)]
            );
            $this->assertCount(1, $sets[0]);
            $this->assertSame(hash('sha256', $requestId), $sets[0][0]->InputHash);
            return DB::selectResultSets('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?', [$actor, $requestId])[0];
        };
        $requestId = (string) \Illuminate\Support\Str::uuid();
        $receipt = $saveCheckout($requestId, $submission);
        $this->assertCount(1, $receipt);
        $this->assertSame($seller, (int) DB::selectOne(
            'SELECT OperationalSellerPartyID FROM dbo.CommerceCheckoutSubmissions WHERE ActorUserID=? AND RequestID=?',
            [$actor, $requestId]
        )->OperationalSellerPartyID);
        $this->assertSame($receipt[0]->OrderID, $saveCheckout($requestId, $submission)[0]->OrderID);
        $orders = DB::select("EXEC dbo.sp_GetCommerceConfirmedOrders @Actor=?,@Mode='SUPPLIER'", [$actor]);
        $this->assertSame([$receipt[0]->OrderID], array_column($orders, 'OrderID'));
        $this->assertSame([], DB::select("EXEC dbo.sp_GetCommerceConfirmedOrders @Actor=?,@Mode='SUPPLIER'", [
            $this->createUserWithoutRoles(),
        ]));
        $forged = $submission;
        $forged[0]['group'] = (object) ((array) $groups[0]);
        $forged[0]['group']->OperationalSellerPartyID = $supplier;
        try {
            $saveCheckout((string) \Illuminate\Support\Str::uuid(), $forged);
            $this->fail('A mismatched seller was accepted by checkout persistence.');
        } catch (\Illuminate\Database\QueryException $error) {
            $this->assertSame(51335, (int) $error->errorInfo[1]);
        }
        foreach ([[$products[1], $inside, 51335], [$products[0], $outside, 51330]] as [$product, $customer, $code]) {
            try {
                $checkout($product, $customer);
                $this->fail('Out-of-scope checkout was allowed.');
            } catch (\Illuminate\Database\QueryException $error) {
                $this->assertSame($code, (int) $error->errorInfo[1]);
            }
        }

        $this->approveVisitorFixturePrice($products[0]);
        $this->assertVisitorScope($actor, $seller, $brandIds, $products, $unit, $inside, $outside, (string) $receipt[0]->OrderID,
            $relation, $salesRole, $links[0], $barcodes[0]);
        $this->actingAs(User::findOrFail(2));

        $rules = "/crm/parties/{$seller}/people/{$person}/order-customers/rules";
        $allRules = DB::select("SELECT RuleID FROM dbo.CrmOrderCustomerRules WHERE CrmPersonID=? AND AccessMode='ALL'", [$person]);
        foreach ($allRules as $rule) {
            $this->postJson($rules, ['action' => 'TOGGLE', 'rule' => (int) $rule->RuleID, 'active' => false])->assertOk();
        }
        $classification = DB::selectOne(
            'SELECT TOP(1) a.PartyTypeID,a.ActivityID FROM dbo.CrmActivities a
             JOIN dbo.CrmPartyTypes t ON t.PartyTypeID=a.PartyTypeID AND t.IsActive=1
             WHERE a.IsActive=1 ORDER BY a.ActivityID'
        );
        $this->assertNotNull($classification);
        $type = (int) $classification->PartyTypeID;
        $activity = (int) $classification->ActivityID;
        $this->postJson($rules, [
            'action' => 'SAVE', 'mode' => 'CLASSIFIED', 'active' => true, 'brands' => [],
            'types' => [$type], 'activities' => [$activity],
        ])->assertOk();
        $row = $this->postJson('/crm/classifications', ['partyId' => $inside, 'partyTypeId' => $type])->assertOk();
        $this->assertSame([], $lookup($inside), 'A matching type without the configured activity is insufficient.');
        $this->postJson('/crm/classifications', [
            'classificationId' => (int) $row->json('classificationId'), 'partyId' => $inside,
            'partyTypeId' => $type, 'activityId' => $activity,
        ])->assertOk();
        $this->assertSame([$inside], array_map(fn ($eligible) => (int) $eligible->PartyID, $lookup($inside)));
        $classified = (int) DB::selectOne(
            "SELECT RuleID FROM dbo.CrmOrderCustomerRules WHERE CrmPersonID=? AND AccessMode='CLASSIFIED'", [$person]
        )->RuleID;
        // Isolate each dimension on the same rolled-back fixture; these rows never belong to real rules.
        DB::delete('DELETE FROM dbo.CrmOrderCustomerRuleTypes WHERE RuleID=? AND PartyTypeID=?', [$classified, $type]);
        $this->assertSame([$inside], array_map(fn ($eligible) => (int) $eligible->PartyID, $lookup($inside)));
        DB::delete('DELETE FROM dbo.CrmOrderCustomerRuleActivities WHERE RuleID=? AND ActivityID=?', [$classified, $activity]);
        $this->postJson($rules, [
            'action' => 'SAVE', 'mode' => 'CLASSIFIED', 'active' => true, 'brands' => [], 'types' => [$type],
        ])->assertOk();
        $this->assertSame([$inside], array_map(fn ($eligible) => (int) $eligible->PartyID, $lookup($inside)));
        $this->postJson($rules, ['action' => 'TOGGLE', 'rule' => $classified, 'active' => false])->assertOk();
        $this->postJson($rules, [
            'action' => 'SAVE', 'mode' => 'SELECTED', 'active' => true, 'brands' => [],
            'customers' => [$inside, $outside],
        ])->assertOk();
        $this->assertSame([$inside], array_map(fn ($eligible) => (int) $eligible->PartyID, $lookup($inside)));
        $this->assertSame([], $lookup($outside), 'Explicit customer selection must not bypass territory.');

        $commercialLink = collect($this->getJson("/crm/parties/{$seller}/commercial-brands")->assertOk()->json('items'))
            ->first(fn ($item) => (int) $item['BrandID'] === $brandIds[1]);
        $this->postJson("/crm/parties/{$seller}/commercial-brands", [
            'brandId' => $brandIds[1], 'relationship' => 'SALES_AGENT', 'version' => $commercialLink['CommercialVersion'],
            'areas' => [['provinceId' => (int) $places[0]->ProvinceID, 'countyId' => null]],
        ])->assertOk();
        $version = $this->getJson("/crm/relations/{$relation}/commercial-access")->assertOk()->json('settings.AccessVersion');
        $this->postJson("/crm/relations/{$relation}/commercial-access", [
            'active' => true, 'allBrands' => true, 'roleIds' => [$salesRole], 'partyBrandIds' => [], 'version' => $version,
        ])->assertOk();
        $roleId = (int) DB::scalar('SELECT RoleID FROM dbo.UserRoles WHERE UserID=? AND IsActive=1', [$actor]);
        $menu = (string) DB::scalar('SELECT MenuID FROM dbo.Menu WHERE Url=?', ['/commerce/checkout']);
        $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=2', [$roleId, $menu])->Success);
        $this->approveVisitorFixturePrice($products[1]);
        $category = fn (?int $parent) => (int) DB::selectOne(
            'EXEC dbo.sp_Crm_SaveProductCategory NULL, ?, ?, 0, 2',
            [$parent, 'Visitor test '.bin2hex(random_bytes(6))]
        )->ProductCategoryID;
        $root = $category(null);
        $parent = $category($root);
        $leafIds = [$category($parent), $category($parent)];
        $unusedLeaf = $category($parent);
        foreach ($products as $index => $product) {
            DB::update('UPDATE dbo.CommerceProducts SET ProductCategoryID=? WHERE ProductID=?', [$leafIds[$index], $product]);
        }
        $this->actingAs(User::findOrFail($actor));
        $query = fn (array $scope): string => '/visitor/catalog?'.http_build_query($scope);
        $base = ['brand' => $brandIds[0], 'party' => $inside];
        $result = $this->getJson($query($base + ['brands' => $brandIds]))->assertOk()->assertJsonPath('total', 2)->json();
        $this->assertEqualsCanonicalizing($brandIds, array_column($result['items'], 'BrandID'));
        $this->getJson($query($base + ['brands' => [$brandIds[1]]]))->assertOk()->assertJsonPath('items.0.ProductID', $products[1]);
        $this->getJson($query($base + ['brands' => [2147483647]]))->assertForbidden();
        $this->getJson('/visitor/customers?'.http_build_query(['brand' => $brandIds[0], 'search' => (string) $inside]))
            ->assertOk()->assertJsonCount(1)->assertJsonPath('0.CustomerCode', (string) $inside);

        $this->getJson('/visitor/customers?search='.$inside)
            ->assertOk()->assertJsonCount(1)->assertJsonPath('0.CustomerCode', (string) $inside);
        $first = ['party' => $inside, 'size' => 1];
        $facets = $this->getJson($query($first))->assertOk()->assertJsonPath('total', 2)
            ->assertJsonCount(1, 'items')->assertJsonCount(4, 'categoryOptions')->json('categoryOptions');
        $this->assertEqualsCanonicalizing([$root, $parent, ...$leafIds], array_column($facets, 'ProductCategoryID'));
        $this->assertSame($root, collect($facets)->firstWhere('ProductCategoryID', $parent)['ParentCategoryID']);
        $this->assertEqualsCanonicalizing($brandIds, collect($facets)->firstWhere('ProductCategoryID', $parent)['BrandIDs']);
        $this->assertSame([$brandIds[1]], collect($facets)->firstWhere('ProductCategoryID', $leafIds[1])['BrandIDs']);
        $this->getJson($query($first + ['brands' => [$brandIds[1]], 'categories' => [$parent]]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonPath('items.0.ProductID', $products[1]);
        $this->getJson($query($first + ['brands' => [$brandIds[1]], 'categories' => [$leafIds[0]]]))
            ->assertOk()->assertJsonPath('total', 0);

        $this->actingAs(User::findOrFail(2));
        $rows = collect($this->getJson('/crm/product-categories-list')->assertOk()->json('items'))->keyBy('ProductCategoryID');
        foreach ([$parent, $leafIds[0]] as $hidden) {
            $row = $rows->get($hidden);
            $this->postJson('/crm/product-categories', [
                'productCategoryId' => $hidden, 'displayName' => $row['DisplayName'], 'parentCategoryId' => $row['ParentCategoryID'],
                'showInShopAndVisitor' => false, 'expectedVersion' => $row['CategoryVersion'],
            ])->assertOk();
        }
        $shop = $this->getJson('/shop/catalog?'.http_build_query(['brands' => [$brandIds[0]], 'categories' => [$root]]))
            ->assertOk()->assertJsonPath('total', 1);
        $this->assertSame($products[0], (int) $shop->json('items.0.ProductID'));
        $this->assertSame([$root], array_map('intval', array_column($shop->json('categories'), 'ProductCategoryID')));
        $direct = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$direct, $inside]);
        $this->actingAs(User::findOrFail($direct));
        $directCatalog = $this->getJson($query(['brands' => [$brandIds[0]], 'categories' => [$root]]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonPath('items.0.ProductID', $products[0]);
        $this->assertSame([$root], array_map('intval', array_column($directCatalog->json('categories'), 'ProductCategoryID')));
        $this->actingAs(User::findOrFail($actor));
        $facets = collect($this->getJson($query($first + ['categories' => [$root]]))
            ->assertOk()->assertJsonPath('total', 2)->json('categoryOptions'))->keyBy('ProductCategoryID');
        $this->assertEqualsCanonicalizing([$root, $leafIds[1]], $facets->keys()->all());
        $this->assertSame($root, $facets[$leafIds[1]]['ParentCategoryID']);
        $this->getJson($query($first + ['brands' => [$brandIds[0]], 'categories' => [$root]]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonPath('items.0.ProductID', $products[0]);
        $this->getJson($query($first + ['search' => $barcodes[0]]))->assertOk()->assertJsonPath('total', 0);
        $this->getJson($query(['party' => $outside]))->assertForbidden();
        $this->getJson($query($first + ['brands' => [2147483647]]))->assertForbidden();

        // The real catalog, direct group validation and account form share the same category policy.
        $agentPolicy = "/crm/parties/{$seller}/agent-category-policy";
        $operatorPolicy = "/crm/relations/{$relation}/commercial-access";
        $this->actingAs(User::findOrFail(2));
        $agentVersion = $this->getJson($agentPolicy)->assertOk()->assertJsonPath('categories', [])->json('version');
        $this->postJson($agentPolicy, ['categories' => [$parent], 'version' => $agentVersion])->assertOk();
        $agentVersion = $this->getJson($agentPolicy)->assertOk()->json('version');
        $operatorVersion = $this->getJson($operatorPolicy)->assertOk()->json('settings.AccessVersion');
        $operatorInput = ['active' => true, 'allBrands' => true, 'roleIds' => [$salesRole], 'partyBrandIds' => []];
        $this->postJson($operatorPolicy, $operatorInput + ['categoryIds' => [$leafIds[1]], 'version' => $operatorVersion])->assertOk();
        $this->actingAs(User::findOrFail($actor));
        $this->getJson($query($first))->assertOk()->assertJsonPath('total', 1)
            ->assertJsonPath('items.0.ProductID', $products[1])->assertJsonCount(1, 'brands')
            ->assertJsonPath('brands.0.BrandID', $brandIds[1]);
        $this->postJson('/visitor/calculate', ['party' => $inside, 'payment' => 'CASH', 'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]]])->assertForbidden();
        $this->actingAs(User::findOrFail(2));
        $operatorVersion = $this->getJson($operatorPolicy)->assertOk()->json('settings.AccessVersion');
        $this->postJson($operatorPolicy, $operatorInput + ['version' => $operatorVersion])->assertOk();
        $this->assertSame([$leafIds[1]], array_map('intval', array_column(DB::select('SELECT ProductCategoryID FROM dbo.CrmCommercialOperatorAllowedCategories WHERE RelationID=?', [$relation]), 'ProductCategoryID')));
        $this->postJson($agentPolicy, ['categories' => [$leafIds[0]], 'version' => $agentVersion])->assertOk();
        $this->actingAs(User::findOrFail($actor));
        $this->getJson($query($first))->assertOk()->assertJsonPath('total', 0)->assertJsonCount(0, 'brands')->assertJsonCount(0, 'categories');
        $this->actingAs(User::findOrFail(2));
        $this->postJson($agentPolicy, ['categories' => [], 'version' => $agentVersion])->assertConflict();
        $agentVersion = $this->getJson($agentPolicy)->assertOk()->json('version');
        $this->postJson($agentPolicy, ['categories' => [2147483647], 'version' => $agentVersion])->assertUnprocessable();
        $this->postJson($agentPolicy, ['categories' => [$unusedLeaf], 'version' => $agentVersion])->assertOk();
        $this->assertSame(0, (int) DB::selectOne("EXEC dbo.sp_Crm_DeleteRecord 'PRODUCT_CATEGORY',?,2", [$unusedLeaf])->Success);
        $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_Crm_ToggleProductCategoryActive ?,2', [$unusedLeaf])->Success);
        $this->actingAs(User::findOrFail($actor));
        $this->getJson($query($first))->assertOk()->assertJsonPath('total', 0)->assertJsonCount(0, 'brands');
        $this->actingAs(User::findOrFail(2));
        $agentVersion = $this->getJson($agentPolicy)->assertOk()->assertJsonPath('categories', [$unusedLeaf])->json('version');
        $this->postJson($agentPolicy, ['categories' => [], 'version' => $agentVersion])->assertOk();
        $operatorVersion = $this->getJson($operatorPolicy)->assertOk()->json('settings.AccessVersion');
        $this->postJson($operatorPolicy, $operatorInput + ['categoryIds' => [], 'version' => $operatorVersion])->assertOk();
        $this->actingAs(User::findOrFail($actor));
        $this->getJson($query($first))->assertOk()->assertJsonPath('total', 2)->assertJsonCount(2, 'brands');

        $multiBrand = ['party' => $inside, 'payment' => 'CASH', 'items' => array_map(
            fn ($product) => ['productId' => $product, 'unitId' => $unit, 'quantity' => 1], $products,
        )];
        $quote = $this->postJson('/visitor/calculate', $multiBrand)->assertOk()->assertJsonCount(2, 'orders')->json();
        $confirm = $multiBrand + ['quote' => $quote['quote'], 'requestId' => $quote['requestId']];
        $receipt = $this->postJson('/visitor/confirm', $confirm)->assertOk()->assertJsonCount(1, 'orders')->json('orders');
        $this->assertSame(array_column($receipt, 'OrderID'),
            array_column($this->postJson('/visitor/confirm', $confirm)->assertOk()->json('orders'), 'OrderID'));

        $ownId = $receipt[0]['OrderID'];
        $history = fn (array $filters) => $this->getJson('/visitor/orders?'.http_build_query(['page' => 1] + $filters));
        $row = $history(['search' => $ownId, 'status' => 'PENDING'])->assertOk()->assertJsonPath('total', 1)
            ->assertJsonPath('orders.0.OrderID', $ownId)->assertJsonPath('orders.0.CustomerCode', (string) $inside)
            ->assertJsonPath('orders.0.ItemCount', 2)->assertJsonPath('orders.0.Status', 'PENDING')
            ->assertJsonCount(2, 'orders.0.details.segments')->json('orders.0');
        $history(['search' => $ownId, 'status' => 'CONFIRMED'])->assertOk()
            ->assertJsonPath('orders.0.Status', 'PENDING');
        $this->assertEqualsCanonicalizing($brandIds, array_map('intval', array_map(
            fn ($segment) => $segment['group']['BrandID'], $row['details']['segments']
        )));
        $this->assertSame($seller, (int) DB::scalar('SELECT OperationalSellerPartyID FROM dbo.CommerceOrders WHERE OrderID=?', [$ownId]));
        $this->getJson('/visitor/orders/'.$ownId.'/repeat?'.http_build_query($base))->assertOk()->assertJsonCount(2);
        $day = substr($row['CreatedAt'], 0, 10);
        $history(['search' => $row['CustomerName'], 'from' => $day, 'through' => $day])->assertOk()
            ->assertJsonFragment(['OrderID' => $ownId]);
        $history(['orderIds' => [$ownId], 'from' => '2000-01-01', 'through' => '2000-12-31'])
            ->assertOk()->assertJsonPath('total', 0);

        $linkedSupplier = (int) DB::scalar('SELECT SupplierPartyID FROM dbo.CommerceOrders WHERE OrderID=?', [$ownId]);
        $receivedMenu = (string) DB::scalar("SELECT MenuID FROM dbo.Menu WHERE Url='/commerce/received-orders'");
        $receiverRole = (int) DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@CreateUser=2', [
            'Visitor agent-order fixture '.bin2hex(random_bytes(6)),
        ])->RoleID;
        DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=2', [$receiverRole,$receivedMenu]);
        foreach ([$seller => 1, $linkedSupplier => 0] as $receiver => $expected) {
            $viewer = $this->createUserWithoutRoles();
            DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$viewer,$receiver]);
            DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2', [$viewer,(string)$receiverRole]);
            $this->actingAs(User::findOrFail($viewer))->get('/commerce/received-orders?'.http_build_query(['orderIds'=>[$ownId]]))
                ->assertOk()->assertInertia(fn ($page) => $page->where('total',$expected)->has('orders',$expected));
        }

        $this->actingAs(User::findOrFail(2));
        $otherPerson = $this->person();
        $otherRelation = $this->relation($seller, $otherPerson);
        $this->save($otherRelation, true, [$salesRole])->assertOk();
        $otherActor = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PERSON',@CrmPersonID=?,@ModifyUser=2", [$otherActor, $otherPerson]);
        $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2', [$otherActor, (string) $roleId])->Success);
        $this->actingAs(User::findOrFail($otherActor));
        $history(['orderIds' => [$ownId]])->assertOk()->assertJsonPath('total', 0)->assertJsonPath('orders', []);
        $this->getJson('/visitor/orders/'.$ownId.'/repeat?'.http_build_query($base))->assertNotFound();
    }

    private function approveVisitorFixturePrice(int $product): void
    {
        $document = $this->postJson('/commerce/pricing', [
            'effectiveFrom' => now('Asia/Tehran')->toDateString(),
            'description' => 'Visitor operator fixture',
            'items' => [['productId' => $product, 'priceType' => 'SALE_BASE', 'amount' => '100']],
        ])->assertOk()->json('document');

        foreach (['SUBMIT', 'APPROVE'] as $action) {
            $document = $this->postJson('/commerce/pricing/'.$document['DocumentID'].'/status', [
                'action' => $action, 'revision' => $document['Revision'],
            ])->assertOk()->json('document');
        }
    }

    private function assertVisitorScope(
        int $actor, int $seller, array $brands, array $products, int $unit, int $inside, int $outside, string $order,
        int $relation, int $salesRole, int $link, string $barcode,
    ): void {
        $storage = Storage::fake('local');
        $file = 'commerce/visitor-'.bin2hex(random_bytes(6)).'.png';
        $image = base64_decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=', true);
        $storage->put($file, $image);
        DB::select("EXEC dbo.sp_SaveCommerceProductFile @ProductID=?,@Action='add',@Actor=2,@IsImage=1,@OriginalName=N'fixture.png',
            @StorageKey=?,@Mime='image/png',@Size=?", [$products[0], $file, strlen($image)]);
        $imageId = (int) DB::selectOne('EXEC dbo.sp_GetCommerceProductFiles ?', [$products[0]])->FileID;
        $this->actingAs(User::findOrFail($actor));
        $this->getJson('/visitor/customers?brand='.$brands[0])->assertForbidden();

        $roleCode = 'VISITOR_'.strtoupper(bin2hex(random_bytes(5)));
        DB::insert('INSERT INTO dbo.Roles (RoleCode, RoleName) VALUES (?, ?)', [$roleCode, 'Visitor checkout fixture']);
        $role = (int) DB::selectOne('SELECT RoleID FROM dbo.Roles WHERE RoleCode=?', [$roleCode])->RoleID;
        $menu = (int) DB::selectOne('SELECT MenuID FROM dbo.Menu WHERE Url=?', ['/commerce/checkout'])->MenuID;
        $granted = DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?, @MenuIDs=?, @ModifyUser=?', [$role, (string) $menu, 2]);
        $this->assertSame(1, (int) $granted->Success);
        DB::insert('INSERT INTO dbo.UserRoles (UserID, RoleID, IsActive) VALUES (?, ?, 1)', [$actor, $role]);

        $query = fn (array $params) => '?'.http_build_query($params);
        $insideScope = ['brand' => $brands[0], 'party' => $inside];
        $outsideScope = ['brand' => $brands[0], 'party' => $outside];
        $customerName = DB::selectOne('EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers @Actor=?, @BrandID=?, @PartyID=?',
            [$actor, $brands[0], $inside])->DisplayName;
        $customerResponse = $this->getJson('/visitor/customers'.$query(['brand' => $brands[0], 'search' => $customerName]))
            ->assertOk()->assertJsonCount(1)->assertJsonPath('0.AddressText', 'Visitor phase 2 fixture');
        $this->assertSame($inside, (int) $customerResponse->json('0.PartyID'));
        $productsResponse = $this->getJson('/visitor/catalog'.$query($insideScope))->assertOk()->assertJsonCount(1, 'items')
            ->assertJsonPath('items.0.ImageID', $imageId)->assertJsonPath('items.0.units.0.BaseUnits', '1');
        $this->assertSame($products[0], (int) $productsResponse->json('items.0.ProductID'));
        $imageUrl = "/visitor/products/{$products[0]}/images/{$imageId}";
        $this->get($imageUrl.$query($insideScope))->assertOk()->assertHeader('Content-Type', 'image/png');
        $this->get($imageUrl.$query($outsideScope))->assertNotFound();
        $this->getJson('/visitor/catalog'.$query($insideScope + ['search' => $barcode, 'page' => 1, 'size' => 1]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonPath('items.0.ProductID', $products[0])
            ->assertJsonPath('items.0.BaseSaleAmount', '100');
        $this->getJson('/visitor/catalog'.$query($insideScope + ['page' => 2, 'size' => 1]))
            ->assertOk()->assertJsonPath('total', 1)->assertJsonCount(0, 'items');
        $this->getJson('/visitor/catalog'.$query($outsideScope))->assertForbidden();
        $this->getJson('/visitor/customers?brand='.$brands[1])->assertForbidden();
        $this->getJson('/visitor/products/'.$products[0].'/offers'.$query($insideScope + ['unit' => $unit]))
            ->assertOk()->assertJsonStructure(['gifts', 'discounts']);
        $this->getJson('/visitor/products/'.$products[1].'/offers'.$query($insideScope + ['unit' => $unit]))
            ->assertForbidden();

        $recent = $this->getJson('/visitor/customers/recent?brand='.$brands[0])->assertOk()->assertJsonCount(1);
        $this->assertSame($inside, (int) $recent->json('0.PartyID'));
        $this->getJson('/visitor/orders/'.$order.'/repeat'.$query($insideScope))->assertOk()
            ->assertJsonPath('0.productId', $products[0])->assertJsonPath('0.unitId', $unit)->assertJsonPath('0.quantity', 1);
        $this->getJson('/visitor/orders/'.$order.'/repeat'.$query($outsideScope))->assertForbidden();

        $orderInput = [
            'party' => $inside, 'payment' => 'CASH',
            'items' => [['productId' => $products[0], 'unitId' => $unit, 'quantity' => 1]],
        ];
        $this->postJson('/visitor/calculate', array_replace($orderInput, ['party' => $outside]))->assertForbidden();
        $sellerName = DB::selectOne('EXEC dbo.sp_Crm_GetParty ?', [$seller])->OfficialName;
        $calculated = $this->postJson('/visitor/calculate', $orderInput)->assertOk()
            ->assertJsonPath('orders.0.complete', true)
            ->assertJsonPath('orders.0.group.OperationalSellerName', $sellerName)->json();
        $this->assertSame($seller, (int) $calculated['orders'][0]['group']['OperationalSellerPartyID']);
        $this->assertSame((int) User::findOrFail($actor)->CrmPersonID, (int) $calculated['orders'][0]['group']['MarketerPersonID']);
        $this->assertSame(100, (int) $calculated['orders'][0]['lines'][0]['UnitPrice']);
        $attempt = $orderInput + ['requestId' => $calculated['requestId'], 'quote' => $calculated['quote']];
        $saved = $this->postJson('/visitor/confirm', $attempt)->assertOk()->assertJsonCount(1, 'orders')->json('orders.0.OrderID');
        $this->assertNotSame($order, $saved);
        $this->postJson('/visitor/confirm', $attempt)->assertOk()->assertJsonPath('orders.0.OrderID', $saved);
        $this->getJson('/visitor/orders')->assertOk()->assertJsonCount(2)->assertJsonPath('0.OrderID', $saved)
            ->assertJsonPath('0.details.group.OperationalSellerName', $sellerName);
        $this->getJson('/visitor/orders/purchases'.$query($insideScope))->assertOk()->assertJsonCount(1)
            ->assertJsonPath('0.orderId', $saved)->assertJsonPath('0.productId', $products[0]);
        $this->getJson('/visitor/orders/purchases'.$query($outsideScope))->assertForbidden();

        $purchaseInput = array_replace($orderInput, ['operation' => 'purchase', 'party' => $seller, 'brand' => $brands[0]]);
        $this->postJson('/visitor/calculate', $purchaseInput)->assertForbidden();
        $this->actingAs(User::findOrFail(2));
        $purchaseRole = (int) DB::selectOne("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='PURCHASE_OPERATOR'")->ContactRoleID;
        $accessUrl = "/crm/relations/{$relation}/commercial-access";
        $version = $this->getJson($accessUrl)->assertOk()->json('settings.AccessVersion');
        $this->postJson($accessUrl, [
            'active' => true, 'allBrands' => false, 'roleIds' => [$salesRole, $purchaseRole],
            'partyBrandIds' => [$link], 'version' => $version,
        ])->assertOk();
        $this->actingAs(User::findOrFail($actor));
        $buyScope = ['operation' => 'purchase', 'brand' => $brands[0], 'party' => $seller];
        $this->getJson('/visitor/catalog'.$query($buyScope))->assertOk()->assertJsonPath('items.0.ProductID', $products[0]);
        $this->getJson('/visitor/catalog'.$query(array_replace($buyScope, ['party' => $inside])))->assertForbidden();
        $this->getJson('/visitor/catalog'.$query(array_replace($buyScope, ['brand' => $brands[1]])))->assertForbidden();
        $this->getJson('/visitor/catalog'.$query($insideScope))->assertOk()->assertJsonPath('items.0.ProductID', $products[0]);
        $this->postJson('/visitor/calculate', array_replace($purchaseInput, ['party' => $inside]))->assertForbidden();
        $purchaseQuote = $this->postJson('/visitor/calculate', $purchaseInput)->assertOk()->assertJsonPath('orders.0.complete', true)->json();
        $this->assertSame($seller, (int) $purchaseQuote['orders'][0]['group']['CustomerPartyID']);
        $confirmPurchase = $purchaseInput + ['requestId' => $purchaseQuote['requestId'], 'quote' => $purchaseQuote['quote']];
        $this->postJson('/visitor/confirm', array_replace($confirmPurchase, ['brand' => $brands[1]]))->assertUnprocessable();
        $purchaseOrder = $this->postJson('/visitor/confirm', $confirmPurchase)->assertOk()->assertJsonCount(1, 'orders')->json('orders.0.OrderID');
        $this->postJson('/visitor/confirm', $confirmPurchase)->assertOk()->assertJsonPath('orders.0.OrderID', $purchaseOrder);
        $this->getJson('/visitor/orders?operation=purchase')->assertOk()->assertJsonCount(1)->assertJsonPath('0.OrderID', $purchaseOrder);
        $this->getJson('/visitor/orders?operation=sales')->assertOk()->assertJsonCount(2)->assertJsonPath('0.OrderID', $saved);

        $this->actingAs(User::findOrFail(2));
        $version = $this->getJson($accessUrl)->assertOk()->json('settings.AccessVersion');
        $this->postJson($accessUrl, [
            'active' => true, 'allBrands' => false, 'roleIds' => [$salesRole],
            'partyBrandIds' => [$link], 'version' => $version,
        ])->assertOk();
        $this->actingAs(User::findOrFail($actor));
        $this->getJson('/visitor/catalog'.$query($buyScope))->assertForbidden();
        $this->postJson('/visitor/confirm', $confirmPurchase)->assertForbidden();
        $this->getJson('/visitor/catalog'.$query($insideScope))->assertOk();

        foreach (['MARKETER', '101', 'PURCHASE_OPERATOR', 'SALES_OPERATOR'] as $code) {
            $this->actingAs(User::findOrFail(2));
            $operationalRole = (int) DB::scalar('SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code=? AND IsActive=1', [$code]);
            $this->assertGreaterThan(0, $operationalRole);
            $version = $this->getJson($accessUrl)->assertOk()->json('settings.AccessVersion');
            $this->postJson($accessUrl, [
                'active' => true, 'allBrands' => false, 'roleIds' => [$operationalRole],
                'partyBrandIds' => [$link], 'version' => $version,
            ])->assertOk();
            $this->actingAs(User::findOrFail($actor));
            $boot = $this->get('/visitor/app')->assertOk()->viewData('boot');
            $this->assertSame('operator', $boot['mode']);

            if ($code === 'PURCHASE_OPERATOR') {
                $this->assertSame([], $boot['brands']);
                $this->assertSame([$brands[0]], array_column($boot['purchaseBrands'], 'BrandID'));
                $this->assertSame($seller, $boot['purchaseParty']['PartyID']);
                $this->getJson('/visitor/catalog'.$query($buyScope))->assertOk()->assertJsonPath('items.0.ProductID', $products[0]);
                $this->getJson('/visitor/catalog'.$query($insideScope + ['operation' => 'sales']))->assertForbidden();
                $this->getJson('/visitor/orders?operation=purchase')->assertOk()->assertJsonCount(1)->assertJsonPath('0.OrderID', $purchaseOrder);
            } else {
                $this->assertSame([$brands[0]], array_column($boot['brands'], 'BrandID'));
                $this->assertSame([], $boot['purchaseBrands']);
                $this->getJson('/visitor/customers?brand='.$brands[0])->assertOk();
                $this->getJson('/visitor/catalog'.$query($insideScope))->assertOk()->assertJsonPath('items.0.ProductID', $products[0]);
                $this->getJson('/visitor/catalog'.$query($outsideScope))->assertForbidden();
                $this->getJson('/visitor/catalog'.$query($buyScope))->assertForbidden();
                $this->getJson('/visitor/orders?operation=sales')->assertOk()->assertJsonCount(2)->assertJsonPath('0.OrderID', $saved);
            }
        }

        $revoked = DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?, @MenuIDs=?, @ModifyUser=?', [$role, '', 2]);
        $this->assertSame(1, (int) $revoked->Success);
        $this->getJson('/visitor/catalog'.$query($insideScope))->assertForbidden();
        $this->postJson('/visitor/confirm', $attempt)->assertForbidden();
        $this->postJson('/visitor/confirm', $confirmPurchase)->assertForbidden();
    }
}
