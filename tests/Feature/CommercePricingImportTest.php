<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\DatabaseTransactions;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

final class CommercePricingImportTest extends TestCase
{
    use CreatesPermissionlessUser;
    use DatabaseTransactions;

    public function test_excel_import_preserves_prices_identifiers_and_the_approval_workflow(): void
    {
        $admin = User::findOrFail(2);
        $this->actingAs($admin);
        $tag = 'P269 '.bin2hex(random_bytes(5));
        $party = fn ($role, $suffix) => (int) $this->postJson('/crm/parties', [
            'partyNature' => 'INDIVIDUAL', 'officialName' => $tag.' '.$suffix, 'commercialRole' => $role,
        ])->assertOk()->json('partyId');
        $supplier = $party('SUPPLIER', 'supplier A');
        $other = $party('SUPPLIER', 'supplier B');
        $emptySupplier = $party('SUPPLIER', 'no products');
        $customer = $party('CUSTOMER', 'customer');
        $brandLink = function (int $party, string $suffix) use ($tag): int {
            $brand = $this->postJson('/crm/brands', ['name' => $tag.' '.$suffix])->assertOk()->json('brandId');

            return (int) $this->postJson("/crm/parties/{$party}/commercial-brands", [
                'brandId' => $brand, 'relationship' => 'SUPPLIER', 'directSales' => true,
            ])->assertOk()->json('partyBrandId');
        };
        $link = $brandLink($supplier, 'A');
        $otherLink = $brandLink($other, 'B');
        $makeProduct = fn (int $party, int $brand, string $code) => (int) DB::scalar(
            'EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,?,NULL,1,2',
            [$party, $code, $tag.' '.$code, $brand],
        );
        $first = $makeProduct($supplier, $link, '0001');
        $outside = $makeProduct($supplier, $link, 'Outside');
        $secondSupplierProduct = $makeProduct($other, $otherLink, '0001');
        $otherOnly = $makeProduct($other, $otherLink, 'OnlyB');
        // One batch of existing product saves creates isolated fixtures. The test rolls back all writes.
        $sets = DB::selectResultSets("
            DECLARE @party int=?,@link int=?,@prefix nvarchar(200)=?,@i int=2,@code nvarchar(80),@name nvarchar(200);
            WHILE @i<=1000
            BEGIN
                SET @code=RIGHT('0000'+CONVERT(varchar(4),@i),4);
                SET @name=CONCAT(@prefix,N' ',@code);
                EXEC dbo.sp_SaveCommerceProduct NULL,@party,@code,@name,NULL,NULL,NULL,@link,NULL,1,2;
                SET @i+=1;
            END
        ", [$supplier, $link, $tag]);
        $this->assertCount(999, $sets);

        $header = ['effectiveFrom' => now('Asia/Tehran')->toDateString(), 'description' => $tag, 'notes' => 'keep header'];
        $create = fn ($data, $items) => $this->postJson('/commerce/pricing', $data + ['items' => $items])->assertOk()->json();
        $line = fn ($id, $type, $amount) => ['productId' => $id, 'priceType' => $type, 'amount' => $amount, 'description' => 'keep description'];
        $baseline = $create(array_replace($header, ['effectiveFrom' => now('Asia/Tehran')->subDay()->toDateString()]), [$line($first, 'SALE_BASE', '111')]);
        $status = fn ($doc, $action) => $this->postJson('/commerce/pricing/'.$doc['DocumentID'].'/status', [
            'revision' => $doc['Revision'], 'action' => $action,
        ])->assertOk()->json('document');
        $status($status($baseline['document'], 'SUBMIT'), 'APPROVE');

        $draft = $create($header, [
            $line($first, 'SALE_BASE', '125'), $line($first, 'CONSUMER', '300'), $line($outside, 'SALE_BASE', '900'),
            $line($first, 'SALE_CONDITIONAL', '50') + ['ruleType' => 'QUANTITY', 'quantityOperator' => 'GTE', 'minQuantity' => '100'],
        ]);
        $path = '/commerce/pricing/'.$draft['document']['DocumentID'];
        $row = fn ($n, $code, $sale = '250', $consumer = '320') => [
            'row' => $n, 'code' => $code, 'sale' => $sale, 'consumer' => $consumer,
        ];
        $preview = fn ($doc, $supplierId, $rows) => $this->postJson($path.'/import-preview', [
            'revision' => $doc['Revision'], 'supplierId' => $supplierId, 'rows' => $rows,
        ]);

        $options = $this->getJson($path.'/import-suppliers')->assertOk()->json();
        $this->assertSame($supplier, (int) $options['suggestedSupplierId']);
        $this->assertContains($other, array_map('intval', array_column($options['suppliers'], 'PartyID')));
        $preview($draft['document'], $emptySupplier, [$row(2, '0001')])->assertForbidden();
        $this->postJson($path.'/import', ['token' => 'invalid'])->assertUnprocessable();
        $bad = $preview($draft['document'], $supplier, [
            $row(2, '۰۰۰۱'), $row(3, '0001'), $row(4, 'OnlyB'), $row(5, '0002', '-100'),
        ])->assertOk()->assertJsonPath('invalid', 4)->assertJsonPath('token', null)->json();
        $this->assertSame([2, 3, 4, 5], array_column($bad['issues'], 'row'));
        $this->getJson($path)->assertOk()->assertJsonPath('document.Revision', $draft['document']['Revision'])->assertJsonCount(4, 'items');

        $current = $draft;
        $firstToken = null;
        foreach ([100, 500, 1000] as $count) {
            $rows = [];
            for ($i = 1; $i <= $count; $i++) {
                $rows[] = $row($i + 1, $i === 1 ? '۰۰۰۱' : str_pad((string) $i, 4, '0', STR_PAD_LEFT), '250', $i === 1 ? null : '320');
            }
            $start = hrtime(true);
            $result = $preview($current['document'], $supplier, $rows)->assertOk()
                ->assertJsonPath('total', $count)->assertJsonPath('valid', $count)->assertJsonPath('capacityExceeded', false)->json();
            $previewMs = (hrtime(true) - $start) / 1e6;
            $firstToken ??= $result['token'];
            $start = hrtime(true);
            $current = $this->postJson($path.'/import', ['token' => $result['token']])->assertOk()
                ->assertJsonPath('document.Status', 'DRAFT')->json();
            $commitMs = (hrtime(true) - $start) / 1e6;
            $this->assertCount(2 * $count + 2, $current['items']);
            fwrite(STDOUT, sprintf("\nP269 %d products: preview %.0f ms, commit + reload %.0f ms\n", $count, $previewMs, $commitMs));
        }

        $firstItems = collect($current['items'])->where('ProductID', $first)->keyBy('PriceType');
        foreach (['SALE_BASE', 'CONSUMER', 'SALE_CONDITIONAL'] as $type) {
            $draftItem = collect($draft['items'])->where('ProductID', $first)->firstWhere('PriceType', $type);
            $this->assertSame($draftItem['ItemID'], $firstItems[$type]['ItemID']);
            $this->assertSame('keep description', $firstItems[$type]['Description']);
        }
        $this->assertSame('300', $firstItems['CONSUMER']['Amount']);
        $this->assertSame('50', $firstItems['SALE_CONDITIONAL']['Amount']);
        $this->assertSame('900', collect($current['items'])->firstWhere('ProductID', $outside)['Amount']);
        $this->assertSame('keep header', $current['document']['Notes']);
        $again = $preview($current['document'], $supplier, [$row(2, '0001', '250', null)])->assertOk()
            ->assertJsonPath('newProducts', 0)->assertJsonPath('updatedProducts', 1)->json('token');
        $this->postJson($path.'/import', ['token' => $again])->assertOk()
            ->assertJsonPath('document.Revision', $current['document']['Revision'])->assertJsonCount(2002, 'items');

        $another = $preview($current['document'], $other, [$row(2, '0001', '280', null)])->assertOk()->json('token');
        $current = $this->postJson($path.'/import', ['token' => $another])->assertOk()->json();
        $this->assertSame('280', collect($current['items'])->firstWhere('ProductID', $secondSupplierProduct)['Amount']);
        $this->assertSame('250', collect($current['items'])->firstWhere(fn ($item) => (int) $item['ProductID'] === $first && $item['PriceType'] === 'SALE_BASE')['Amount']);
        $this->getJson($path.'/import-suppliers')->assertOk()->assertJsonPath('suggestedSupplierId', null);

        $items = array_map(fn ($item) => [
            'productId' => $item['ProductID'], 'priceType' => $item['PriceType'], 'amount' => $item['Amount'],
            'description' => $item['Description'], 'ruleType' => $item['RuleType'], 'quantityOperator' => $item['QuantityOperator'],
            'minQuantity' => $item['MinQuantity'], 'customerTypes' => $item['CustomerTypes'],
        ], $current['items']);
        for ($i = 0; count($items) < 2500; $i++) {
            $items[] = $line($first, 'SALE_CONDITIONAL', '50') + ['ruleType' => 'QUANTITY', 'quantityOperator' => 'GTE', 'minQuantity' => (string) (200 + $i)];
        }
        $current = $this->putJson($path, $header + ['revision' => $current['document']['Revision'], 'items' => $items])->assertOk()->assertJsonCount(2500, 'items')->json();
        $preview($current['document'], $other, [$row(2, 'OnlyB')])->assertOk()->assertJsonPath('capacityExceeded', true)->assertJsonPath('token', null);
        $this->getJson($path)->assertOk()->assertJsonPath('document.Revision', $current['document']['Revision'])->assertJsonCount(2500, 'items');

        $buyer = $this->createUserWithoutRoles();
        DB::statement("EXEC dbo.sp_SetUserCrmLink @UserID=?,@UserType='PARTY',@CrmPartyID=?,@ModifyUser=2", [$buyer, $customer]);
        $role = (int) DB::selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@CreateUser=2', [$tag.' shop access'])->RoleID;
        $menu = (string) DB::scalar("SELECT MenuID FROM dbo.Menu WHERE Url='/commerce/products'");
        DB::selectOne('EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=2', [$role, $menu]);
        DB::selectOne('EXEC dbo.sp_SaveUserRoles @UserID=?,@RoleIDs=?,@ModifyUser=2', [$buyer, (string) $role]);
        $this->actingAs(User::findOrFail($buyer));
        $preview($current['document'], $supplier, [$row(2, '0001')])->assertForbidden();
        $catalogQuery = '?'.http_build_query(['search' => $tag.' 0001']);
        $price = fn ($channel) => collect($this->getJson($channel.'/catalog'.$catalogQuery)->assertOk()->json('items'))
            ->firstWhere('ProductID', $first)['BaseSaleAmount'];
        $this->assertSame('111', $price('/visitor'));
        $this->assertSame('111', $price('/shop'));
        $this->actingAs($admin);
        $approved = $status($status($current['document'], 'SUBMIT'), 'APPROVE');
        $preview($approved, $supplier, [$row(2, '0001')])->assertUnprocessable();
        $this->actingAs(User::findOrFail($buyer));
        $this->assertSame('250', $price('/visitor'));
        $this->assertSame('250', $price('/shop'));
        $this->actingAs($admin)->postJson($path.'/import', ['token' => $firstToken])->assertUnprocessable();
    }
}
