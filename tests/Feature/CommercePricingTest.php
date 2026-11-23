<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class CommercePricingTest extends TestCase
{
    public function test_pricing_requires_the_menu(): void
    {
        $this->login(false);

        $this->getJson('/commerce/pricing/12')->assertForbidden();
        $this->postJson('/commerce/pricing/12/status', [])->assertForbidden();
    }

    public function test_preview_binds_packages_and_customer_types_and_preserves_19_digit_prices(): void
    {
        $this->login();
        DB::shouldReceive('selectResultSets')->once()->with(
            'EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?',
            [41, 12, '2026-12-01', '[{"position":2,"quantity":"2"},{"position":0,"quantity":"6"}]', '[7,8]', null],
        )->andReturn([
            [(object) ['Status' => 'PRICED', 'SaleAmount' => '9999999999999999999', 'BaseQuantity' => '78']],
            [(object) ['Position' => 2, 'BaseFactor' => '36']],
        ]);

        $this->postJson('/commerce/pricing/preview', [
            'product' => 12, 'asOf' => '2026-12-01', 'types' => [7, 8],
            'packages' => [['position' => 2, 'quantity' => '2'], ['position' => 0, 'quantity' => '6']],
            'actor' => 99,
        ])->assertOk()->assertJsonPath('price.SaleAmount', '9999999999999999999')->assertJsonPath('price.BaseQuantity', '78');
    }

    public function test_invalid_money_is_rejected_before_calling_sql(): void
    {
        $this->login();

        foreach (['-1', '1.1', '10000000000000000000', '12,000'] as $amount) {
            $this->postJson('/commerce/pricing', [
                'effectiveFrom' => '2026-12-01',
                'description' => 'سند آزمایشی',
                'items' => [['productId' => 12, 'priceType' => 'SALE_BASE', 'amount' => $amount]],
            ])->assertUnprocessable()->assertJsonValidationErrors('items.0.amount');
        }
    }

    public function test_cancellation_requires_a_reason(): void
    {
        $this->login();
        $this->postJson('/commerce/pricing/12/status', [
            'action' => 'CANCEL', 'revision' => '0000000000000001',
        ])->assertUnprocessable()->assertJsonValidationErrors('reason');
    }

    public function test_header_can_be_saved_without_items_and_requires_description_and_valid_dates(): void
    {
        $this->login();
        $header = ['effectiveFrom' => '2026-12-01', 'effectiveTo' => '2026-12-01', 'items' => []];
        $this->postJson('/commerce/pricing', $header)->assertUnprocessable()->assertJsonValidationErrors('description');
        $this->postJson('/commerce/pricing', array_replace($header, ['description' => 'سند', 'effectiveTo' => '2026-11-30']))
            ->assertUnprocessable()->assertJsonValidationErrors('effectiveTo');
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_SaveCommercePricingDocument ?,?,?,?,?,?,?,?', [
            41, null, null, '2026-12-01', '2026-12-01', 'سند', '[]', null,
        ])->andReturn((object) ['DocumentID' => 12]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetCommercePricingDocument ?,?', [41, 12])
            ->andReturn([[(object) ['DocumentID' => 12, 'Status' => 'DRAFT']], []]);
        $this->postJson('/commerce/pricing', $header + ['description' => 'سند'])
            ->assertOk()->assertJsonPath('document.Status', 'DRAFT')->assertJsonCount(0, 'items');
    }

    private function login(bool $menu = true): void
    {
        $user = new User;
        $user->UserID = 41;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])
            ->andReturn($menu ? [(object) ['Url' => '/commerce/pricing']] : []);
    }
}
