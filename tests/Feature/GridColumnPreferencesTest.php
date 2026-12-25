<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class GridColumnPreferencesTest extends TestCase
{
    private const URL = '/grid-column-preferences/admin.users.list';

    private function signIn(?string $menu = null): void
    {
        $user = new User;
        $user->UserID = 41;
        $this->actingAs($user);
        if ($menu !== null) {
            DB::shouldReceive('select')
                ->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])
                ->andReturn([(object) ['Url' => '/'.$menu]]);
        }
    }

    public function test_read_and_save_use_only_the_authenticated_owner(): void
    {
        $this->signIn('users');
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, 'admin.users.list'])
            ->andReturnNull();
        $this->getJson(self::URL.'?UserID=99')->assertOk()->assertJsonPath('version', null);

        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                [null, 41, 'admin.users.list', '{"contact":false}', 1])
            ->andReturn((object) ['VisibilityJson' => '{"contact":false}', 'VersionToken' => '0000000000000001']);
        $this->putJson(self::URL, ['UserID' => 99, 'visibility' => ['contact' => false], 'version' => null])
            ->assertOk()->assertJsonPath('visibility.contact', false)->assertJsonPath('version', '0000000000000001');
    }

    public function test_save_returns_column_order_and_preserves_visibility(): void
    {
        $this->signIn('users');
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                [null, 41, 'admin.users.list', '{"contact":false,"user":true}', 2])
            ->andReturn((object) ['VisibilityJson' => '{"contact":false,"user":true}', 'SchemaVersion' => 2]);

        $this->putJson(self::URL, ['visibility' => ['contact' => false], 'order' => ['contact', 'user'], 'version' => null])
            ->assertOk()
            ->assertJsonPath('order', ['contact', 'user'])
            ->assertJsonPath('visibility.contact', false);
    }

    public function test_rejects_required_or_unknown_columns_before_calling_sql(): void
    {
        $this->signIn('users');
        DB::shouldReceive('selectOne')->never();
        foreach (['user', 'unknown'] as $key) {
            $this->putJson(self::URL, ['visibility' => [$key => false], 'version' => null])->assertUnprocessable();
        }
    }

    public function test_save_round_trips_width_with_order_and_visibility(): void
    {
        $this->signIn('users');
        $json = '{"contact":{"visible":false,"width":240},"user":true}';
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                [null, 41, 'admin.users.list', $json, 3])
            ->andReturn((object) ['VisibilityJson' => $json, 'SchemaVersion' => 3]);

        $this->putJson(self::URL, [
            'visibility' => ['contact' => false], 'order' => ['contact', 'user'],
            'widths' => ['contact' => 240], 'version' => null,
        ])->assertOk()
            ->assertJsonPath('widths.contact', 240)
            ->assertJsonPath('visibility.contact', false)
            ->assertJsonPath('order', ['contact', 'user']);
    }

    public function test_reset_uses_the_session_owner_and_expected_version(): void
    {
        $this->signIn('users');
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Reset ?, ?, @v;',
                ['0000000000000001', 41, 'admin.users.list'])->andReturn((object) ['Reset' => true]);
        $this->deleteJson(self::URL, ['UserID' => 99, 'version' => '0000000000000001'])
            ->assertOk()->assertJsonPath('version', null);
    }

    public function test_guest_cannot_access_preferences(): void
    {
        $this->getJson(self::URL)->assertUnauthorized();
    }

    public function test_workflow_grid_keeps_its_view_permission(): void
    {
        $this->signIn();
        DB::shouldReceive('select')->once()
            ->with('EXEC sp_GetUserPermissions @UserID = ?', [41])->andReturn([]);
        DB::shouldReceive('selectOne')->never();
        $this->getJson('/grid-column-preferences/workflow.instances')->assertForbidden();
    }

    public function test_person_title_is_inserted_before_name_in_existing_grid_preferences(): void
    {
        $this->signIn();
        $grid = 'crm.persons.list';
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [41])
            ->andReturn([(object) ['PermissionCode' => 'CRM_VIEW']]);
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, $grid])
            ->andReturn((object) [
                'VisibilityJson' => '{"mobile":{"visible":false,"width":200},"name":true,"row":true}',
                'SchemaVersion' => 3, 'VersionToken' => '0000000000000011',
            ]);
        $this->getJson('/grid-column-preferences/'.$grid)->assertOk()
            ->assertJsonPath('columns.TitleName', 'عنوان')
            ->assertJsonPath('order', ['mobile', 'TitleName', 'name', 'row'])
            ->assertJsonPath('visibility.mobile', false)
            ->assertJsonPath('widths.mobile', 200)
            ->assertJsonPath('version', '0000000000000011');

        $saved = '{"name":true,"TitleName":false}';
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                ['0000000000000011', 41, $grid, $saved, 2])
            ->andReturn((object) ['VisibilityJson' => $saved, 'SchemaVersion' => 2]);
        $this->putJson('/grid-column-preferences/'.$grid, [
            'visibility' => ['TitleName' => false], 'order' => ['name', 'TitleName'], 'version' => '0000000000000011',
        ])->assertOk()->assertJsonPath('visibility.TitleName', false)->assertJsonPath('order', ['name', 'TitleName']);
    }

    public function test_document_audit_columns_preserve_saved_width_and_visibility(): void
    {
        $this->signIn();
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [41])
            ->andReturn([(object) ['PermissionCode' => 'COMMERCE_DISCOUNT_VIEW'], (object) ['PermissionCode' => 'COMMERCE_GIFT_VIEW']]);
        foreach (['commerce.discounts.documents', 'commerce.gifts.documents'] as $grid) {
            DB::shouldReceive('selectOne')->once()
                ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, $grid])
                ->andReturn((object) [
                    'VisibilityJson' => '{"createdTime":{"visible":false,"width":200},"EndsOn":true,"id":true}',
                    'SchemaVersion' => 3, 'VersionToken' => '0000000000000011',
                ]);
            $this->getJson('/grid-column-preferences/'.$grid)->assertOk()
                ->assertJsonPath('order', ['createdTime', 'created', 'createdBy', 'approved', 'approvedTime', 'approvedBy', 'EndsOn', 'id'])
                ->assertJsonPath('columns.approvedBy', 'تأییدکننده')
                ->assertJsonPath('visibility.createdTime', false)->assertJsonPath('widths.createdTime', 200)
                ->assertJsonPath('version', '0000000000000011');
        }
    }

    public function test_brand_list_grid_preferences_use_the_crm_permission_and_authenticated_owner(): void
    {
        $this->signIn();
        $grid = 'crm.brands.list';
        $url = '/grid-column-preferences/'.$grid;
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [41])
            ->andReturn([(object) ['PermissionCode' => 'CRM_VIEW']]);
        $saved = '{"name":true,"description":{"visible":false,"width":280}}';
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                [null, 41, $grid, $saved, 3])
            ->andReturn((object) ['VisibilityJson' => $saved, 'SchemaVersion' => 3]);
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, $grid])
            ->andReturn((object) ['VisibilityJson' => $saved, 'SchemaVersion' => 3]);

        $this->putJson($url, [
            'UserID' => 99, 'visibility' => ['description' => false],
            'order' => ['name', 'description'], 'widths' => ['description' => 280], 'version' => null,
        ])->assertOk();
        $this->getJson($url)->assertOk()
            ->assertJsonPath('columns.partyCount', 'طرف‌حساب‌های فعال')
            ->assertJsonPath('order', ['name', 'description'])
            ->assertJsonPath('widths.description', 280)
            ->assertJsonPath('visibility.description', false);
    }

    public function test_received_orders_read_save_and_reset_use_the_existing_store(): void
    {
        $this->signIn();
        $grid = 'commerce.received-orders.list';
        $url = '/grid-column-preferences/'.$grid;
        DB::shouldReceive('select')->times(4)
            ->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])
            ->andReturn([(object) ['Url' => '/commerce/received-orders']]);
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, $grid])
            ->andReturnNull();
        $this->getJson($url)->assertOk()
            ->assertJsonPath('required', ['order'])
            ->assertJsonPath('visibility.SupplierName', false);

        $version = '0000000000000011';
        $saved = '{"BrandName":{"visible":false,"width":200},"SupplierName":true}';
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Save ?, ?, ?, ?, @v;',
                [null, 41, $grid, $saved, 3])
            ->andReturn((object) ['VisibilityJson' => $saved, 'SchemaVersion' => 3, 'VersionToken' => $version]);
        $this->putJson($url, ['visibility' => ['BrandName' => false, 'SupplierName' => true], 'widths' => ['BrandName' => 200],
            'order' => ['BrandName', 'SupplierName'], 'version' => null])
            ->assertOk()->assertJsonPath('visibility.SupplierName', true)->assertJsonPath('visibility.BrandName', false)
            ->assertJsonPath('widths.BrandName', 200)->assertJsonPath('order', ['BrandName', 'SupplierName']);
        $this->putJson($url, ['visibility' => ['order' => false], 'version' => $version])->assertUnprocessable();
        DB::shouldReceive('selectOne')->once()
            ->with('DECLARE @v binary(8) = CONVERT(binary(8), ?, 2); EXEC dbo.sp_UserGridColumnPreferences_Reset ?, ?, @v;',
                [$version, 41, $grid])->andReturnNull();
        $this->deleteJson($url, ['version' => $version])->assertOk()
            ->assertJsonPath('visibility.SupplierName', false)->assertJsonPath('order', []);
    }

    public function test_received_orders_preferences_require_the_received_orders_menu(): void
    {
        $this->signIn();
        DB::shouldReceive('select')->once()
            ->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])
            ->andReturn([(object) ['Url' => '/commerce/products']]);
        DB::shouldReceive('selectOne')->never();
        $this->getJson('/grid-column-preferences/commerce.received-orders.list')->assertForbidden();
    }

    public function test_role_permissions_tables_have_separate_preferences(): void
    {
        $this->signIn('roles');
        foreach (['menus', 'reports', 'permissions'] as $tab) {
            DB::shouldReceive('selectOne')->once()
                ->with('EXEC dbo.sp_UserGridColumnPreferences_Get ?, ?', [41, 'admin.roles.'.$tab])
                ->andReturnNull();
            $this->getJson('/grid-column-preferences/admin.roles.'.$tab)
                ->assertOk()->assertJsonPath('required', ['title', 'access']);
        }
    }

    public function test_administration_preferences_require_the_matching_menu(): void
    {
        $this->signIn('roles');
        DB::shouldReceive('selectOne')->never();
        $this->getJson(self::URL)->assertForbidden();
    }
}
