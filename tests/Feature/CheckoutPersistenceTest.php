<?php

namespace Tests\Feature;

use App\Services\Commerce\CheckoutPersistence;
use Illuminate\Http\Exceptions\HttpResponseException;
use Illuminate\Support\Facades\DB;
use PDOException;
use Tests\TestCase;

final class CheckoutPersistenceTest extends TestCase
{
    private const HASH = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    private const REQUEST = 'e1256e8f-843e-48f1-a032-61ae2d75ae09';

    private function missing(): array
    {
        return [[(object) ['ReceiptState' => 'MISSING']], []];
    }

    private function found(): array
    {
        return [[(object) ['ReceiptState' => 'FOUND', 'SubmissionID' => '7', 'InputHash' => self::HASH, 'OrderCount' => 2]], [
            (object) ['OrderID' => '11', 'InputHash' => self::HASH, 'PayableRial' => '100', 'ItemCount' => 1],
            (object) ['OrderID' => '12', 'InputHash' => self::HASH, 'PayableRial' => '200', 'ItemCount' => 1],
        ]];
    }

    private function acknowledgment(): array
    {
        return [[(object) ['SubmissionID' => '7', 'InputHash' => self::HASH, 'OrderCount' => 2]]];
    }

    private function sqlError(string $state, int $native): PDOException
    {
        $error = new PDOException('SQL test error');
        $error->errorInfo = [$state, $native, 'SQL test error'];
        return $error;
    }

    public function test_receipt_is_read_after_the_write_transaction_has_completed(): void
    {
        $committed = false;
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('selectResultSets')->with('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?,1', [42, self::REQUEST], false)
            ->twice()->andReturnUsing(fn () => $committed ? $this->found() : $this->missing(), function () use (&$committed) {
                $this->assertTrue($committed);
                return $this->found();
            });
        DB::shouldReceive('transaction')->once()->withArgs(fn ($callback, $count) => $count === 1)->andReturnUsing(function ($callback) use (&$committed) {
            $ack = $callback();
            $committed = true;
            return $ack;
        });
        $result = app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, fn () => $this->acknowledgment());
        $this->assertSame(['11','12'], array_column($result['orders'], 'OrderID'));
    }

    public function test_deadlock_retries_the_same_request_at_most_three_times(): void
    {
        $writes = 0;
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('selectResultSets')->with('EXEC dbo.sp_GetCommerceCheckoutReceipt ?,?,1', [42, self::REQUEST], false)
            ->times(4)->andReturn($this->missing(), $this->missing(), $this->missing(), $this->found());
        DB::shouldReceive('transaction')->times(3)->withArgs(fn ($callback, $count) => $count === 1)->andReturnUsing(fn ($callback) => $callback());
        $result = app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, function () use (&$writes) {
            if (++$writes < 3) throw $this->sqlError('40001', 1205);
            return $this->acknowledgment();
        });
        $this->assertSame(3, $writes);
        $this->assertCount(2, $result['orders']);
    }

    public function test_exhausted_deadlock_returns_retryable_status_without_success(): void
    {
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('selectResultSets')->times(3)->andReturn($this->missing());
        DB::shouldReceive('transaction')->times(3)->andReturnUsing(fn ($callback) => $callback());
        try {
            app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, fn () => throw $this->sqlError('40001', 1205));
            $this->fail('A failed checkout returned a successful response.');
        } catch (HttpResponseException $error) {
            $this->assertSame(503, $error->getResponse()->getStatusCode());
            $this->assertSame('CHECKOUT_PENDING', $error->getResponse()->getData(true)['code']);
        }
    }

    public function test_connection_loss_with_uncertain_commit_recovers_existing_receipt(): void
    {
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('disconnect')->once();
        DB::shouldReceive('selectResultSets')->twice()->andReturn($this->missing(), $this->found());
        DB::shouldReceive('transaction')->once()->andReturnUsing(function ($callback) {
            $callback();
            throw $this->sqlError('08S01', 0);
        });
        $result = app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, fn () => $this->acknowledgment());
        $this->assertSame(['11','12'], array_column($result['orders'], 'OrderID'));
    }

    public function test_receipt_failure_after_commit_is_recovered_without_another_write(): void
    {
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('selectResultSets')->times(3)->andReturnUsing(
            fn () => $this->missing(), fn () => throw $this->sqlError('42000', 8622), fn () => $this->found()
        );
        DB::shouldReceive('transaction')->once()->andReturnUsing(fn ($callback) => $callback());
        try {
            app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, fn () => $this->acknowledgment());
            $this->fail('Missing receipt should not clear the cart.');
        } catch (HttpResponseException $error) {
            $this->assertSame(503, $error->getResponse()->getStatusCode());
            $this->assertSame('CHECKOUT_PENDING', $error->getResponse()->getData(true)['code']);
        }
        $result = app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, fn () => $this->fail('Replay must not write.'));
        $this->assertCount(2, $result['orders']);
    }

    public function test_empty_acknowledgment_or_incomplete_receipt_cannot_be_successful(): void
    {
        DB::shouldReceive('transactionLevel')->andReturn(0);
        DB::shouldReceive('selectResultSets')->twice()->andReturn($this->missing(), [$this->found()[0], []]);
        DB::shouldReceive('transaction')->once()->andReturnUsing(fn ($callback) => $callback());
        foreach ([fn () => [[]], fn () => $this->fail('Existing incomplete receipt must not insert.')] as $save) {
            try {
                app(CheckoutPersistence::class)->confirm(42, self::REQUEST, self::HASH, $save);
                $this->fail('Invalid result returned success.');
            } catch (HttpResponseException $error) {
                $this->assertSame(503, $error->getResponse()->getStatusCode());
            }
        }
    }
}
