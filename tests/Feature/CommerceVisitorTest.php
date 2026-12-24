<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Storage;
use PDOException;
use Tests\TestCase;

final class CommerceVisitorTest extends TestCase
{
    public function test_visitor_and_dashboard_use_their_own_login_pages(): void
    {
        $this->withoutVite();
        $this->get('/visitor/app')->assertRedirect('/visitor/login');
        $this->get('/dashboard')->assertRedirect('/login');
        $this->get('/visitor/login')->assertOk()->assertSee('/visitor/manifest.webmanifest');
        $this->get('/visitor/manifest.webmanifest')->assertOk()
            ->assertHeader('Content-Type', 'application/manifest+json; charset=UTF-8');
        $this->getJson('/visitor/catalog')->assertUnauthorized();
        $this->getJson('/visitor/home-catalog')->assertUnauthorized();
        $this->getJson('/visitor/products/31/images')->assertUnauthorized();
    }

    public function test_unlinked_users_cannot_read_or_submit_commercial_data(): void
    {
        $this->withoutVite();
        $this->signIn();
        $this->get('/visitor/app')->assertOk()->assertSee('blocked');
        $this->getJson('/visitor/catalog')->assertForbidden();
        $this->getJson('/visitor/home-catalog')->assertForbidden();
        $this->getJson('/visitor/orders')->assertForbidden();
        $this->getJson('/visitor/products/10/offers')->assertForbidden();
        $this->getJson('/visitor/products/10/images')->assertForbidden();
        $this->postJson('/visitor/confirm', ['party' => 999])->assertForbidden();
    }

    public function test_active_customer_can_use_catalog_without_product_management_permission(): void
    {
        $this->withoutVite();
        Storage::fake('local');
        $this->signIn(party: 54);
        DB::shouldReceive('selectOne')->twice()->with('EXEC dbo.sp_Crm_GetParty ?', [54])->andReturn((object) [
            'PartyID' => 54, 'IsActive' => true, 'CooperationEndedAt' => null, 'CommercialRole' => 'CUSTOMER',
            'TradeName' => 'فروشگاه آزمایشی', 'OfficialName' => 'مشتری آزمایشی',
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?,?', ['12345', '[]', '[]', 1, 24, 0, null, 42]
        )->andReturn([[(object) ['Total' => 0]], [], [], [], []]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_Crm_GetBrands @SearchText=?, @IsActive=?', [null, 1])->andReturn([]);
        $this->get('/visitor/app')->assertOk()->assertSee('customer');
        $this->getJson('/visitor/catalog?search=12345')->assertOk()->assertJsonPath('total', 0);
    }

    public function test_customer_catalog_combines_filters_with_a_home_section_and_bounds_preview(): void
    {
        $this->signIn(party: 54);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty ?', [54])->andReturn((object) [
            'PartyID' => 54, 'IsActive' => true, 'CooperationEndedAt' => null, 'CommercialRole' => 'CUSTOMER',
            'TradeName' => 'آزمایشی', 'OfficialName' => 'آزمایشی',
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?,?', ['12345', '["11","12"]', '["21","22"]', 1, 6, 0, 'FEATURED', 42]
        )->andReturn([[(object) ['Total' => 1]], [(object) ['ProductID' => '31', 'Name' => 'کالا']], [], [], [
            (object) ['ProductCategoryID' => '22', 'ParentCategoryID' => '21', 'DisplayName' => 'زیرگروه'],
        ]]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetVisitorPackagingFactors ?', ['[31]'])->andReturn([]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetCommerceShopProductOffers @BadgeProductIDs=?, @Actor=?, @CheckoutChannel=?, @CustomerPartyID=?',
            ['[31]', 42, 'SHOP', null])->andReturn([
            (object) ['ProductID' => 31, 'HasGift' => 1, 'HasDiscount' => 0],
        ]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_Crm_GetBrands @SearchText=?, @IsActive=?', [null, 1])->andReturn([]);
        $filters = http_build_query(['search' => '12345', 'brands' => [11,12], 'categories' => [21,22],
            'section' => 'featured', 'size' => 24, 'page' => 4, 'preview' => 1]);
        $this->getJson('/visitor/catalog?'.$filters)->assertOk()->assertJsonPath('items.0.HasGift', true)
            ->assertJsonPath('items.0.HasDiscount', false)->assertJsonPath('categories.0.ParentCategoryID', 21);
    }

    public function test_home_catalog_reads_shared_products_once_and_keeps_badges_in_the_featured_section(): void
    {
        $this->signIn(party: 54);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty ?', [54])->andReturn((object) [
            'PartyID' => 54, 'IsActive' => true, 'CooperationEndedAt' => null, 'CommercialRole' => 'CUSTOMER',
            'TradeName' => 'آزمایشی', 'OfficialName' => 'آزمایشی',
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?,?,?', [null, '[]', '[]', 1, 24, 0, null, 42, 1]
        )->andReturn([
            [(object) ['InitialTotal' => 2, 'FeaturedTotal' => 2, 'RecentTotal' => 2]],
            [(object) ['Section' => 'featured', 'Position' => 1, 'ProductID' => 31],
                (object) ['Section' => 'featured', 'Position' => 2, 'ProductID' => 30],
                (object) ['Section' => 'initial', 'Position' => 1, 'ProductID' => 30],
                (object) ['Section' => 'initial', 'Position' => 2, 'ProductID' => 31],
                (object) ['Section' => 'recent', 'Position' => 1, 'ProductID' => 31],
                (object) ['Section' => 'recent', 'Position' => 2, 'ProductID' => 30]],
            [(object) ['ProductID' => '30', 'Name' => 'کالا ۳۰'], (object) ['ProductID' => '31', 'Name' => 'کالا ۳۱', 'ImageID' => '77']],
            [(object) ['ProductID' => '31', 'PackagingTypeID' => '3', 'Name' => 'بسته']],
            [(object) ['BrandID' => '11', 'Name' => 'برند', 'HasLogo' => 1]],
            [(object) ['ProductCategoryID' => '22', 'ParentCategoryID' => '21', 'DisplayName' => 'گروه']],
        ]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetVisitorPackagingFactors ?', ['[30,31]'])->andReturn([
            (object) ['ProductID' => 31, 'PackagingTypeID' => 3, 'BaseUnits' => '12'],
        ]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetCommerceShopProductOffers @BadgeProductIDs=?, @Actor=?, @CheckoutChannel=?, @CustomerPartyID=?',
            ['[31,30]', 42, 'SHOP', null])->andReturn([
            (object) ['ProductID' => 30, 'HasGift' => 0, 'HasDiscount' => 1],
            (object) ['ProductID' => 31, 'HasGift' => 1, 'HasDiscount' => 1],
        ]);
        $home = $this->getJson('/visitor/home-catalog?party=999')->assertOk()
            ->assertJsonPath('featured.items.0.HasGift', true)->assertJsonPath('featured.items.0.HasDiscount', true)
            ->assertJsonPath('featured.items.1.HasGift', false)->assertJsonPath('featured.items.1.HasDiscount', true)
            ->assertJsonPath('featured.items.0.units.0.BaseUnits', '12')->assertJsonPath('brands.0.LogoUrl', '/visitor/brands/11/logo')
            ->assertJsonPath('categories.0.ParentCategoryID', 21)->assertJsonPath('recent.items.0.ImageID', 77)->json();
        $this->assertSame([30,31], array_column($home['initial']['items'], 'ProductID'));
        $this->assertSame([31,30], array_column($home['recent']['items'], 'ProductID'));
        $this->assertArrayNotHasKey('HasGift', $home['initial']['items'][1]);
        $this->assertArrayNotHasKey('HasDiscount', $home['recent']['items'][0]);
    }

    public function test_product_gallery_returns_only_images_with_the_primary_first(): void
    {
        $this->signIn(party: 54);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty ?', [54])->andReturn((object) [
            'PartyID' => 54, 'IsActive' => true, 'CooperationEndedAt' => null, 'CommercialRole' => 'CUSTOMER',
            'TradeName' => 'آزمایشی', 'OfficialName' => 'آزمایشی',
        ]);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_GetCommerceProduct ?', [31])
            ->andReturn((object) ['IsActive' => 1]);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_CheckCustomerPurchaseProduct ?,?', [42, 31])
            ->andReturn((object) ['ProductID' => 31]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetCommerceProductFiles ?', [31])->andReturn([
            (object) ['FileID' => '200', 'IsImage' => 0, 'IsPrimary' => 0, 'SortOrder' => 0],
            (object) ['FileID' => '71', 'IsImage' => 1, 'IsPrimary' => 0, 'SortOrder' => 2],
            (object) ['FileID' => '91', 'IsImage' => 1, 'IsPrimary' => 1, 'SortOrder' => 3],
            (object) ['FileID' => '102', 'IsImage' => 1, 'IsPrimary' => 0, 'SortOrder' => 1],
        ]);
        $this->getJson('/visitor/products/31/images')->assertOk()->assertExactJson(['images' => [91, 102, 71]]);
    }

    public function test_operator_gallery_does_not_read_images_before_scope_is_authorized(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetVisitorOperatorScope ?', [42])
            ->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'آزمایشی', 'SellerPartyID' => 80]], []]);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_GetVisitorOperatorProduct ?,?,?,?,?', [42, 'MARKETER', 11, 54, 31])
            ->andReturn(null);
        DB::shouldReceive('select')->never()->with('EXEC dbo.sp_GetCommerceProductFiles ?', [31]);
        $this->getJson('/visitor/products/31/images?brand=11&party=54')->assertNotFound();
    }

    public function test_marketer_can_request_catalog_without_a_customer(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->twice()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->twice()->with('EXEC dbo.sp_GetVisitorOperatorScope ?', [42])
            ->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'آزمایشی', 'SellerPartyID' => 80]], []]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetVisitorOperatorCatalog ?,?,?,?,?,?,?,?,?,?,?',
            [42, 'MARKETER', null, null, 'AB-12', null, '2', 24, null, '["11"]', '["7"]'],
        )->andReturn([[(object) ['Total' => 0]], [], [], [], [], []]);

        $this->getJson('/visitor/catalog?'.http_build_query(['operation' => 'sales', 'search' => 'AB-12',
            'brands' => [11], 'categories' => [7], 'page' => 2]))->assertOk()->assertJsonPath('total', 0);
        $this->getJson('/visitor/catalog?operation=sales&offer=gift')->assertUnprocessable();
    }

    public function test_marketer_image_without_customer_still_requires_product_scope(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetVisitorOperatorScope ?', [42])
            ->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'آزمایشی', 'SellerPartyID' => 80]], []]);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_GetVisitorOperatorProduct ?,?,?,?,?', [42, 'MARKETER', 11, null, 31])
            ->andReturn(null);
        DB::shouldReceive('select')->never()->with('EXEC dbo.sp_GetCommerceProductFiles ?', [31]);

        $this->getJson('/visitor/products/31/images?brand=11&operation=sales')->assertNotFound();
    }

    public function test_operator_brand_logo_is_restricted_to_the_selected_operation(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->twice()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->twice()->with('EXEC dbo.sp_GetVisitorOperatorScope ?', [42])->andReturn([
            [(object) ['BrandID' => 11, 'BrandName' => 'برند فروش', 'SellerPartyID' => 80]],
            [(object) ['BrandID' => 22, 'BrandName' => 'برند خرید', 'BuyerPartyID' => 80, 'BuyerName' => 'نماینده']],
        ]);

        $this->getJson('/visitor/brands/22/logo?operation=sales')->assertNotFound();
        $this->getJson('/visitor/brands/11/logo?operation=purchase')->assertNotFound();
    }

    public function test_marketer_catalog_selection_checks_customer_packaging_and_current_price(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->times(4)->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->twice()->with('EXEC dbo.sp_GetVisitorOperatorScope ?', [42])
            ->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'آزمایشی', 'SellerPartyID' => 80]], []]);
        $items = '[{"productId":31,"unitId":3,"quantity":2}]';
        $statement = 'EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel=?, @RequiredBrand=?, @RequiredProduct=?';
        DB::shouldReceive('selectResultSets')->once()->with($statement, [42, $items, 54, 'MARKETER', 11, 31])
            ->andReturn([[(object) ['CustomerPartyID' => 54, 'BrandID' => 11]], [(object) ['Position' => 2]]]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?,?,?,?,?',
            [42, null, null, null, null, 54, $items, 'MARKETER', 1, 11])
            ->andReturn([[], [(object) ['ProductID' => 31, 'Position' => 2, 'PackageSaleAmount' => '45000']]]);
        $scopeError = new PDOException('Customer purchase restrictions.');
        $scopeError->errorInfo = ['42000', 51335, $scopeError->getMessage()];
        $restricted = [42, $items, 55, 'MARKETER', 11, 31];
        DB::shouldReceive('selectResultSets')->once()->with($statement, $restricted)
            ->andThrow(new QueryException('sqlsrv', $statement, $restricted, $scopeError));

        $parameters = ['brand' => 11, 'unitId' => 3, 'quantity' => 2];
        $this->postJson('/visitor/products/31/validate-selection', $parameters + ['party' => 54])
            ->assertOk()->assertExactJson(['unitPrice' => '45000']);
        $this->postJson('/visitor/products/31/validate-selection', $parameters + ['party' => 55])->assertForbidden();
    }

    public function test_password_change_json_uses_the_current_account_and_validates_both_passwords(): void
    {
        $this->postJson('/change-password', [])->assertUnauthorized();
        $this->signIn(party: 54);
        $current = bin2hex(random_bytes(12));
        $next = bin2hex(random_bytes(12));
        $currentHash = Hash::make($current);
        auth()->user()->forceFill(['PasswordHash' => $currentHash]);
        $input = ['current_password' => $current, 'new_password' => $next, 'confirm_password' => $next, 'UserID' => 99];
        DB::shouldReceive('select')->once()->withArgs(function (string $sql, array $parameters) use ($next, $currentHash): bool {
            return str_contains($sql, 'EXEC sp_ChangeUserPassword') && $parameters[0] === 42
                && $parameters[2] === 42 && $parameters[3] === $currentHash && Hash::check($next, $parameters[1]);
        })->andReturn([(object) ['Success' => true, 'SessionVersion' => 1]]);
        $this->postJson('/change-password', array_replace($input, ['confirm_password' => 'mismatch']))
            ->assertUnprocessable()->assertJsonValidationErrors('confirm_password');
        $this->postJson('/change-password', array_replace($input, ['current_password' => 'wrong']))
            ->assertUnprocessable()->assertJsonValidationErrors('current_password');
        $this->postJson('/change-password', $input)->assertOk()->assertJsonPath('message', 'کلمه عبور با موفقیت تغییر کرد.')
            ->assertSessionHas(User::SESSION_VERSION_KEY, 1);
    }

    public function test_operator_requires_the_existing_checkout_permission_and_exact_customer_scope(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->twice()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->twice()->with(
            'EXEC dbo.sp_GetVisitorOperatorScope ?', [42]
        )->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'برند آزمایشی', 'SellerPartyID' => 80]], []]);
        $statement = 'EXEC dbo.sp_GetVisitorOperatorCatalog ?,?,?,?,?,?,?,?,?';
        $arguments = [42, 'MARKETER', 11, 99, null, null, 1, 24, null];
        $outsideScope = new PDOException('The selected brand or customer is outside the operator scope.');
        $outsideScope->errorInfo = ['42000', 51330, $outsideScope->getMessage()];
        DB::shouldReceive('selectResultSets')->once()->with($statement, $arguments)
            ->andThrow(new QueryException('sqlsrv', $statement, $arguments, $outsideScope));
        $this->getJson('/visitor/customers?brand=77')->assertForbidden();
        $this->getJson('/visitor/catalog?brand=11&party=99')->assertForbidden();
    }

    public function test_conflicting_account_links_are_blocked(): void
    {
        $this->signIn(party: 54, person: 14);
        $this->getJson('/visitor/catalog')->assertForbidden();
    }

    public function test_operator_cannot_repeat_an_order_in_another_customer_context(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetVisitorOperatorScope ?', [42]
        )->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'برند آزمایشی', 'SellerPartyID' => 80]], []]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetCommerceConfirmedOrders ?,?,?,?,?,?,?,?,?,?',
            [42, 'MARKETER', 'MARKETER', null, null, null, 1, 100, '["55"]', null]
        )->andReturn([[(object) ['Total' => 1]], [(object) ['OrderID' => '55', 'PricingSnapshot' => '{"group":{"BrandID":11,"CustomerPartyID":10}}']]]);

        $this->getJson('/visitor/orders/55/repeat?brand=11&party=99')->assertForbidden();
    }

    public function test_recent_customers_uses_current_scope_and_preserves_order_recency(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetVisitorOperatorScope ?', [42]
        )->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'برند آزمایشی', 'SellerPartyID' => 80]], []]);
        $orders = array_map(fn ($group) => (object) ['PricingSnapshot' => json_encode(
            ['group' => ['BrandID' => $group[0], 'CustomerPartyID' => $group[1]]],
            JSON_THROW_ON_ERROR,
        )], [[11, 72], [99, 22], [11, 53], [11, 72], [11, 16]]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetCommerceConfirmedOrders ?,?,?,?,?,?,?,?,?,?',
            [42, 'MARKETER', 'MARKETER', null, null, null, 1, 100, null, null]
        )->andReturn([[(object) ['Total' => count($orders)]], $orders]);
        DB::shouldReceive('select')->once()->with(
            'EXEC dbo.sp_GetVisitorAuthorizedCustomers ?,?,?,?', [42, 11, null, '[72,53,16]']
        )->andReturn([
            (object) ['PartyID' => 72, 'DisplayName' => 'مشتری اول'],
            (object) ['PartyID' => 16, 'DisplayName' => 'مشتری دوم'],
        ]);

        $this->getJson('/visitor/customers/recent?brand=11')->assertOk()->assertExactJson([
            ['PartyID' => 72, 'DisplayName' => 'مشتری اول'],
            ['PartyID' => 16, 'DisplayName' => 'مشتری دوم'],
        ]);
    }

    public function test_operator_offer_lookup_rejects_a_product_outside_the_checkout_scope(): void
    {
        $this->signIn(person: 14);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([
            (object) ['Url' => '/commerce/checkout'],
        ]);
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_GetVisitorOperatorScope ?', [42]
        )->andReturn([[(object) ['BrandID' => 11, 'BrandName' => 'برند آزمایشی', 'SellerPartyID' => 80]], []]);
        DB::shouldReceive('selectOne')->once()->with(
            'EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers ?,?,?,?,?', [42, 11, 54, null, 1]
        )->andReturn((object) ['PartyID' => 54]);
        $statement = 'EXEC dbo.sp_GetCommerceCheckoutGroups @Actor=?, @Items=?, @PartyID=?, @Channel=?, @RequiredBrand=?, @RequiredProduct=?';
        $arguments = [42, '[{"productId":31,"unitId":1,"quantity":1}]', 54, 'MARKETER', 11, 31];
        $outsideScope = new PDOException('A brand or supplier is outside the order entry scope.');
        $outsideScope->errorInfo = ['42000', 51335, $outsideScope->getMessage()];
        DB::shouldReceive('selectResultSets')->once()->with($statement, $arguments)
            ->andThrow(new QueryException('sqlsrv', $statement, $arguments, $outsideScope));
        DB::shouldReceive('selectResultSets')->never()->with('EXEC dbo.sp_GetCommerceShopProductOffers @ProductID=?, @Actor=?, @CheckoutChannel=?, @CustomerPartyID=?', [31, 42, 'MARKETER', 54]);

        $this->getJson('/visitor/products/31/offers?brand=11&party=54&unit=1')->assertForbidden();
    }

    private function signIn(?int $party = null, ?int $person = null): void
    {
        if ($person !== null && $party === null) {
            DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
                ->andReturn([])->byDefault();
        }
        $user = new User;
        $user->forceFill(['UserID' => 42, 'IsActive' => true, 'IsLocked' => false, 'CrmPartyID' => $party, 'CrmPersonID' => $person]);
        $this->actingAs($user);
    }
}
