<?php

namespace Tests\Unit;

use App\Http\Controllers\Workflow\WorkflowTaskController;
use App\Models\User;
use App\Services\Workflow\Dto\EngineResult;
use App\Services\Workflow\WorkflowEngine;
use App\Services\Workflow\WorkflowQueryService;
use Illuminate\Database\Connection;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use Mockery;
use PDO;
use PDOException;
use Symfony\Component\HttpKernel\Exception\HttpException;
use Tests\TestCase;

class WorkflowActionDeadlockRetryTest extends TestCase
{
    private function prepare(array $permissionResults, int $transactionLevel = 0): array
    {
        $this->actingAs((new User())->forceFill(['UserID' => 901]));
        $request = Request::create('/workflow/messages/23/actions', 'POST', ['actionCode' => 'APPROVE']);
        $this->app->instance('request', $request);
        DB::shouldReceive('select')->with('EXEC sp_GetUserPermissions @UserID = ?', [901])
            ->times(count($permissionResults))->andReturn(...$permissionResults);

        $pdo = Mockery::mock(PDO::class);
        $pdo->shouldReceive('inTransaction')->andReturnFalse();
        $connection = Mockery::mock(Connection::class);
        $connection->shouldReceive('transactionLevel')->andReturn($transactionLevel);
        $connection->shouldReceive('getPdo')->andReturn($pdo);
        DB::shouldReceive('connection')->andReturn($connection);

        $engine = Mockery::mock(WorkflowEngine::class);
        return [new WorkflowTaskController($engine, Mockery::mock(WorkflowQueryService::class)), $request, $engine];
    }

    private function deadlock(): PDOException
    {
        $error = new PDOException('synthetic deadlock');
        $error->errorInfo = ['40001', 1205, 'synthetic deadlock'];
        return $error;
    }

    public function test_deadlock_rechecks_permissions_and_replays_the_action(): void
    {
        $allowed = [(object) ['PermissionCode' => 'WORKFLOW_VIEW']];
        [$controller, $request, $engine] = $this->prepare([$allowed, $allowed]);
        Log::shouldReceive('notice')->once();
        $engine->shouldReceive('performAction')->once()->ordered()->andThrow($this->deadlock());
        $engine->shouldReceive('performAction')->once()->ordered()->andReturn(new EngineResult(8, 'COMPLETED'));

        $response = $controller->act($request, 23);
        $this->assertSame(200, $response->getStatusCode());
        $this->assertSame('COMPLETED', $response->getData(true)['instanceStatus']);
    }

    public function test_deadlock_does_not_replay_an_action_after_permission_is_revoked(): void
    {
        [$controller, $request, $engine] = $this->prepare([[(object) ['PermissionCode' => 'WORKFLOW_VIEW']], []]);
        Log::shouldReceive('notice')->once();
        $engine->shouldReceive('performAction')->once()->andThrow($this->deadlock());

        try {
            $controller->act($request, 23);
            $this->fail('Revoked permission must prevent replay.');
        } catch (HttpException $error) {
            $this->assertSame(403, $error->getStatusCode());
        }
    }

    public function test_exhausted_deadlock_retries_report_a_controlled_response(): void
    {
        $allowed = [(object) ['PermissionCode' => 'WORKFLOW_VIEW']];
        [$controller, $request, $engine] = $this->prepare([$allowed, $allowed, $allowed]);
        Log::shouldReceive('notice')->twice();
        Log::shouldReceive('warning')->once();
        $engine->shouldReceive('performAction')->times(3)->andThrow($this->deadlock());

        try {
            $controller->act($request, 23);
            $this->fail('Exhausted deadlock attempts must return 503.');
        } catch (HttpException $error) {
            $this->assertSame(503, $error->getStatusCode());
            $this->assertSame('1', $error->getHeaders()['Retry-After']);
        }
    }

    public function test_deadlock_is_not_retried_inside_an_outer_transaction(): void
    {
        $allowed = [(object) ['PermissionCode' => 'WORKFLOW_VIEW']];
        [$controller, $request, $engine] = $this->prepare([$allowed], transactionLevel: 1);
        $engine->shouldReceive('performAction')->once()->andThrow($this->deadlock());

        $this->expectException(PDOException::class);
        $controller->act($request, 23);
    }

    public function test_other_sql_errors_are_not_retried(): void
    {
        $allowed = [(object) ['PermissionCode' => 'WORKFLOW_VIEW']];
        [$controller, $request, $engine] = $this->prepare([$allowed]);
        $error = new PDOException('synthetic SQL error');
        $error->errorInfo = ['23000', 547, 'synthetic SQL error'];
        $engine->shouldReceive('performAction')->once()->andThrow($error);

        $this->expectException(PDOException::class);
        $controller->act($request, 23);
    }
}
