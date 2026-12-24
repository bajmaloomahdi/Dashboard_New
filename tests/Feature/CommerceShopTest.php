<?php

namespace Tests\Feature;

use App\Models\User;
use App\Http\Controllers\Commerce\ShopController;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Tests\TestCase;

class CommerceShopTest extends TestCase
{
    public function test_incomplete_historical_segments_keep_the_stored_order_labels(): void
    {
        $summary = ShopController::orderSummary((object) [
            'BrandName' => 'Historical brand', 'SupplierName' => 'Historical supplier',
            'PricingSnapshot' => '{"segments":[{}, {"group":{"SupplierName":"Historical supplier"}}]}',
        ]);

        $this->assertSame('Historical brand', $summary->BrandName);
        $this->assertSame('Historical supplier', $summary->SupplierName);
        $this->assertCount(2, $summary->details['segments']);
    }

    public function test_shop_uses_existing_product_menu_permission(): void
    {
        $this->get('/shop')->assertRedirect('/login');
        $this->signIn(false);
        $this->get('/shop')->assertForbidden();
    }

    public function test_catalog_passes_all_filters_and_attaches_only_the_matching_units(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?,?,?', [
            'بارکد', '["2","3"]', '["6"]', '2', 24, 1, null, 42,
        ])->andReturn([
            [(object) ['Total' => 25]],
            [(object) ['ProductID' => 10, 'ImageID' => 5]],
            [(object) ['ProductID' => 10, 'PackagingTypeID' => 1, 'Name' => 'عدد']],
            [], [],
        ]);

        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_Crm_GetBrands @SearchText=?, @IsActive=?', [null, 1])->andReturn([]);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetCommerceShopProductOffers @BadgeProductIDs=?, @Actor=?, @CheckoutChannel=?, @CustomerPartyID=?',
            ['[10]', 42, 'SHOP', null])->andReturn([(object) ['ProductID' => 10, 'HasGift' => 0, 'HasDiscount' => 1]]);
        $query = http_build_query(['search' => 'بارکد', 'brands' => [2, 3], 'categories' => [6], 'page' => 2, 'direction' => 'desc']);
        $this->getJson('/shop/catalog?'.$query)->assertOk()->assertJsonPath('total', 25)
            ->assertJsonPath('items.0.ImageID', 5)->assertJsonPath('items.0.HasDiscount', true)
            ->assertJsonPath('items.0.units.0.PackagingTypeID', 1);
    }

    public function test_shop_image_rejects_attachments_and_inactive_products(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->twice()->with('EXEC dbo.sp_Crm_CheckCustomerPurchaseProduct ?,?', [42, 10])
            ->andReturn((object) ['ProductID' => 10]);
        Storage::fake('local');
        Storage::disk('local')->put('commerce/preview.jpg', 'test bytes');
        DB::shouldReceive('selectOne')->with('EXEC dbo.sp_GetCommerceProductFiles ?,?', [10, 5])
            ->andReturn((object) ['IsImage' => 0]);
        DB::shouldReceive('selectOne')->with('EXEC dbo.sp_GetCommerceProductFiles ?,?', [10, 6])
            ->andReturn((object) ['IsImage' => 1, 'StorageKey' => 'commerce/preview.jpg']);
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_GetCommerceProduct ?', [10])
            ->andReturn((object) ['IsActive' => 0]);

        $this->get('/shop/products/10/images/5')->assertNotFound();
        $this->get('/shop/products/10/images/6')->assertNotFound();
    }

    public function test_catalog_banners_keep_their_placement_through_edits_and_removal(): void
    {
        $this->signIn(manageBanners: true);
        $disk = Storage::fake('local');
        $legacy = '1234567890123456-'.str_repeat('a', 32).'.png';
        $disk->put('shop/banners/'.$legacy, 'legacy image');

        $response = $this->postJson('/commerce/shop-banners', [
            'images' => [UploadedFile::fake()->image('catalog.png')],
            'placement' => 'catalog',
            'destination' => '/shop?view=products',
        ])->assertCreated()->assertJsonCount(2, 'banners')
            ->assertJsonPath('banners.0.placement', 'catalog')
            ->assertJsonPath('banners.1.placement', 'home');
        $id = $response->json('banners.0.id');
        $url = '/commerce/shop-banners/'.$id;
        $this->patchJson($url.'/order', ['order' => 2])->assertOk()
            ->assertJsonPath('banners.0.order', 2)->assertJsonPath('banners.0.placement', 'catalog');
        $this->get('/shop?view=products')->assertInertia(fn ($page) => $page
            ->component('Shop/Catalog')->where('showAllProducts', true)->has('shopBanners', 2));
        $this->deleteJson($url)->assertOk()->assertJsonCount(1, 'banners')
            ->assertJsonPath('banners.0.id', $legacy);
        $disk->assertMissing('shop/banners/'.$id.'.placement');
        $disk->assertExists('shop/banners/'.$legacy);
    }

    private function signIn(bool $canAccess = true, bool $manageBanners = false): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        $urls = $canAccess ? ['/commerce/products'] : [];
        if ($manageBanners) {
            $urls = [...$urls, '/commerce/shop-banners', '/users'];
        }
        DB::shouldReceive('select')->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])
            ->andReturn(array_map(fn ($url) => (object) ['Url' => $url], $urls));
    }
}
