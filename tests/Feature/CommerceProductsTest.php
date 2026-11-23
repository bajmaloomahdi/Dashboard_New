<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class CommerceProductsTest extends TestCase
{
    public function test_guest_is_redirected_and_user_without_menu_cannot_access_data_or_files(): void
    {
        $this->get('/commerce/products')->assertRedirect(route('login'));
        $this->signIn(false);

        $this->getJson('/commerce/products/data')->assertForbidden();
        $this->postJson('/commerce/products')->assertForbidden();
        $this->get('/commerce/products/10/files/20')->assertForbidden();
        $this->deleteJson('/commerce/products/10/files/20')->assertForbidden();
    }

    public function test_save_binds_text_codes_and_takes_actor_from_session(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_SaveCommerceProduct ?,?,?,?,?,?,?,?,?,?,?', [null, 7, '00021', 'کالا', 'نام کوتاه', '000345', null, null, null, 1, 41])
            ->andReturn((object) ['ProductID' => 53]);

        $this->postJson('/commerce/products', [
            'SupplierPartyID' => 7, 'ProductCode' => '00021', 'Name' => 'کالا', 'ShortName' => 'نام کوتاه',
            'Barcode' => '000345', 'IsActive' => true, 'CreatedBy' => 99,
        ])->assertOk()->assertJsonPath('ProductID', 53);
    }

    public function test_listing_binds_filters_and_returns_server_total(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()
            ->with('EXEC dbo.sp_GetCommerceProducts ?,?,?,?,?,?,?,?,?,?', ['001', '7', null, null, '0', '2', '20', 'code', 1, null])
            ->andReturn([[(object) ['Total' => 42]], [(object) ['ProductID' => 53]]]);

        $this->getJson('/commerce/products/data?search=001&party=7&active=0&page=2&size=20&sort=code&descending=1')
            ->assertOk()->assertJsonPath('total', 42)->assertJsonPath('items.0.ProductID', 53);
    }

    public function test_multiselect_filters_are_validated_and_bound_as_one_json_argument(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()
            ->with('EXEC dbo.sp_GetCommerceProducts ?,?,?,?,?,?,?,?,?,?', [
                null, null, null, null, null, '1', '10', 'name', 0,
                '{"code":"007","name":"sample","party":["7","8"],"active":["0","1"]}',
            ])
            ->andReturn([[(object) ['Total' => 2]], []]);

        $query = 'page=1&size=10&sort=name&descending=0&filters[code]=007&filters[name]=sample&filters[party][0]=7&filters[party][1]=8';
        $this->getJson('/commerce/products/data?' . $query . '&filters[active][0]=0&filters[active][1]=1')
            ->assertOk()->assertJsonPath('total', 2);
        $this->getJson('/commerce/products/data?' . $query . '&filters[active][0]=2')
            ->assertUnprocessable()->assertJsonValidationErrors('filters.active.0');
    }

    public function test_category_options_show_full_paths_without_adding_unrelated_groups(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()
            ->with('EXEC dbo.sp_GetCommerceProductLookups ?,?,?', [null, '7', '8'])
            ->andReturn([[], [], [(object) ['value' => 32, 'label' => 'کرم دست']], []]);
        DB::shouldReceive('select')->once()
            ->with('EXEC dbo.sp_Crm_GetProductCategories @SearchText = ?, @IsActive = ?', [null, 1])
            ->andReturn([
                (object) ['ProductCategoryID' => 32, 'Path' => 'بهداشت / مراقبت پوست / کرم دست'],
                (object) ['ProductCategoryID' => 71, 'Path' => 'آرایشی / کرم دست'],
            ]);

        $this->getJson('/commerce/products/lookups?party=7&partyBrand=8')
            ->assertOk()
            ->assertJsonCount(1, 'categories')
            ->assertJsonPath('categories.0.value', 32)
            ->assertJsonPath('categories.0.label', 'بهداشت / مراقبت پوست / کرم دست');
    }

    public function test_product_upload_rejects_non_images_and_images_at_the_size_limit(): void
    {
        $this->signIn();

        $this->post('/commerce/products/53/files', [
            'file' => UploadedFile::fake()->create('manual.pdf', 10, 'application/pdf'),
        ], ['Accept' => 'application/json'])->assertUnprocessable()->assertJsonValidationErrors('file');

        $this->post('/commerce/products/53/files', [
            'file' => UploadedFile::fake()->image('photo.png')->size(500),
        ], ['Accept' => 'application/json'])->assertUnprocessable()
            ->assertJsonPath('errors.file.0', 'حجم تصویر باید کمتر از ۵۰۰ کیلوبایت باشد.');
    }

    public function test_grid_settings_require_product_access(): void
    {
        $this->signIn(false);
        $this->getJson('/grid-column-preferences/commerce.products.list')->assertForbidden();
    }

    public function test_grid_settings_restore_width_order_and_protect_the_name_column(): void
    {
        $path = '/grid-column-preferences/commerce.products.list';
        $this->signIn();
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, 'commerce.products.list'])
            ->andReturn((object) ['VisibilityJson' => '{"code":{"visible":false,"width":130},"name":true}', 'SchemaVersion' => 3]);
        $this->getJson($path)->assertOk()->assertJsonPath('required.0', 'name')
            ->assertJsonPath('visibility.code', false)->assertJsonPath('widths.code', 130)
            ->assertJsonPath('order.0', 'code');
        $this->putJson($path, ['version' => null, 'visibility' => ['name' => false]])
            ->assertUnprocessable()->assertJsonValidationErrors('visibility');
    }

    private function signIn(bool $allowed = true): void
    {
        $user = new User;
        $user->UserID = 41;
        $this->actingAs($user);
        $menus = $allowed ? [(object) ['Url' => '/commerce/products']] : [];
        DB::shouldReceive('select')->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])->andReturn($menus);
        DB::shouldReceive('select')->with('EXEC sp_GetUserMenus @UserID = ?', [41])->andReturn($menus);
    }
}
