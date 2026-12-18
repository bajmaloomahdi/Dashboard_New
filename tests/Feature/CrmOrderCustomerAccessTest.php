<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

class CrmOrderCustomerAccessTest extends TestCase
{
    public function test_rule_save_passes_all_selected_customers(): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn([(object) ['PermissionCode' => 'VISITOR_ACCOUNT_EDIT_ACCESS']]);
        DB::shouldReceive('statement')->once()->with('EXEC dbo.sp_Crm_SaveOrderCustomerRule ?,?,?,?,?,?,?,?,?,?,?', [
            42, 4, 15, 8, 9, 'SELECTED', '[]', '[]', 1, 'SAVE', '[16,25,39]',
        ])->andReturnTrue();

        $this->postJson('/crm/parties/15/people/4/order-customers/rules', [
            'action' => 'SAVE', 'rule' => 8, 'brand' => 9, 'mode' => 'SELECTED',
            'active' => true, 'customers' => [16, 25, 39],
        ])->assertOk()->assertJsonPath('success', true);
    }

    public function test_customer_lookup_uses_the_session_actor(): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);

        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])
            ->andReturn([(object) ['Url' => '/commerce/checkout']]);
        DB::shouldReceive('select')->once()
            ->with('EXEC dbo.sp_Crm_GetAuthorizedOrderCustomers ?,?,?,?', [42, '9', '15', null])
            ->andReturn([]);

        $this->getJson('/crm/order-customers?brand=9&party=15&actor=99&person=99')
            ->assertOk()->assertExactJson(['items' => []]);
    }

    public function test_customer_lookup_requires_order_entry_permission(): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        DB::shouldReceive('select')->once()->with('EXEC dbo.sp_GetUserMenus @UserID=?', [42])->andReturn([]);

        $this->getJson('/crm/order-customers?brand=9&party=15')->assertForbidden();
    }

    public function test_rule_save_supports_all_brands_and_batches_selected_brands(): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn([(object) ['PermissionCode' => 'VISITOR_ACCOUNT_EDIT_ACCESS']]);
        DB::shouldReceive('transaction')->once()->andReturnUsing(fn ($callback) => $callback());
        foreach ([null, 9, 12] as $brand) {
            DB::shouldReceive('statement')->once()->ordered()->with('EXEC dbo.sp_Crm_SaveOrderCustomerRule ?,?,?,?,?,?,?,?,?,?,?', [
                42, 4, 15, null, $brand, 'CLASSIFIED', '[22]', '[]', 1, 'SAVE', '[]',
            ])->andReturnTrue();
        }
        $rule = ['action' => 'SAVE', 'mode' => 'CLASSIFIED', 'active' => true, 'types' => [22]];
        $url = '/crm/parties/15/people/4/order-customers/rules';
        $this->postJson($url, $rule + ['brands' => []])->assertOk();
        $this->postJson($url, $rule + ['brands' => [12, 9]])->assertOk();
    }

    public function test_unprivileged_user_cannot_manage_rules(): void
    {
        $user = new User;
        $user->UserID = 42;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn([(object) ['PermissionCode' => 'CRM_MANAGE_PARTIES']]);

        $this->postJson('/crm/parties/15/people/4/order-customers/rules', [])
            ->assertForbidden();
    }
}
