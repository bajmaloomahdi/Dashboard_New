<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use PDOException;
use Tests\TestCase;

class CommerceOrderSimulatorTest extends TestCase
{
    public function test_missing_price_keeps_gifts_and_skips_financial_engine(): void
    {
        $this->signIn();
        $items = [
            ['productId' => 10, 'unitId' => 1, 'quantity' => 2],
            ['productId' => 10, 'unitId' => 2, 'quantity' => 1],
            ['productId' => 11, 'unitId' => 1, 'quantity' => 1],
        ];
        $json = json_encode($items);
        $groups = [
            (object) ['ProductID' => 10, 'Packages' => '[{"position":0,"quantity":"2"},{"position":1,"quantity":"1"}]'],
            (object) ['ProductID' => 11, 'Packages' => '[{"position":0,"quantity":"1"}]'],
        ];
        $lines = [
            (object) ['LineID' => 1, 'ProductID' => 10, 'UnitID' => 1, 'Quantity' => 2, 'Position' => 0],
            (object) ['LineID' => 2, 'ProductID' => 10, 'UnitID' => 2, 'Quantity' => 1, 'Position' => 1],
            (object) ['LineID' => 3, 'ProductID' => 11, 'UnitID' => 1, 'Quantity' => 1, 'Position' => 0],
        ];
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_PrepareCommerceOrderSimulation ?,?,?,?', [42, 7, null, $json])
            ->andReturn([$lines, $groups]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?', [42, 10, '2026-11-23', $groups[0]->Packages, null, 7])
            ->andReturn([[(object) ['Status' => 'PRICED']], [(object) ['Position' => 0, 'PackageSaleAmount' => '7'], (object) ['Position' => 1, 'PackageSaleAmount' => '70']]]);
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceProductPrice ?,?,?,?,?,?', [42, 11, '2026-11-23', $groups[1]->Packages, null, 7])
            ->andReturn([[(object) ['Status' => 'NO_VALID_PRICE']], [(object) ['Position' => 0, 'PackageSaleAmount' => null]]]);
        $award = (object) ['RuleID' => 5, 'GiftProductID' => 12, 'GiftQuantity' => '1'];
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_ResolveCommerceGifts ?,?,?,?,?,?', [42, 7, null, '2026-11-23', $json, 'CASH'])
            ->andReturn([[$award], []]);
        DB::shouldReceive('selectResultSets')->never()->withArgs(fn ($sql) => str_contains($sql, 'sp_ResolveCommerceDiscounts'));
        DB::shouldReceive('selectResultSets')->once()->with('EXEC dbo.sp_DescribeCommerceOrderSimulation ?,?,?,?,?', [42, json_encode([$award]), '[]', null, null])
            ->andReturn([[(object) ['RuleID' => 5, 'Priority' => 1]], [], [], [(object) ['TotalDiscountRial' => null]]]);

        $this->postJson('/commerce/order-simulator/calculate', ['actor' => 999, 'party' => 7, 'date' => '2026-11-23', 'payment' => 'CASH', 'items' => $items])
            ->assertOk()->assertJsonPath('complete', false)->assertJsonPath('summary', null)->assertJsonPath('lines.0.UnitPrice', '7')
            ->assertJsonPath('lines.1.UnitPrice', '70')->assertJsonPath('lines.2.UnitPrice', null)->assertJsonPath('awards.0.Priority', 1);
    }

    public function test_simulator_permission_is_required(): void
    {
        $this->signIn();
        $error = new PDOException('Permission denied.');
        $error->errorInfo = ['42000', 51280, 'Permission denied.'];
        $command = 'EXEC dbo.sp_RequireCommerceOrderSimulation ?';
        DB::shouldReceive('statement')->once()->with($command, [42])
            ->andThrow(new QueryException('sqlsrv', $command, [42], $error));

        $this->get('/commerce/order-simulator')->assertForbidden();
    }

    private function signIn(): void
    {
        $user = new User;
        $user->UserID = 42;
        $user->IsActive = true;
        $this->actingAs($user);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [42])
            ->andReturn(array_map(fn ($code) => (object) ['PermissionCode' => $code], [
                'COMMERCE_ORDER_SIMULATOR_VIEW', 'COMMERCE_PRICING_VIEW', 'COMMERCE_GIFT_VIEW', 'COMMERCE_DISCOUNT_VIEW',
            ]));
    }
}
