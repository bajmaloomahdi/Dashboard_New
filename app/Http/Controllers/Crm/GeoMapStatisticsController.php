<?php

namespace App\Http\Controllers\Crm;

use App\Services\Crm\GeographyAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;

class GeoMapStatisticsController extends CrmApiController
{
    private const DATASET = 'irn-ocha-v01';

    private function authorizeStatistics(): void
    {
        abort_unless(GeographyAccess::mapEnabled(), 404);
        abort_unless(GeographyAccess::canViewMap($this->actorId()), 403);
    }

    public function options(): JsonResponse
    {
        $this->authorizeStatistics();

        if (! GeographyAccess::canViewBusinessMetrics($this->actorId())) {
            return response()->json(['types' => [], 'brands' => [], 'canViewBusinessMetrics' => false])
                ->header('Cache-Control', 'no-store');
        }

        $types = DB::select('EXEC dbo.sp_Crm_GetPartyTypes @SearchText = NULL, @IsActive = 1');
        $brands = DB::select('EXEC dbo.sp_Crm_GetBrands @SearchText = NULL, @IsActive = 1');

        return response()->json([
            'canViewBusinessMetrics' => true,
            'types' => array_map(fn ($row) => ['id' => (int) $row->PartyTypeID, 'name' => $row->DisplayName], $types),
            'brands' => array_map(fn ($row) => ['id' => (int) $row->BrandID, 'name' => $row->Name], $brands),
        ])->header('Cache-Control', 'no-store');
    }

    public function statistics(Request $request): JsonResponse
    {
        $this->authorizeStatistics();
        $filters = $request->validate([
            'province' => 'nullable|string|regex:/^[A-Z0-9_-]{1,40}$/D',
            'county' => 'nullable|string|regex:/^[A-Z0-9_-]{1,40}$/D',
            'population' => 'required|boolean',
            'types' => 'present|array|list|max:2000',
            'types.*' => 'integer|min:1|max:2147483647|distinct',
            'brands' => 'present|array|list|max:2000',
            'brands.*' => 'integer|min:1|max:2147483647|distinct',
        ]);
        abort_if(isset($filters['county']) && !isset($filters['province']), 422);
        if ($filters['types'] !== [] || $filters['brands'] !== []) {
            abort_unless(GeographyAccess::canViewBusinessMetrics($this->actorId()), 403);
        }

        $rows = DB::select('EXEC dbo.sp_GeoMap_GetStatistics @DatasetKey=?, @ProvinceCode=?, @CountyCode=?, @Population=?, @TypeIds=?, @BrandIds=?', [
            self::DATASET, $filters['province'] ?? null, $filters['county'] ?? null, (int) $filters['population'],
            json_encode($filters['types'], JSON_THROW_ON_ERROR), json_encode($filters['brands'], JSON_THROW_ON_ERROR),
        ]);

        $points = isset($filters['county']) ? DB::selectOne('EXEC dbo.sp_GeoMap_GetCityPoints @DatasetKey=?, @CountyCode=?', [
            self::DATASET, $filters['county'],
        ]) : null;

        return response()->json(['points' => $points ? json_decode($points->cities, true, flags: JSON_THROW_ON_ERROR) : [], 'areas' => array_map(fn ($row) => [
            'key' => $row->key, 'level' => (int) $row->level, 'name' => $row->name,
            'linked' => (bool) $row->linked, 'population' => $row->population === null ? null : (string) $row->population,
            'metrics' => json_decode($row->metrics, true, flags: JSON_THROW_ON_ERROR),
        ], $rows)])->header('Cache-Control', 'no-store');
    }
}
