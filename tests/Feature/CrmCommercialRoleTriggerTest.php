<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

final class CrmCommercialRoleTriggerTest extends TestCase
{
    use DatabaseTransactions;

    public function test_compatible_multirow_role_changes_keep_relationships_and_record_history(): void
    {
        $this->actingAs(User::findOrFail(2));
        $supplier = $this->party('SUPPLIER');
        $agent = $this->party('SALES_AGENT');
        $this->link($supplier, 'SUPPLIER');
        $this->link($agent, 'SALES_AGENT');
        $linksBefore = DB::select('SELECT * FROM dbo.CrmPartyBrands WHERE PartyID IN (?,?) ORDER BY PartyBrandID', [$supplier, $agent]);

        $this->assertSame(2, DB::update("UPDATE dbo.CrmParties SET CommercialRole=CASE WHEN PartyID=? THEN 'SALES_AGENT' ELSE 'SUPPLIER' END WHERE PartyID IN (?,?)", [$supplier, $supplier, $agent]));
        $this->assertSame('SALES_AGENT', DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$supplier]));
        $this->assertSame('SUPPLIER', DB::scalar('SELECT CommercialRole FROM dbo.CrmParties WHERE PartyID=?', [$agent]));
        $this->assertEquals($linksBefore, DB::select('SELECT * FROM dbo.CrmPartyBrands WHERE PartyID IN (?,?) ORDER BY PartyBrandID', [$supplier, $agent]));

        $description = 'Role trigger history '.bin2hex(random_bytes(5));
        DB::update('UPDATE dbo.CrmParties SET CommercialRole=CommercialRole,Description=?,UserID_LastUpdate=2 WHERE PartyID IN (?,?)', [$description, $supplier, $agent]);
        $history = DB::select("SELECT RecordID,OldValue,NewValue,ChangedBy FROM dbo.CrmRecordHistory WHERE SourceTable='CrmParties' AND RecordID IN (?,?) AND FieldName='Description' AND NewValue=? AND ActionType='UPDATE' ORDER BY RecordID", [$supplier, $agent, $description]);
        $this->assertCount(2, $history);
        $this->assertEquals([2, 2], array_map('intval', array_column($history, 'ChangedBy')));
        $this->assertSame([$description, $description], array_column($history, 'NewValue'));
    }

    public function test_direct_multirow_update_rejects_incompatible_brand_without_partial_changes(): void
    {
        $this->actingAs(User::findOrFail(2));
        $supplier = $this->party('SUPPLIER');
        $agent = $this->party('SALES_AGENT');
        $this->link($supplier, 'SUPPLIER');
        $this->link($agent, 'SALES_AGENT');

        $this->assertRejected("UPDATE dbo.CrmParties SET CommercialRole=CASE WHEN PartyID=? THEN 'SALES_AGENT' ELSE 'CUSTOMER' END,Description=N'Rejected role change',UserID_LastUpdate=2 WHERE PartyID IN (?,?)", [$supplier, $supplier, $agent], 'ارتباط تجاری برند');
        // A trigger exception can roll back the entire enclosing fixture transaction.
        // Otherwise both original roles must still be present, with neither row partially updated.
        $roles = array_column(DB::select('SELECT PartyID,CommercialRole FROM dbo.CrmParties WHERE PartyID IN (?,?)', [$supplier, $agent]), 'CommercialRole', 'PartyID');
        if ($roles === []) {
            $this->assertSame(0, (int) DB::scalar('SELECT COUNT(*) FROM dbo.CrmPartyBrands WHERE PartyID IN (?,?)', [$supplier, $agent]));
        } else {
            $this->assertCount(2, $roles);
            $this->assertSame('SUPPLIER', $roles[$supplier]);
            $this->assertSame('SALES_AGENT', $roles[$agent]);
        }
        $this->assertSame(0, (int) DB::scalar("SELECT COUNT(*) FROM dbo.CrmRecordHistory WHERE SourceTable='CrmParties' AND RecordID IN (?,?) AND NewValue=N'Rejected role change'", [$supplier, $agent]));
    }

    public function test_direct_null_role_is_rejected_even_for_inactive_typed_links(): void
    {
        $this->actingAs(User::findOrFail(2));
        $seller = $this->party('SUPPLIER');
        $link = $this->link($seller, 'SUPPLIER');
        $this->postJson("/crm/parties/{$seller}/commercial-brands", ['brandId' => $link['brandId'], 'relationship' => 'SUPPLIER', 'active' => false, 'version' => $link['version']])->assertOk();
        $this->assertRejected('UPDATE dbo.CrmParties SET CommercialRole=NULL WHERE PartyID=?', [$seller], 'ارتباط تجاری برند');
    }

    public function test_direct_role_change_rejects_operational_access_without_brand_links(): void
    {
        $this->actingAs(User::findOrFail(2));
        $seller = $this->party('SUPPLIER');
        $person = (int) $this->postJson('/crm/persons', ['titleId' => (int) DB::scalar('SELECT MIN(TitleID) FROM dbo.CrmTitles WHERE IsActive=1'), 'firstName' => 'Role trigger', 'lastName' => bin2hex(random_bytes(5))])->assertOk()->json('personId');
        $relation = (int) $this->postJson('/crm/relations', ['partyId' => $seller, 'personId' => $person, 'roleIds' => []])->assertOk()->json('relationId');
        $role = (int) DB::scalar("SELECT ContactRoleID FROM dbo.CrmContactRoles WHERE Code='MARKETER' AND IsActive=1");
        $this->postJson("/crm/relations/{$relation}/commercial-account", ['active' => true, 'allBrands' => true, 'roleIds' => [$role], 'partyBrandIds' => [],
            'username' => 'role-trigger-'.bin2hex(random_bytes(6)), 'password' => bin2hex(random_bytes(16))])->assertOk();
        $this->assertSame(0, (int) DB::scalar('SELECT COUNT(*) FROM dbo.CrmPartyBrands WHERE PartyID=?', [$seller]));
        $this->assertRejected("UPDATE dbo.CrmParties SET CommercialRole='CUSTOMER' WHERE PartyID=?", [$seller], 'دسترسی سفارش‌گیری فعال');
    }

    public function test_direct_role_change_rejects_customer_purchase_policy_without_brand_links(): void
    {
        $this->actingAs(User::findOrFail(2));
        $customer = $this->party('CUSTOMER');
        $category = (int) $this->postJson('/crm/product-categories', ['displayName' => 'Role trigger policy '.bin2hex(random_bytes(5))])->assertOk()->json('productCategoryId');
        $this->postJson("/crm/parties/{$customer}/purchase-policy", ['restrictBrands' => false, 'restrictCategories' => true,
            'brands' => [], 'categories' => [$category], 'version' => null])->assertOk();
        $this->assertRejected("UPDATE dbo.CrmParties SET CommercialRole='SUPPLIER' WHERE PartyID=?", [$customer], 'محدودیت خرید فعال مشتری');
    }

    public function test_insert_and_delete_history_remain_intact(): void
    {
        $this->actingAs(User::findOrFail(2));
        $party = $this->party('SUPPLIER');
        $name = DB::scalar('SELECT OfficialName FROM dbo.CrmParties WHERE PartyID=?', [$party]);
        $this->assertSame($name, DB::scalar("SELECT NewValue FROM dbo.CrmRecordHistory WHERE SourceTable='CrmParties' AND RecordID=? AND FieldName='OfficialName' AND ActionType='INSERT'", [$party]));
        $deleted = DB::selectOne("EXEC dbo.sp_Crm_DeleteRecord @EntityCode='PARTY',@RecordID=?,@UserID=2", [$party]);
        $this->assertSame(1, (int) $deleted->Success);
        $history = DB::selectOne("SELECT OldValue,ChangedBy FROM dbo.CrmRecordHistory WHERE SourceTable='CrmParties' AND RecordID=? AND FieldName='OfficialName' AND ActionType='DELETE'", [$party]);
        $this->assertSame($name, $history->OldValue);
        $this->assertSame(2, (int) $history->ChangedBy);
    }

    private function party(string $role): int
    {
        return (int) $this->postJson('/crm/parties', ['partyNature' => 'INDIVIDUAL', 'officialName' => 'Role trigger '.bin2hex(random_bytes(5)), 'commercialRole' => $role])->assertOk()->json('partyId');
    }

    private function link(int $party, string $relationship): array
    {
        $brand = (int) $this->postJson('/crm/brands', ['name' => 'Role trigger '.bin2hex(random_bytes(5))])->assertOk()->json('brandId');
        return $this->postJson("/crm/parties/{$party}/commercial-brands", ['brandId' => $brand, 'relationship' => $relationship])->assertOk()->json() + ['brandId' => $brand];
    }

    private function assertRejected(string $statement, array $bindings, string $reason): void
    {
        try {
            DB::update($statement, $bindings);
            $this->fail('An incompatible direct commercial-role update was accepted.');
        } catch (QueryException $error) {
            $this->assertSame(51024, (int) $error->errorInfo[1]);
            $this->assertStringContainsString($reason, $error->errorInfo[2]);
        }
    }
}
