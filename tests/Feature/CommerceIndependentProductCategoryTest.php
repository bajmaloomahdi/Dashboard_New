<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use Tests\TestCase;

class CommerceIndependentProductCategoryTest extends TestCase
{
    use DatabaseTransactions;

    public function test_product_can_be_created_and_edited_with_an_active_group_unmapped_to_its_brand(): void
    {
        $this->actingAs(User::findOrFail(2));
        $tag = 'P260 '.Str::uuid();
        $supplier = (int) $this->postJson('/crm/parties', [
            'partyNature' => 'LEGAL', 'officialName' => $tag, 'commercialRole' => 'SUPPLIER',
            'identifierNumber' => (string) random_int(10_000_000_000, 99_999_999_999),
        ])->assertOk()->json('partyId');
        $root = (int) $this->postJson('/crm/product-categories', ['displayName' => $tag])->assertOk()->json('productCategoryId');
        $category = (int) $this->postJson('/crm/product-categories', [
            'displayName' => $tag.' subgroup', 'parentCategoryId' => $root,
        ])->assertOk()->json('productCategoryId');
        $links = [];
        foreach ([' first', ' second'] as $suffix) {
            $brand = (int) $this->postJson('/crm/brands', ['name' => $tag.$suffix])->assertOk()->json('brandId');
            $links[] = (int) $this->postJson("/crm/parties/{$supplier}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            ])->assertOk()->json('partyBrandId');
        }
        $this->assertSame(0, DB::table('CrmPartyBrandCategories')->whereIn('PartyBrandID', $links)->count());
        $options = fn (int $link) => collect($this->getJson("/commerce/products/lookups?party={$supplier}&partyBrand={$link}")
            ->assertOk()->json('categories'))->keyBy('value');
        $entry = $options($links[0])->get($category);
        $this->assertSame($root, (int) $entry['ParentCategoryID']);
        $this->assertStringContainsString(' / ', $entry['label']);
        $this->assertTrue($options($links[1])->has($category));
        $this->getJson('/commerce/products/lookups?suppliersOnly=1')->assertOk()->assertJsonMissingPath('categories');

        $base = [
            'SupplierPartyID' => $supplier, 'ProductCode' => '1004', 'Name' => $tag, 'IsActive' => true,
            'PartyBrandID' => $links[0],
        ];
        $product = (int) $this->postJson('/commerce/products', $base)->assertOk()->json('ProductID');
        $path = "/commerce/products/{$product}";
        $this->putJson($path, $base + ['ProductCategoryID' => $category])->assertOk();
        $this->putJson($path, array_replace($base, ['PartyBrandID' => $links[1], 'ProductCategoryID' => $category]))->assertOk();
        $this->assertDatabaseHas('CommerceProducts', ['ProductID' => $product, 'PartyBrandID' => $links[1], 'ProductCategoryID' => $category]);
        $this->postJson('/commerce/products', array_replace($base, ['ProductCode' => '1005', 'ProductCategoryID' => $category]))->assertOk();
    }
}
