<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Tests\Concerns\CreatesPermissionlessUser;
use Tests\TestCase;

class GeoMapDevelopmentSmokeTest extends TestCase
{
    use CreatesPermissionlessUser;

    public function test_map_access_can_be_assigned_separately_from_geography(): void
    {
        DB::beginTransaction();
        try {
            $user = $this->createUserWithoutRoles();
            $code = 'GEO_'.strtoupper(bin2hex(random_bytes(6)));
            DB::insert('INSERT dbo.Roles (RoleCode, RoleName) VALUES (?, ?)', [$code, $code]);
            $role = DB::table('Roles')->where('RoleCode', $code)->soleValue('RoleID');
            $menu = DB::table('Menu')->where('Url', '/crm/geography')->soleValue('MenuID');
            DB::insert('INSERT dbo.UserRoles (UserID, RoleID, IsActive) VALUES (?, ?, 1)', [$user, $role]);
            DB::insert('INSERT dbo.RoleMenus (RoleID, MenuID, CanView, IsActive) VALUES (?, ?, 1, 1)', [$role, $menu]);

            $this->actingAs(User::findOrFail($user));
            $this->get('/crm/geography')->assertOk()->assertInertia(fn ($page) => $page
                ->component('Crm/MasterData/Geography')->where('canManage', false)
                ->where('canDelete', false)->where('canManageMap', false)->where('canViewMap', false));
            foreach (['provinces', 'counties', 'cities', 'neighborhoods', 'municipal-zones'] as $registry) {
                $this->getJson("/crm/geography/{$registry}?search=XYZ_GEO_NO_MATCH")->assertOk()
                    ->assertJsonPath('items', []);
                $this->postJson("/crm/geography/{$registry}")->assertForbidden();
            }
            $this->getJson('/grid-column-preferences/crm.geography.provinces')->assertOk();
            $this->getJson('/grid-column-preferences/crm.classification.departments')->assertForbidden();
            $this->get('/crm/parties')->assertForbidden();
            $this->getJson('/crm/geography/map-mappings')->assertForbidden();
            $payload = ['population' => true, 'types' => [], 'brands' => []];
            $this->get('/geo-map')->assertForbidden();
            $this->getJson('/geo-map/options')->assertForbidden();
            $this->postJson('/geo-map/statistics', $payload)->assertForbidden();

            $mapMenu = (int) DB::table('Menu')->where('Url', '/geo-map')->soleValue('MenuID');
            $this->actingAs(User::findOrFail(2));
            $this->get("/roles/{$role}/permissions?search=geo")->assertOk()
                ->assertInertia(fn ($page) => $page->where('roleMenus', fn ($menus) => collect($menus)->contains(
                    fn ($item) => (int) $item['MenuID'] === $mapMenu
                )));
            $this->post("/roles/{$role}/menus", ['menu_ids' => [$menu, $mapMenu]])->assertSessionHasNoErrors();

            $this->actingAs(User::findOrFail($user));
            $this->get('/geo-map?view=interactive')->assertOk()->assertInertia(fn ($page) => $page->component('GeoMap/Index'));
            $this->getJson('/geo-map/options')->assertOk()
                ->assertExactJson(['canViewBusinessMetrics' => false, 'types' => [], 'brands' => []]);
            $this->postJson('/geo-map/statistics', $payload)->assertOk()->assertJsonCount(31, 'areas');
            $this->postJson('/geo-map/statistics', array_replace($payload, ['types' => [1]]))->assertForbidden();
            $this->postJson('/geo-map/statistics', array_replace($payload, ['brands' => [1]]))->assertForbidden();

            $this->actingAs(User::findOrFail($this->createUserWithoutRoles()));
            $this->get('/crm/geography')->assertForbidden();
            $this->getJson('/crm/geography/provinces')->assertForbidden();
            $this->get('/geo-map')->assertForbidden();
            $this->postJson('/geo-map/statistics', $payload)->assertForbidden();

            $this->actingAs(User::findOrFail(2));
            $this->post("/roles/{$role}/menus", ['menu_ids' => [$menu]])->assertSessionHasNoErrors();
            $this->actingAs(User::findOrFail($user));
            $this->get('/geo-map')->assertForbidden();
        } finally {
            DB::rollBack();
        }
    }

    public function test_guest_is_redirected(): void
    {
        $this->get('/geo-map')->assertRedirect('/login');
        $this->getJson('/crm/geography/map-mappings')->assertUnauthorized();
    }

    public function test_inertia_and_mapping_endpoints_use_existing_permissions(): void
    {
        $this->withoutGeographyAccess(function (): void {
            $this->get('/geo-map')->assertForbidden();
            $this->getJson('/crm/geography/map-mappings')->assertForbidden();
            $this->postJson('/crm/geography/map-mappings', [])->assertForbidden();
        });

        $this->actingAs(User::findOrFail(2));
        $this->get('/geo-map')->assertInertia(fn ($page) => $page->component('GeoMap/Index'));
        $this->get('/crm/geography')->assertInertia(fn ($page) => $page
            ->component('Crm/MasterData/Geography')->where('canManageMap', true));
        $this->getJson('/crm/geography/map-mappings')->assertOk()->assertHeader('Cache-Control', 'no-store, private')
            ->assertJsonStructure(['geography' => ['provinces', 'counties', 'cities']]);
        $this->getJson('/crm/geography/map-mappings')->assertOk()
            ->assertJsonStructure(['revision', 'regions', 'mappings']);
        $this->postJson('/crm/geography/map-mappings', [])->assertUnprocessable();
    }

    public function test_statistics_require_map_and_crm_access_and_return_a_batch(): void
    {
        $payload = ['population' => true, 'types' => [], 'brands' => []];
        $this->getJson('/geo-map/options')->assertUnauthorized();
        $this->postJson('/geo-map/statistics', $payload)->assertUnauthorized();

        $this->withoutGeographyAccess(function () use ($payload): void {
            $this->getJson('/geo-map/options')->assertForbidden();
            $this->postJson('/geo-map/statistics', $payload)->assertForbidden();
        });

        $this->actingAs(User::findOrFail(2));
        $options = $this->getJson('/geo-map/options')->assertOk()->assertJsonStructure(['types', 'brands']);
        $payload['types'] = array_column($options->json('types'), 'id');
        $payload['brands'] = array_column($options->json('brands'), 'id');
        $this->postJson('/geo-map/statistics', $payload)->assertOk()->assertJsonCount(31, 'areas')
            ->assertJsonStructure(['areas' => ['*' => ['key', 'level', 'name', 'linked', 'population', 'metrics']]]);
        $this->postJson('/geo-map/statistics', $payload + ['county' => 'IR123'])->assertUnprocessable();
    }

    private function withoutGeographyAccess(callable $assertions): void
    {
        DB::beginTransaction();
        try {
            $this->actingAs(User::findOrFail($this->createUserWithoutRoles()));
            $assertions();
        } finally {
            DB::rollBack();
        }
    }

    public function test_city_points_validate_county_and_support_atomic_retry_and_removal(): void
    {
        $endpoint = '/crm/geography/map-city-points';
        $this->getJson($endpoint)->assertUnauthorized();
        $this->actingAs(User::findOrFail(3));
        $this->getJson($endpoint)->assertForbidden();
        $this->postJson($endpoint, [])->assertForbidden();

        $this->actingAs(User::findOrFail(2));
        \Illuminate\Support\Facades\DB::beginTransaction();
        try {
            $snapshot = $this->getJson($endpoint)->assertOk()->json();
            $city = collect($snapshot['cities'])->first(fn ($row) => ($row['countyCode'] ?? null) === 'IR028015');
            $this->assertNotNull($city);
            $options = $this->getJson($endpoint.'/'.$city['id'])->assertOk()->json('points');
            $first = collect($options)->first(fn ($point) => ! $point['adminConflict']);
            $this->assertNotNull($first);
            $edit = ['id' => $city['id'], 'countyCode' => $city['countyCode'], 'sourceId' => $first['id'], 'deleted' => false];
            $requestId = (string) \Illuminate\Support\Str::uuid();
            $payload = ['revision' => $snapshot['revision'], 'requestId' => $requestId, 'changes' => [$edit]];
            $wrong = array_replace($edit, ['sourceId' => null, 'lng' => 1, 'lat' => 1]);
            $this->postJson($endpoint, array_replace($payload, ['changes' => [$wrong]]))->assertUnprocessable();
            $revision = $this->postJson($endpoint, $payload)->assertOk()->json('revision');
            $this->postJson($endpoint, $payload)->assertOk()->assertJson(['revision' => $revision]);
            $visible = $this->postJson('/geo-map/statistics', ['province' => 'IR028', 'county' => 'IR028015',
                'population' => false, 'types' => [], 'brands' => []])->assertOk()->json('points');
            $this->assertTrue(collect($visible)->contains(fn ($point) => $point['id'] === $city['id'] && $point['sourceId'] === $first['id']));

            $manual = array_replace($edit, ['sourceId' => null, 'lng' => $first['lng'], 'lat' => $first['lat']]);
            $revision = $this->postJson($endpoint, ['revision' => $revision, 'requestId' => (string) \Illuminate\Support\Str::uuid(),
                'changes' => [$manual]])->assertOk()->json('revision');
            $this->postJson($endpoint, ['revision' => $revision, 'requestId' => (string) \Illuminate\Support\Str::uuid(),
                'changes' => [['id' => $city['id'], 'deleted' => true]]])->assertOk();
            $this->assertSame('empty', collect($this->getJson($endpoint)->assertOk()->json('cities'))->firstWhere('id', $city['id'])['status']);
        } finally {
            \Illuminate\Support\Facades\DB::rollBack();
        }
    }

    public function test_combined_map_save_rolls_back_boundaries_when_a_point_fails(): void
    {
        $this->actingAs(User::findOrFail(2));
        $boundaries = '/crm/geography/map-mappings';
        $points = '/crm/geography/map-city-points';
        $oldBoundary = $this->getJson($boundaries)->assertOk()->json();
        $oldPoints = $this->getJson($points)->assertOk()->json();
        $boundary = collect($oldBoundary['mappings'])->firstWhere('level', 1);
        $city = collect($oldPoints['cities'])->first(fn ($row) => isset($row['countyCode']));
        $this->assertNotNull($boundary);
        $this->assertNotNull($city);
        $batch = ['requestId' => (string) \Illuminate\Support\Str::uuid(),
            'boundaries' => ['revision' => $oldBoundary['revision'], 'changes' => [$boundary]],
            'points' => ['revision' => $oldPoints['revision'], 'changes' => [[
                'id' => $city['id'], 'countyCode' => $city['countyCode'], 'lng' => 1, 'lat' => 1, 'deleted' => false,
            ]]],
        ];
        $this->postJson('/crm/geography/map-connections', $batch)->assertUnprocessable();
        $this->getJson($boundaries)->assertOk()->assertJsonPath('revision', $oldBoundary['revision'])
            ->assertJsonPath('mappings', $oldBoundary['mappings']);
        $this->getJson($points)->assertOk()->assertJsonPath('revision', $oldPoints['revision']);

        $candidate = $this->getJson($points.'/'.$city['id'])->assertOk()->json('points.0');
        $this->assertNotNull($candidate);
        $batch['points']['changes'][0] = [
            'id' => $city['id'], 'countyCode' => $city['countyCode'], 'sourceId' => $candidate['id'], 'deleted' => false,
        ];
        \Illuminate\Support\Facades\DB::beginTransaction();
        try {
            $this->postJson('/crm/geography/map-connections', $batch)->assertOk();
            $this->postJson('/crm/geography/map-connections', $batch)->assertOk();
            $this->getJson($boundaries)->assertOk()->assertJsonPath('revision', (string) ((int) $oldBoundary['revision'] + 1));
            $this->getJson($points)->assertOk()->assertJsonPath('revision', (string) ((int) $oldPoints['revision'] + 1));
        } finally {
            \Illuminate\Support\Facades\DB::rollBack();
        }
    }
}
