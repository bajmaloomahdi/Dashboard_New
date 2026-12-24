<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class PackagingTemplateRenameTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_packaging_menu_user_can_rename_a_used_template_without_changing_the_linked_product(): void
    {
        $actor = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($actor, []);
        $role = DB::table('UserRoles')->where('UserID', $actor)->value('RoleID');
        $menu = DB::table('Menu')->whereRaw("TRIM('/' FROM Url) = ?", ['commerce/packaging'])->value('MenuID');
        DB::table('RoleMenus')->insert(['RoleID' => $role, 'MenuID' => $menu, 'CanView' => 1, 'IsActive' => 1]);

        $tag = 'P264-'.bin2hex(random_bytes(6));
        DB::statement('EXEC dbo.sp_SavePackagingType NULL,?,NULL,1,2', [$tag]);
        $type = collect(DB::select('EXEC dbo.sp_GetPackagingTypes'))->firstWhere('Name', $tag)->PackagingTypeID;
        $levels = json_encode([['packagingTypeId' => (int) $type, 'factor' => 12]], JSON_THROW_ON_ERROR);
        DB::statement('EXEC dbo.sp_SavePackagingTemplate NULL,?,1,?,2', [$tag, $levels]);
        $id = (int) DB::table('PackagingTemplates')->where('Name', $tag)->value('TemplateID');
        $supplier = DB::table('CrmParties as p')->where('p.IsActive', 1)->where('p.CommercialRole', 'SUPPLIER')
            ->whereNotExists(fn ($q) => $q->selectRaw('1')->from('CrmSupplierAllowedCategories as c')->whereColumn('c.PartyID', 'p.PartyID'))
            ->value('p.PartyID');
        $this->assertNotNull($supplier);
        $productId = DB::selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,NULL,NULL,0,2',
            [$supplier, $tag, $tag])->ProductID;
        DB::statement("EXEC dbo.sp_SetCommerceProductPackaging ?,?,1,N'[0,1]',2", [$productId, $id]);
        $before = DB::table('PackagingTemplates')->where('TemplateID', $id)->first();
        $product = DB::table('CommerceProducts')->where('ProductID', $productId);
        $productBefore = $product->first();
        $productLevels = DB::table('CommerceProductPackagingLevels')->where('ProductID', $productId)->orderBy('Position');
        $levelsBefore = $productLevels->get()->all();

        $url = "/commerce/packaging/templates/{$id}";
        $version = str_replace(' ', 'T', substr((string) $before->UpdatedAt, 0, 19));
        $payload = ['renameOnly' => true, 'name' => $tag.' renamed', 'version' => $version];
        $this->actingAs(User::findOrFail($this->permissionlessUser()))->patchJson($url, $payload)->assertForbidden();
        $this->actingAs(User::findOrFail($actor));
        $this->patchJson($url, [...$payload, 'name' => '   '])->assertUnprocessable();
        $this->patchJson($url, [...$payload, 'levels' => []])->assertUnprocessable();
        $this->patchJson($url, [...$payload, 'isActive' => false])->assertUnprocessable();
        $response = $this->patchJson($url, $payload)->assertOk();
        $template = collect($response->json('templates'))->firstWhere('TemplateID', $id);
        $this->assertSame($payload['name'], $template['Name']);
        $this->assertNotSame($version, $template['VersionToken']);
        $this->assertSame([1, 12], array_column($template['Levels'], 'Factor'));
        $after = DB::table('PackagingTemplates')->where('TemplateID', $id)->first();
        $this->assertSame($actor, (int) $after->UpdatedBy);
        foreach (['TemplateID', 'IsActive', 'FirstUsedAt', 'FirstUsedBy', 'CreatedAt', 'CreatedBy'] as $field) {
            $this->assertSame($before->$field, $after->$field);
        }
        $this->assertEquals($productBefore, $product->first());
        $this->assertEquals($levelsBefore, $productLevels->get()->all());
    }
}
