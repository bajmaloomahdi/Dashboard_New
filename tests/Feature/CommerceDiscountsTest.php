<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class CommerceDiscountsTest extends TestCase
{
    public function test_document_grids_bind_multiple_dates_and_priorities_before_pagination(): void
    {
        $this->signIn();

        foreach (['gifts' => 'Gift', 'discounts' => 'Discount'] as $route => $module) {
            DB::shouldReceive('selectResultSets')->once()->with("EXEC dbo.sp_GetCommerce{$module}Documents ?,?,?,?,?,?,?,?,?,?", [
                42, 3, 20, null, '["DRAFT","APPROVED"]', 'id', 1, '["1","3"]', '["NONE","2026-11-23"]', '["2026-11-20"]',
            ])->andReturn([[], [(object) ['Total' => 29]], [(object) ['Priority' => 3]], [(object) ['EndDate' => null]], []]);

            $query = http_build_query([
                'page' => 3, 'statuses' => ['DRAFT', 'APPROVED'], 'priorities' => [1, 3],
                'endDates' => ['NONE', '2026-11-23'], 'startDates' => ['2026-11-20'],
            ]);
            $this->getJson('/commerce/'.$route.'/documents?'.$query)
                ->assertOk()->assertJsonPath('total', 29)->assertJsonPath('priorities.0', 3)->assertJsonPath('endDates.0', null);
        }
    }

    public function test_preview_binds_purchase_and_payment_and_keeps_amounts_exact(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [17])
            ->andReturn((object) ['IsActive' => 1, 'CooperationEndedAt' => null]);
        $items = [['productId' => 12, 'unitId' => 2, 'quantity' => 4, 'unitPrice' => '9007199254740993']];
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceDiscounts ?,?,?,?,?,?', [
            42, 17, null, '2026-11-23', 'NON_CASH', json_encode($items),
        ])->andReturn([[], [], [], [['PayableRial' => '36028797018963972']]]);

        $this->postJson('/commerce/discounts/preview', [
            'actor' => 99, 'party' => 17, 'date' => '2026-11-23', 'payment' => 'NON_CASH', 'items' => $items,
        ])->assertOk()->assertJsonPath('summary.0.PayableRial', '36028797018963972');
    }

    public function test_discount_rule_binds_the_basket_customer_conditions_and_payment(): void
    {
        $this->signIn();
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceDiscountRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?', [
            42, 15, null, 9, 'LINE', 6, 'CASH', 100, 5000, 1, 1, '[12,13]', '[4,5]', '[7]',
        ])->andReturnTrue();

        $this->postJson('/commerce/discounts/documents/15/rules', [
            'version' => 9, 'appliesTo' => 'LINE', 'brand' => 6, 'payment' => 'CASH', 'minQuantity' => 100,
            'minAmount' => 5000, 'priority' => 1, 'active' => true, 'products' => [12, 13], 'types' => [4, 5], 'activities' => [7],
        ])->assertOk()->assertJsonPath('success', true);
    }

    public function test_large_rule_minimum_amount_round_trips_as_an_exact_integer_string(): void
    {
        $this->signIn();
        $amount = '9007199254740993';
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetCommerceDiscountDocument ?,?', [42, 15])
            ->andReturn([[(object) ['DocumentID' => 15]], [(object) ['MinAmount' => (int) $amount]]]);
        $this->getJson('/commerce/discounts/documents/15')->assertOk()->assertJsonPath('rules.0.MinAmount', $amount);

        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceDiscountRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?', [
            42, 15, 99, 9, 'LINE', null, null, null, $amount, 1, 1, '[12]', '[]', '[]',
        ])->andReturnTrue();
        $this->putJson('/commerce/discounts/documents/15/rules/99', [
            'version' => 9, 'appliesTo' => 'LINE', 'minAmount' => $amount, 'priority' => 1,
            'active' => true, 'products' => [12], 'types' => [], 'activities' => [],
        ])->assertOk()->assertJsonPath('success', true);
    }

    public function test_supplier_condition_is_optional_and_clearable_without_resetting_other_conditions(): void
    {
        $this->signIn();
        $base = [42, 15, 99, 9, 'LINE', null, null, null, null, 1, 1, '[12]', '[]', '[]'];
        $command = 'EXEC dbo.sp_SaveCommerceDiscountRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?';
        DB::shouldReceive('statement')->once()->with($command, [...$base, null, null, '[5,6]'])->andReturnTrue();
        DB::shouldReceive('statement')->once()->with($command, [...$base, null, null, '[]'])->andReturnTrue();
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceDiscountRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?', $base)->andReturnTrue();
        $payload = ['version' => 9, 'appliesTo' => 'LINE', 'priority' => 1, 'active' => true,
            'products' => [12], 'types' => [], 'activities' => []];
        foreach ([[5, 6], []] as $suppliers) {
            $this->putJson('/commerce/discounts/documents/15/rules/99', $payload + ['suppliers' => $suppliers])->assertOk();
        }
        $this->putJson('/commerce/discounts/documents/15/rules/99', $payload)->assertOk();
        $this->putJson('/commerce/discounts/documents/15/rules/99', $payload + ['suppliers' => [5, 5]])
            ->assertUnprocessable()->assertJsonValidationErrors('suppliers.0');
    }

    public function test_supplier_lookup_uses_the_existing_view_permission_and_returns_seventh_result_set(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_GetCommerceDiscountLookups ?,?,?,?,?,?,?,?,?,?', [
            42, null, null, '[]', null, 0, '[]', '[]', '[5]', 1,
        ])->andReturn([[], [], [], [], [], [], [['SupplierPartyID' => 5, 'Name' => 'Supplier']]]);
        $this->getJson('/commerce/discounts/lookups?includeSuppliers=1&suppliers%5B%5D=5')
            ->assertOk()->assertJsonPath('suppliers.0.SupplierPartyID', 5);
    }

    public function test_gift_preview_passes_payment_only_when_supplied(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [17])
            ->andReturn((object) ['IsActive' => 1, 'CooperationEndedAt' => null]);
        $items = [['productId' => 12, 'unitId' => 2, 'quantity' => 4]];
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?', [
            42, 17, null, '2026-11-23', json_encode($items), 'CASH',
        ])->andReturn([[['RuleID' => 10]], [], []]);

        $this->postJson('/commerce/gifts/preview', [
            'party' => 17, 'date' => '2026-11-23', 'payment' => 'CASH', 'items' => $items,
        ])->assertOk()->assertJsonPath('awards.0.RuleID', 10);
    }

    public function test_invalid_payment_is_rejected(): void
    {
        $this->signIn();
        DB::shouldReceive('selectResultSets')->never();
        $this->postJson('/commerce/discounts/preview', [
            'party' => 17, 'date' => '2026-11-23', 'payment' => 'OTHER',
            'items' => [['productId' => 12, 'unitId' => 2, 'quantity' => 4, 'unitPrice' => '100']],
        ])->assertUnprocessable()->assertJsonValidationErrors('payment');
    }

    private function signIn(): void
    {
        $user = new User;
        $user->UserID = 42;
        $user->IsActive = true;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn(array_map(fn ($code) => (object) ['PermissionCode' => $code], [
                'COMMERCE_DISCOUNT_VIEW', 'COMMERCE_DISCOUNT_EDIT', 'COMMERCE_GIFT_VIEW',
            ]));
    }
}
