<?php

namespace Tests\Integration;

use App\Models\User;
use App\Services\Commerce\ProductAccess;
use Illuminate\Database\QueryException;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Inertia\Testing\AssertableInertia;
use Tests\TestCase;

final class DevelopmentProductAccessTest extends TestCase
{
    private function account(): User
    {
        $this->assertSame('192.168.100.11', DB::connection()->getConfig('host'));
        $this->assertSame('Dashboard_DB', DB::connection()->getDatabaseName());

        return User::where('UserName', 'test_map')->firstOrFail();
    }

    public function test_product_actions_with_independent_grants_and_live_revocation(): void
    {
        $user = $this->account();
        $actor = (int) $user->getKey();
        $tag = 'AUDIT234_'.bin2hex(random_bytes(6));
        $menu = DB::table('Menu')->where('IsActive', 1)->where('IsVisible', 1)
            ->whereRaw("TRIM('/' FROM Url) COLLATE Latin1_General_100_BIN2 = ?", [ProductAccess::MENU])->value('MenuID');
        $party = DB::table('CrmParties')->where('IsActive', 1)
            ->where(fn ($query) => $query->whereNull('CommercialRole')->orWhere('CommercialRole', '<>', 'SALES_AGENT'))
            ->orderBy('PartyID')->value('PartyID');
        $this->assertNotNull($menu);
        $this->assertNotNull($party);
        $this->actingAs($user);

        Storage::fake('local');
        DB::beginTransaction();
        try {
            $role = DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@Description=?,@CreateUser=?',
                [$tag, 'Rollback product access fixture', $actor]);
            $this->assertSame(1, (int) $role->Success);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=?',
                [$role->RoleID, (string) $menu, $actor])->Success);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleUsers @RoleID=?,@UserIDs=?,@ModifyUser=?',
                [$role->RoleID, (string) $actor, $actor])->Success);
            $grant = function (string ...$permissions) use ($role, $actor): void {
                $ids = DB::table('Permissions')->whereIn('PermissionCode', $permissions)->pluck('PermissionID');
                $this->assertCount(count($permissions), $ids);
                $result = DB::selectOne('EXEC dbo.sp_SaveRolePermissions @RoleID=?,@PermissionIDs=?,@ModifyUser=?',
                    [$role->RoleID, $ids->implode(','), $actor]);
                $this->assertSame(1, (int) $result->Success);
            };

            $base = '/commerce/products';
            $list = "$base/data?page=1&size=10&sort=name&descending=0";
            $input = ['SupplierPartyID' => (int) $party, 'ProductCode' => $tag, 'Name' => $tag, 'IsActive' => true];

            $grant(ProductAccess::VIEW);
            $this->getJson($list)->assertOk();
            $this->get($base)->assertOk()->assertInertia(fn (AssertableInertia $page) => $page
                ->component('Commerce/Products')
                ->where('access', ['create' => false, 'edit' => false, 'deleteFile' => false, 'manageShop' => false]));
            $this->postJson($base, $input)->assertForbidden();

            $grant(ProductAccess::CREATE);
            $product = (int) $this->postJson($base, $input)->assertOk()->json('ProductID');
            $this->assertGreaterThan(0, $product);
            $path = "$base/$product";
            $this->getJson($path)->assertForbidden();
            $this->get($base)->assertForbidden();
            $this->putJson($path, $input)->assertForbidden();

            $grant(ProductAccess::VIEW, ProductAccess::EDIT);
            $this->putJson($path, array_replace($input, ['Name' => $tag.'_EDIT']))->assertOk();
            $this->putJson("$path/packaging", ['replace' => false, 'orderable' => [0]])->assertOk();
            $upload = $this->post("$path/files", ['file' => UploadedFile::fake()->image('audit.png')], [
                'Accept' => 'application/json',
            ])->assertOk();
            $file = (int) $upload->json('files.0.FileID');
            $this->assertGreaterThan(0, $file);
            $this->get("$path/files/$file")->assertOk();
            $this->putJson("$path/images/order", ['images' => [$file], 'primary' => $file])->assertOk();
            $this->deleteJson("$path/files/$file")->assertForbidden();

            $visibility = ['featured' => true, 'recent' => true, 'expectedFeatured' => false, 'expectedRecent' => true];
            $this->putJson("$path/shop-visibility", $visibility)->assertForbidden();
            $grant(ProductAccess::MANAGE_SHOP);
            $this->putJson("$path/shop-visibility", $visibility)->assertOk()->assertExactJson(['success' => true]);
            $this->putJson("$path/shop-visibility", $visibility)->assertConflict();
            $this->getJson($path)->assertForbidden();

            $grant(ProductAccess::DELETE_FILE);
            $this->deleteJson("$path/files/$file")->assertOk()->assertExactJson(['success' => true]);
            $this->putJson($path, $input)->assertForbidden();
            $grant(ProductAccess::VIEW);
            $this->getJson($path)->assertOk()->assertJsonCount(0, 'files')->assertJsonPath('shopVisibility.featured', true);
            $this->get("$path/files/$file")->assertNotFound();
        } finally {
            DB::rollBack();
            foreach (Storage::disk('local')->allFiles('commerce/products') as $path) {
                Storage::disk('local')->delete($path);
            }
        }

        $this->assertFalse(DB::table('CommerceProducts')->where('ProductCode', $tag)->exists());
        $this->assertFalse(DB::table('Roles')->where('RoleName', $tag)->exists());
        $this->getJson('/commerce/products/data')->assertForbidden();
    }

    public function test_direct_sql_rejects_each_ungranted_operation(): void
    {
        $actor = (int) $this->account()->getKey();
        foreach ([
            ["EXEC dbo.sp_SaveCommerceProduct NULL,0,N'Test',N'Test',NULL,NULL,NULL,NULL,NULL,1,?", 51177],
            ["EXEC dbo.sp_SaveCommerceProduct 0,0,N'Test',N'Test',NULL,NULL,NULL,NULL,NULL,1,?", 51177],
            ["EXEC dbo.sp_SetCommerceProductPackaging 0,NULL,0,N'[]',?", 51177],
            ["EXEC dbo.sp_SaveCommerceProductFile 0,'add',?", 51177],
            ["EXEC dbo.sp_SaveCommerceProductFile 0,'delete',?", 51177],
            ["EXEC dbo.sp_SetCommerceProductShopVisibility 0,1,1,0,1,?", 51177],
            ["EXEC dbo.sp_RequireCommerceGiftPermission ?,N'COMMERCE_GIFT_EDIT'", 51270],
            ["EXEC dbo.sp_RequireCommerceDiscountPermission ?,N'COMMERCE_DISCOUNT_EDIT'", 51280],
        ] as [$statement, $error]) {
            try {
                DB::select($statement, [$actor]);
                $this->fail('A protected SQL operation accepted an ungranted actor.');
            } catch (QueryException $exception) {
                $this->assertSame($error, (int) $exception->errorInfo[1]);
            }
            $this->assertSame(0, (int) DB::selectOne('SELECT @@TRANCOUNT AS Transactions')->Transactions);
        }
    }

    public function test_discount_and_gift_sql_guards_reject_rows_with_can_access_zero(): void
    {
        $user = $this->account();
        $actor = (int) $user->getKey();
        $this->actingAs($user);
        $tag = 'AUDIT234_'.bin2hex(random_bytes(6));
        $operations = [
            ['gifts', 'Gift', 'COMMERCE_GIFT_EDIT', 51270],
            ['discounts', 'Discount', 'COMMERCE_DISCOUNT_EDIT', 51280],
        ];
        DB::beginTransaction();
        try {
            $role = DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@Description=?,@CreateUser=?',
                [$tag, 'Rollback sales grant fixture', $actor]);
            $this->assertSame(1, (int) $role->Success);
            $ids = DB::table('Permissions')->whereIn('PermissionCode', array_column($operations, 2))->pluck('PermissionID');
            $this->assertCount(2, $ids);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRolePermissions @RoleID=?,@PermissionIDs=?,@ModifyUser=?',
                [$role->RoleID, $ids->implode(','), $actor])->Success);
            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRoleUsers @RoleID=?,@UserIDs=?,@ModifyUser=?',
                [$role->RoleID, (string) $actor, $actor])->Success);

            foreach ($operations as [$resource, $module, $code]) {
                DB::statement("EXEC dbo.sp_RequireCommerce{$module}Permission ?,?", [$actor, $code]);
                $this->postJson("/commerce/{$resource}/documents", [
                    'description' => $tag, 'startsOn' => '2099-01-01',
                ])->assertOk()->assertJsonStructure(['DocumentID']);
            }

            $this->assertSame(1, (int) DB::selectOne('EXEC dbo.sp_SaveRolePermissions @RoleID=?,@PermissionIDs=?,@ModifyUser=?',
                [$role->RoleID, '', $actor])->Success);
            $this->assertSame(2, DB::table('RolePermissions')->where('RoleID', $role->RoleID)
                ->where('IsActive', 1)->where('CanAccess', 0)->count());

            foreach ($operations as [$resource, $module, $code, $error]) {
                $this->postJson("/commerce/{$resource}/documents", [])->assertForbidden();
                try {
                    DB::statement("EXEC dbo.sp_RequireCommerce{$module}Permission ?,?", [$actor, $code]);
                    $this->fail('A disabled permission row was accepted.');
                } catch (QueryException $exception) {
                    $this->assertSame($error, (int) $exception->errorInfo[1]);
                }
            }
        } finally {
            DB::rollBack();
        }

        $this->assertFalse(DB::table('Roles')->where('RoleName', $tag)->exists());
        $this->assertFalse(DB::table('CommerceGiftDocuments')->where('Description', $tag)->exists());
        $this->assertFalse(DB::table('CommerceDiscountDocuments')->where('Description', $tag)->exists());
    }
}
