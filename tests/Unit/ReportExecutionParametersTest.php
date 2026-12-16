<?php

namespace Tests\Unit;

use App\Http\Controllers\ReportController;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;
use Tests\TestCase;

final class ReportExecutionParametersTest extends TestCase
{
    private function reportWithFilter(): void
    {
        Auth::shouldReceive('id')->once()->andReturn(1);
        DB::shouldReceive('selectResultSets')->once()
            ->with('EXEC sp_GetReportInfo @ReportCode = ?, @UserID = ?', ['test_report', 1])
            ->andReturn([
                [(object) ['ReportType' => 'NORMAL', 'ProcedureName' => 'dbo.rpt_test', 'CommandTimeout' => 12]],
                [(object) ['ParameterName' => 'StartDate']],
            ]);
    }

    public function test_declared_report_parameter_is_passed_as_a_bound_value(): void
    {
        $this->reportWithFilter();
        $request = Request::create('/reports/test_report/execute', 'POST', ['parameters' => ['StartDate' => '14050101']]);
        $this->app->instance('request', $request);
        DB::shouldReceive('statement')->once()->with('SET LOCK_TIMEOUT 12000')->andReturnTrue();
        DB::shouldReceive('select')->once()->with('EXEC dbo.rpt_test @StartDate = ?', ['14050101'])
            ->andReturn([(object) ['rows' => 1]]);

        $response = (new ReportController)->execute($request, 'test_report');

        $this->assertSame(200, $response->getStatusCode());
        $this->assertSame(1, $response->getData()->total);
    }

    public function test_undeclared_report_parameter_is_rejected_before_execution(): void
    {
        $this->reportWithFilter();
        $request = Request::create('/reports/test_report/execute', 'POST', ['parameters' => ['UnknownFilter' => '1']]);
        $this->app->instance('request', $request);
        DB::shouldNotReceive('statement');
        DB::shouldNotReceive('select');

        try {
            (new ReportController)->execute($request, 'test_report');
            $this->fail('The undeclared filter was accepted.');
        } catch (HttpExceptionInterface $error) {
            $this->assertSame(422, $error->getStatusCode());
        }
    }
}
