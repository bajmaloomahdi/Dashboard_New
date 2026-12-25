<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use PDOException;
use Tests\TestCase;

class CommerceGiftsTest extends TestCase
{
    public function test_tiered_model_validation_rejects_invalid_ranges_before_sql(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->never();

        foreach ([
            [[['min' => 1, 'gift' => 1]], 'tiers.0.max'],
            [[['min' => 1, 'max' => 0, 'gift' => 1]], 'tiers.0.max'],
            [[['min' => 1, 'max' => 4.5, 'gift' => 1]], 'tiers.0.max'],
            [[['min' => 2, 'max' => 1, 'gift' => 1]], 'tiers.0.max'],
            [[['min' => 8, 'max' => 20, 'gift' => 1], ['min' => 1, 'max' => 8, 'gift' => 2]], 'tiers.0.min'],
        ] as [$tiers, $field]) {
            $this->postJson('/commerce/gifts/models', ['title' => 'Ranges', 'method' => 'TIERED', 'tiers' => $tiers])
                ->assertUnprocessable()->assertJsonValidationErrors($field);
        }
    }

    public function test_preview_binds_authenticated_actor_and_returns_separate_quantities(): void
    {
        $this->signIn();
        DB::shouldReceive('selectOne')->once()->with('EXEC dbo.sp_Crm_GetParty @PartyID = ?', [17])
            ->andReturn((object) ['IsActive' => 1, 'CooperationEndedAt' => null]);
        $items = [['productId' => 12, 'unitId' => 2, 'quantity' => 4], ['productId' => 13, 'unitId' => 1, 'quantity' => 60]];
        $delivery = [['ProductID' => 12, 'PurchaseQuantity' => '40', 'GiftQuantity' => '20', 'TotalDeliveryQuantity' => '60']];
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?', [
            42, 17, null, '2026-11-23', json_encode($items),
        ])->andReturn([[['RuleID' => 10]], [['RuleID' => 10, 'ProductID' => 12]], $delivery]);

        $this->postJson('/commerce/gifts/preview', ['actor' => 99, 'party' => 17, 'date' => '2026-11-23', 'items' => $items])
            ->assertOk()->assertJsonPath('awards.0.RuleID', 10)->assertJsonPath('delivery.0.TotalDeliveryQuantity', '60');
    }

    public function test_rule_saves_all_basket_members_and_customer_criteria(): void
    {
        $this->signIn();
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceGiftRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?', [
            42, 15, null, 9, 'BASKET', null, 1, 12, 2, 1, 1, '[12,13,14]', '[4,5]', '[7]',
        ])->andReturnTrue();

        $this->postJson('/commerce/gifts/documents/15/rules', [
            'version' => 9, 'scope' => 'BASKET', 'purchaseUnit' => 1, 'giftProduct' => 12,
            'giftUnit' => 2, 'priority' => 1, 'active' => true, 'products' => [12, 13, 14], 'types' => [4, 5], 'activities' => [7],
        ])->assertOk()->assertJsonPath('success', true);
    }

    public function test_supplier_condition_does_not_change_the_explicit_gift_product(): void
    {
        $this->signIn();
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceGiftRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?', [
            42, 15, null, 9, 'SINGLE', null, 1, 13, 4, 1, 1, '[12]', '[]', '[]', null, null, '[]', '[]', '[8]',
        ])->andReturnTrue();
        $this->postJson('/commerce/gifts/documents/15/rules', [
            'version' => 9, 'scope' => 'SINGLE', 'purchaseUnit' => 1, 'giftProduct' => 13, 'giftUnit' => 4,
            'priority' => 1, 'active' => true, 'products' => [12], 'types' => [], 'activities' => [],
            'brands' => [], 'categories' => [], 'suppliers' => [8],
        ])->assertOk()->assertJsonPath('success', true);
    }

    public function test_sql_permission_denial_returns_forbidden(): void
    {
        $this->signIn();
        $bindings = [42, 15, 'APPROVED'];
        $statement = 'EXEC dbo.sp_SetCommerceGiftDocumentStatus ?,?,?';
        $error = new PDOException('Gift permission denied.');
        $error->errorInfo = ['42000', 51270, 'Gift permission denied.'];
        DB::shouldReceive('statement')->once()->with($statement, $bindings)
            ->andThrow(new QueryException('sqlsrv', $statement, $bindings, $error));

        $this->postJson('/commerce/gifts/documents/15/status', ['status' => 'APPROVED'])->assertForbidden();
    }

    public function test_write_permission_is_rechecked_before_validation_after_revocation(): void
    {
        $user = new User;
        $user->UserID = 42;
        $user->IsActive = true;
        $this->actingAs($user);

        DB::shouldReceive('select')->twice()->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn(
                [(object) ['PermissionCode' => 'COMMERCE_GIFT_EDIT']],
                [(object) ['PermissionCode' => 'COMMERCE_GIFT_VIEW']],
            );
        DB::shouldReceive('selectOne')->never();

        $this->postJson('/commerce/gifts/documents', [])->assertUnprocessable();
        $this->postJson('/commerce/gifts/documents', [])->assertForbidden();
    }

    public function test_category_rule_saves_without_explicit_products_or_units_for_same_product_gifts(): void
    {
        $this->signIn();
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_SaveCommerceGiftRule ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?', [
            42, 15, null, 9, 'GROUP', null, null, null, null, 1, 1, '[]', '[]', '[]', 6,
        ])->andReturnTrue();

        $this->postJson('/commerce/gifts/documents/15/rules', [
            'version' => 9, 'scope' => 'GROUP', 'category' => 6,
            'priority' => 1, 'active' => true, 'products' => [], 'types' => [], 'activities' => [],
        ])->assertOk()->assertJsonPath('success', true);
    }

    private function signIn(): void
    {
        $user = new User;
        $user->UserID = 42;
        $user->IsActive = true;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn(array_map(fn ($code) => (object) ['PermissionCode' => $code], [
                'COMMERCE_GIFT_VIEW', 'COMMERCE_GIFT_EDIT', 'COMMERCE_GIFT_APPROVE',
            ]));
    }
}
