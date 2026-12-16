<?php

namespace Tests\Integration;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\TestCase;

/**
 * Read-only acceptance check for the enterprise development database.
 * Run explicitly with: php artisan test tests/Integration/DevelopmentGlobalSearchAccessTest.php
 */
final class DevelopmentGlobalSearchAccessTest extends TestCase
{
    public function test_search_respects_the_development_accounts_record_scope(): void
    {
        $ordinary = config('database.default');
        $search = config('global_search.connection');
        foreach ([$ordinary, $search] as $connection) {
            $this->assertSame('192.168.100.11', DB::connection($connection)->getConfig('host'));
            $this->assertSame('Dashboard_DB', DB::connection($connection)->getDatabaseName());
        }

        $user = User::where('UserName', 'test_map')->firstOrFail();
        $allowedProjects = array_map('intval', array_column(
            DB::select('EXEC dbo.sp_GetProjects @UserID = ?', [$user->getKey()]), 'ProjectID',
        ));
        $outsideProject = DB::table('Projects')->whereNotIn('ProjectID', $allowedProjects)
            ->whereNotNull('ProjectCode')->where('ProjectCode', '<>', '')
            ->orderBy('ProjectID')->first(['ProjectID', 'ProjectCode']);
        $this->assertNotNull($outsideProject, 'Expected one project outside the acceptance account scope.');

        config([
            'global_search.enabled' => true,
            'global_search.rate_limit.driver' => 'cache',
            'global_search.rate_limit.store' => 'array',
            'global_search.providers.crm.enabled' => true,
            'global_search.providers.messages.enabled' => true,
            'global_search.providers.projects.enabled' => true,
            'global_search.providers.processes.enabled' => true,
        ]);
        $this->postJson('/global-search', ['q' => 'آزمون'])->assertUnauthorized();
        $this->actingAs($user);

        $groups = $this->postJson('/global-search', ['q' => $outsideProject->ProjectCode])
            ->assertOk()->assertJsonPath('complete', true)->json('groups');
        $this->assertNotContains('crm', array_column($groups, 'key'));
        $this->assertNotContains('processes', array_column($groups, 'key'));
        $projectHits = collect($groups)->where('key', 'projects')
            ->flatMap(fn ($group) => $group['items'])->pluck('id')->map(fn ($id) => (int) $id);
        $this->assertNotContains((int) $outsideProject->ProjectID, $projectHits);
        foreach ($projectHits as $id) {
            $this->assertContains($id, $allowedProjects);
        }

        $this->postJson('/global-search?groups=crm', ['q' => 'آزمون'])->assertUnprocessable();
    }
}
