<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Tests\TestCase;

class CommerceShopTest extends TestCase
{
    public function test_shop_uses_existing_product_menu_permission(): void
    {
        $this->get('/shop')->assertRedirect('/login');
        $this->signIn(false);
        $this->get('/shop')->assertForbidden();
    }

    public function test_catalog_passes_all_filters_and_attaches_only_the_matching_units(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetCommerceShopCatalog ?,?,?,?,?,?', [
            'بارکد', '["2","3"]', '["6"]', '2', 24, 1,
        ])->andReturn([
            [(object) ['Total' => 25]],
            [(object) ['ProductID' => 10, 'ImageID' => 5]],
            [(object) ['ProductID' => 10, 'PackagingTypeID' => 1, 'Name' => 'عدد']],
            [], [],
        ]);

        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_Crm_GetBrands @SearchText=?, @IsActive=?', [null, 1])->andReturn([]);
        $query = http_build_query(['search' => 'بارکد', 'brands' => [2, 3], 'categories' => [6], 'page' => 2, 'direction' => 'desc']);
        $this->getJson('/shop/catalog?'.$query)->assertOk()->assertJsonPath('total', 25)
            ->assertJsonPath('items.0.ImageID', 5)->assertJsonPath('items.0.units.0.PackagingTypeID', 1);
    }

    public function test_shop_image_rejects_attachments_and_inactive_products(): void
    {
        $this->signIn();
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

    private function signIn(bool $canAccess = true): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])
            ->andReturn($canAccess ? [(object) ['Url' => '/commerce/products']] : []);
    }
}
