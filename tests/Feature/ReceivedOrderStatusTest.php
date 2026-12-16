<?php

namespace Tests\Feature;

use App\Models\User;
use App\Services\Message\MessageComposer;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

final class ReceivedOrderStatusTest extends TestCase
{
    private const URL = '/commerce/received-orders/9876/status';

    private function customerOrderPayload(string $status, ?string $reason = null): array
    {
        return [
            'status' => $status,
            'reason' => $reason,
            'version' => 0,
            'requestId' => 'd3e61a46-da89-478d-98ce-01d617718236',
        ];
    }

    private function signInWithMenu(): void
    {
        $user = new User;
        $user->UserID = 41;
        $this->actingAs($user);
        DB::shouldReceive('select')
            ->with('EXEC dbo.sp_GetUserMenus @UserID=?', [41])
            ->andReturn([(object) ['Url' => '/commerce/received-orders']]);
    }

    public function test_reject_and_return_require_a_reason_before_a_database_write(): void
    {
        $this->signInWithMenu();
        DB::shouldReceive('transaction')->never();

        foreach (['PENDING', 'REJECTED'] as $status) {
            $this->patchJson(self::URL, $this->customerOrderPayload($status))
                ->assertUnprocessable()->assertJsonValidationErrors('reason');
        }
    }

    public function test_viewing_and_approving_do_not_authorize_reject_or_return(): void
    {
        $this->signInWithMenu();
        DB::shouldReceive('select')
            ->with('EXEC sp_GetUserPermissions @UserID = ?', [41])
            ->andReturn([
                (object) ['PermissionCode' => 'COMMERCE_ORDERS_VIEW_ALL'],
                (object) ['PermissionCode' => 'COMMERCE_ORDERS_APPROVE'],
            ]);
        DB::shouldReceive('transaction')->never();

        $this->patchJson(self::URL, $this->customerOrderPayload('REJECTED', 'موجودی کافی نیست'))->assertForbidden();
        $this->patchJson(self::URL, $this->customerOrderPayload('PENDING', 'بررسی دوباره'))->assertForbidden();
    }

    public function test_successful_retry_does_not_send_another_notification(): void
    {
        $this->signInWithMenu();
        DB::shouldReceive('select')
            ->with('EXEC sp_GetUserPermissions @UserID = ?', [41])
            ->andReturn([(object) ['PermissionCode' => 'COMMERCE_ORDERS_APPROVE']]);
        DB::shouldReceive('transaction')->once()->andReturnUsing(fn ($operation) => $operation());
        $payload = $this->customerOrderPayload('APPROVED');
        DB::shouldReceive('selectOne')->once()
            ->with('EXEC dbo.sp_ChangeCommerceReceivedOrderStatus ?,?,?,?,?,?', [
                41, '9876', 0, $payload['requestId'], 'APPROVED', null,
            ])->andReturn((object) ['Replayed' => true]);
        $this->mock(MessageComposer::class)->shouldReceive('insert')->never();

        $this->patchJson(self::URL, $payload + ['actor' => 99])->assertOk()->assertJsonPath('replayed', true);
    }
}
