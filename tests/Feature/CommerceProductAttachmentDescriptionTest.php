<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Illuminate\Support\Str;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CommerceProductAttachmentDescriptionTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_product_files_keep_individual_descriptions_and_original_bytes(): void
    {
        $actor = $this->createUserWithoutRoles();
        $this->grantPermissionsTo($actor, ['COMMERCE_PRODUCT_VIEW', 'COMMERCE_PRODUCT_EDIT']);
        $role = DB::table('UserRoles')->where('UserID', $actor)->value('RoleID');
        $menu = DB::table('Menu')->whereRaw("TRIM('/' FROM Url) = ?", ['commerce/products'])->value('MenuID');
        $this->assertNotNull($menu);
        DB::table('RoleMenus')->insert(['RoleID' => $role, 'MenuID' => $menu, 'CanView' => 1, 'IsActive' => 1]);
        $disk = Storage::fake('local');
        $supplier = DB::table('CrmParties')->where('CommercialRole', 'SUPPLIER')->value('PartyID');
        $this->assertNotNull($supplier);
        $product = DB::table('CommerceProducts')->insertGetId([
            'SupplierPartyID' => $supplier, 'ProductCode' => (string) Str::uuid(),
            'Name' => 'Attachment description test', 'IsActive' => 1,
            'CreatedBy' => $actor, 'CreatedAt' => now(),
        ], 'ProductID');
        $base = "/commerce/products/{$product}/files";
        $firstFile = UploadedFile::fake()->image('first.png');
        $bytes = file_get_contents($firstFile->getRealPath());
        $this->actingAs(User::findOrFail($actor))->post($base, [
            'files' => [$firstFile, UploadedFile::fake()->image('second.png')],
            'descriptions' => ['توضیح اول', 'توضیح دوم'],
        ], ['Accept' => 'application/json'])->assertOk();
        $this->post($base, ['file' => UploadedFile::fake()->image('legacy.png')], ['Accept' => 'application/json'])->assertOk();

        $files = collect(DB::select('EXEC dbo.sp_GetCommerceProductFiles ?', [$product]))->keyBy('OriginalName');
        $this->assertSame('توضیح دوم', $files['second.png']->Description);
        $this->assertNull($files['legacy.png']->Description);
        $first = $files['first.png'];
        $this->putJson("{$base}/{$first->FileID}/description", [
            'description' => 'اصلاح توضیح', 'expectedDescription' => 'توضیح اول',
        ])->assertOk();
        $this->assertSame('اصلاح توضیح', DB::selectOne('EXEC dbo.sp_GetCommerceProductFiles ?, ?', [$product, $first->FileID])->Description);
        $this->assertSame($bytes, $disk->get($first->StorageKey));
        $this->get("{$base}/{$first->FileID}")->assertOk()->assertHeader('X-Content-Type-Options', 'nosniff');
    }
}
