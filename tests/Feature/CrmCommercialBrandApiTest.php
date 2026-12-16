<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class CrmCommercialBrandApiTest extends TestCase
{
    use CreatesPermissionlessUser, DatabaseTransactions;

    public function test_commercial_brand_endpoints_require_crm_permission(): void
    {
        $this->actingAs(User::findOrFail($this->permissionlessUser()));

        $this->getJson('/crm/parties/1/commercial-brands')->assertForbidden();
        $this->postJson('/crm/parties/1/commercial-brands', [
            'brandId' => 1,
            'relationship' => 'SUPPLIER',
            'directSales' => true,
        ])->assertForbidden();
    }

    public function test_commercial_relationship_is_required_before_any_write(): void
    {
        $this->actingAs(User::findOrFail(2))
            ->postJson('/crm/parties/1/commercial-brands', ['brandId' => 1])
            ->assertUnprocessable()
            ->assertJsonValidationErrors('relationship');
    }

    public function test_direct_sales_cannot_be_requested_for_an_agent(): void
    {
        $this->actingAs(User::findOrFail(2))
            ->postJson('/crm/parties/1/commercial-brands', [
                'brandId' => 1,
                'relationship' => 'SALES_AGENT',
                'directSales' => true,
            ])->assertUnprocessable()->assertJson(['success' => false]);
    }

    public function test_supplier_and_two_agents_can_share_a_brand_and_area_in_one_test_transaction(): void
    {
        $this->actingAs(User::findOrFail(2));
        $suffix = bin2hex(random_bytes(6));
        $province = DB::selectOne('SELECT TOP (1) ProvinceID FROM dbo.CrmCounties ORDER BY CountyID');
        $this->assertNotNull($province);
        $brandId = $this->postJson('/crm/brands', ['name' => 'Visitor test '.$suffix])->assertOk()->json('brandId');
        $depth = (int) DB::selectOne('SELECT @@TRANCOUNT AS Depth')->Depth;
        $this->assertGreaterThan(0, $depth);

        foreach (['SUPPLIER', 'SALES_AGENT', 'SALES_AGENT'] as $index => $role) {
            $partyId = $this->postJson('/crm/parties', [
                'partyNature' => 'INDIVIDUAL',
                'officialName' => 'Visitor test '.$suffix.' '.$index,
                'commercialRole' => $role,
            ])->assertOk()->json('partyId');
            $url = "/crm/parties/{$partyId}/commercial-brands";
            $input = [
                'brandId' => $brandId,
                'relationship' => $role,
                'areas' => [['provinceId' => (int) $province->ProvinceID, 'countyId' => null]],
            ];
            $version = $this->postJson($url, $input)->assertOk()->json('version');
            $this->assertMatchesRegularExpression('/^0x[0-9a-f]{16}$/i', $version);
            $this->assertSame($depth, (int) DB::selectOne('SELECT @@TRANCOUNT AS Depth')->Depth);
            $link = $this->getJson($url)->assertOk()->assertJsonCount(1, 'items')->json('items.0');
            $this->assertSame($version, $link['CommercialVersion']);
            $this->assertSame($role, $link['CommercialRelationship']);
            [$supplierOptions, $brandOptions] = DB::selectResultSets(
                'EXEC dbo.sp_GetCommerceProductLookups @Search=?, @Party=?',
                ['Visitor test '.$suffix.' '.$index, $partyId]
            );
            $this->assertCount($role === 'SUPPLIER' ? 1 : 0, $supplierOptions);
            $this->assertCount($role === 'SUPPLIER' ? 1 : 0, $brandOptions);
            $this->assertEquals($input['areas'], json_decode($link['SalesAreas'], true, flags: JSON_THROW_ON_ERROR));
            $this->assertFalse((bool) $link['DirectSalesEnabled']);
            if ($role === 'SUPPLIER') {
                $this->postJson($url, $input + ['version' => $link['CommercialVersion'], 'directSales' => true])->assertOk();
                $this->getJson($url)->assertOk()->assertJsonPath('items.0.DirectSalesEnabled', '1');
            }
        }
    }
}
