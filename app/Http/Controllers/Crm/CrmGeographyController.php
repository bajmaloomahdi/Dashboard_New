<?php

namespace App\Http\Controllers\Crm;

use App\Services\Crm\CrmMasterDataService;
use App\Services\Crm\GeoCityPointCatalog;
use App\Services\Crm\GeographyAccess;
use Illuminate\Http\Request;
use Illuminate\Http\Exceptions\HttpResponseException;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use Inertia\Inertia;

/**
 * جغرافیایِ آدرس: استان → شهرستان → شهر → محله (هر سطح فقط والدِ مستقیمِ خود را می‌گیرد)
 * + منطقهٔ شهرداری (کاملاً مستقل از این زنجیره).
 */
class CrmGeographyController extends CrmApiController
{
    private const PERM = GeographyAccess::MANAGE;
    private const MAP_DATASET = 'irn-ocha-v01';

    public function __construct(private CrmMasterDataService $masterData)
    {
    }

    /** GET crm/geography — صفحهٔ Inertia با هر پنج فهرست. */
    public function page()
    {
        $this->authorizeGeographyView();
        $canManage = $this->userCan(self::PERM);

        return Inertia::render('Crm/MasterData/Geography', [
            'provinces'      => $this->masterData->listProvinces(),
            'counties'       => $this->masterData->listCounties(),
            'cities'         => $this->masterData->listCities(),
            'neighborhoods'  => $this->masterData->listNeighborhoods(),
            'municipalZones' => $this->masterData->listMunicipalZones(),
            'canManage'      => $canManage,
            'canManageMap'   => $canManage && $this->canManageMap(),
            'canViewMap'     => GeographyAccess::mapEnabled() && GeographyAccess::canViewMap($this->actorId()),
            'canDelete'      => $canManage && $this->userCan(CrmDeleteController::PERM_DELETE),
        ]);
    }

    private function authorizeGeographyView(): void
    {
        abort_unless(GeographyAccess::canViewGeography($this->actorId()), 403);
    }

    private function canManageMap(): bool
    {
        return GeographyAccess::hasMapMenu($this->actorId());
    }

    public function mapMappings()
    {
        $this->authorizeCrm(self::PERM);
        abort_unless($this->canManageMap(), 403);
        $result = DB::selectOne('EXEC dbo.sp_GeoMap_GetMappings @DatasetKey = ?', [self::MAP_DATASET]);
        abort_unless($result, 503, 'منبع نقشه آماده نیست.');

        return response()->json([
            'revision' => $result->revision,
            'regions' => json_decode($result->regions, true, flags: JSON_THROW_ON_ERROR),
            'mappings' => json_decode($result->mappings, true, flags: JSON_THROW_ON_ERROR),
            'geography' => [
                'provinces' => $this->masterData->listProvinces(),
                'counties' => $this->masterData->listCounties(),
                'cities' => $this->masterData->listCities(),
            ],
        ])->header('Cache-Control', 'no-store');
    }

    public function saveMapMappings(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        abort_unless($this->canManageMap(), 403);
        $input = $request->validate([
            'revision' => 'required|integer|min:0',
            'requestId' => 'required|uuid',
            'changes' => 'required|array|list|min:1|max:2000',
            'changes.*' => 'required|array:level,id,code',
            'changes.*.level' => 'required|integer|between:1,3',
            'changes.*.id' => 'required|integer|between:1,2147483647',
            'changes.*.code' => 'present|nullable|string|max:40|regex:/^[A-Z0-9_-]+$/D',
        ]);
        abort_unless(collect($input['changes'])->unique(fn ($item) => $item['level'].':'.$item['id'])->count() === count($input['changes']), 422, 'یک ردیف بیش از یک‌بار ارسال شده است.');

        try {
            $result = DB::selectOne('EXEC dbo.sp_GeoMap_SaveMappings @DatasetKey = ?, @ActorID = ?, @Revision = ?, @RequestID = ?, @Changes = ?', [
                self::MAP_DATASET, $this->actorId(), $input['revision'], $input['requestId'],
                json_encode($input['changes'], JSON_THROW_ON_ERROR),
            ]);
        } catch (QueryException $e) {
            return match ((int) ($e->errorInfo[1] ?? 0)) {
                51081 => response()->json(['message' => 'محدوده تکراری یا ناسازگار است. ارتباط والد و فرزندان را بررسی کنید.'], 422),
                51082 => response()->json(['message' => 'ارتباط‌ها تغییر کرده‌اند. فهرست را تازه‌سازی کنید.'], 409),
                default => throw $e,
            };
        }

        return response()->json(['revision' => $result->revision]);
    }

    private function readCityPoints(): array
    {
        $this->authorizeCrm(self::PERM);
        abort_unless($this->canManageMap(), 403);
        $row = DB::selectOne('EXEC dbo.sp_GeoMap_GetCityPoints @DatasetKey = ?', [self::MAP_DATASET]);
        abort_unless($row, 503);

        return ['revision' => $row->revision, 'cities' => json_decode($row->cities, true, flags: JSON_THROW_ON_ERROR)];
    }

    public function cityPoints(GeoCityPointCatalog $catalog)
    {
        $snapshot = $this->readCityPoints();
        $claimed = array_column(array_filter($snapshot['cities'], fn ($city) => isset($city['sourceId'])), 'id', 'sourceId');
        foreach ($snapshot['cities'] as &$city) {
            if (isset($city['sourceId'], $city['countyCode'])) {
                $point = $catalog->points($city['countyCode'])[$city['sourceId']] ?? null;
                $name = $point['name'] ?? '';
                $city['sourceName'] = preg_match('/\p{Arabic}/u', $name)
                    ? strtr($name, ['ي' => 'ی', 'ك' => 'ک', 'أ' => 'ا']) : $city['name'];
            }
            if ($city['status'] === 'connected' || empty($city['countyCode'])) {
                continue;
            }
            $matches = array_filter($catalog->candidates($city['countyCode'], $city['name']), fn ($point) => $point['nameMatch']);
            if (count($matches) === 1) {
                $match = reset($matches);
                if (!$match['adminConflict'] && !array_intersect($match['equivalentIds'], array_keys($claimed))
                    && in_array($match['kind'], ['PPL', 'PPLC', 'PPLA', 'PPLA2', 'PPLA3', 'PPLA4'], true)
                    && $catalog->contains($city['provinceCode'], $city['countyCode'], $match['lng'], $match['lat'])) {
                    $city['suggestion'] = $match;
                    continue;
                }
            }
            $city['matchStatus'] = $matches ? 'ambiguous' : 'missing';
        }
        unset($city);
        $duplicates = array_count_values(array_column(array_column($snapshot['cities'], 'suggestion'), 'id'));
        foreach ($snapshot['cities'] as &$city) {
            if (isset($city['suggestion']) && $duplicates[$city['suggestion']['id']] > 1) {
                unset($city['suggestion']);
                $city['matchStatus'] = 'ambiguous';
            }
        }
        unset($city);

        return response()->json($snapshot)->header('Cache-Control', 'no-store');
    }

    public function cityPointOptions(int $cityId, GeoCityPointCatalog $catalog)
    {
        $cities = collect($this->readCityPoints()['cities']);
        $city = $cities->firstWhere('id', $cityId);
        abort_unless($city, 404);
        $points = empty($city['countyCode']) ? [] : $catalog->candidates($city['countyCode'], $city['name'], $city['sourceId'] ?? null);
        $claimed = $cities->where('id', '!=', $cityId)->pluck('sourceId')->filter()->flip();
        foreach ($points as &$point) {
            $point['claimed'] = collect($point['equivalentIds'])->contains(fn ($id) => $claimed->has($id));
        }
        unset($point);

        return response()->json(['points' => $points])->header('Cache-Control', 'no-store');
    }

    public function saveCityPoints(Request $request, GeoCityPointCatalog $catalog)
    {
        $snapshot = $this->readCityPoints();
        $input = $request->validate([
            'revision' => 'required|integer|min:0',
            'requestId' => 'required|uuid',
            'changes' => 'required|array|list|min:1|max:2000',
            'changes.*' => 'required|array:id,sourceId,lng,lat,deleted,countyCode',
            'changes.*.id' => 'required|integer|min:1|max:2147483647|distinct',
            'changes.*.countyCode' => 'nullable|string|regex:/^[A-Z0-9_-]{1,40}$/D',
            'changes.*.sourceId' => 'nullable|integer|min:1|max:2147483647',
            'changes.*.lat' => 'nullable|numeric|between:-90,90',
            'changes.*.lng' => 'nullable|numeric|between:-180,180',
            'changes.*.deleted' => 'required|boolean',
        ]);
        $cities = array_column($snapshot['cities'], null, 'id');
        $changes = [];
        foreach ($input['changes'] as $edit) {
            $city = $cities[$edit['id']] ?? null;
            abort_unless($city, 422, 'شهر در اطلاعات پایه پیدا نشد.');
            $deleted = (bool) $edit['deleted'];
            $county = $edit['countyCode'] ?? null;
            $source = $edit['sourceId'] ?? null;
            $lat = $edit['lat'] ?? null;
            $lng = $edit['lng'] ?? null;
            if (!$deleted) {
                abort_unless($county && $county === ($city['countyCode'] ?? null), 409, 'ارتباط شهرستان تغییر کرده یا ثبت نشده است.');
                if ($source !== null) {
                    $point = $catalog->points($county)[$source] ?? null;
                    abort_unless($point, 422, 'موقعیت انتخاب‌شده برای این شهرستان معتبر نیست.');
                    [$lng, $lat] = [$point['lng'], $point['lat']];
                }
                abort_unless($lng !== null && $lat !== null && $catalog->contains(
                    $city['provinceCode'], $county, round((float) $lng, 6), round((float) $lat, 6)
                ), 422, 'نقطه باید داخل مرز شهرستان متصل باشد.');
            }
            $changes[] = ['id' => (int) $edit['id'], 'deleted' => $deleted, 'countyCode' => $county,
                'sourceId' => $source, 'lat' => $lat, 'lng' => $lng];
        }
        try {
            $result = DB::selectOne('EXEC dbo.sp_GeoMap_SaveCityPoints @DatasetKey=?, @ActorID=?, @Revision=?, @RequestID=?, @Changes=?', [
                self::MAP_DATASET, $this->actorId(), $input['revision'], $input['requestId'], json_encode($changes, JSON_THROW_ON_ERROR),
            ]);
        } catch (QueryException $e) {
            return match ((int) ($e->errorInfo[1] ?? 0)) {
                51084 => response()->json(['message' => 'نقطه تکراری است یا با شهرستان شهر سازگار نیست.'], 422),
                51085 => response()->json(['message' => 'اتصال‌ها تغییر کرده‌اند. ابتدا فهرست را تازه‌سازی کنید.'], 409),
                default => throw $e,
            };
        }

        return response()->json(['revision' => $result->revision]);
    }

    public function saveMapConnections(Request $request, GeoCityPointCatalog $catalog)
    {
        $this->authorizeCrm(self::PERM);
        abort_unless($this->canManageMap(), 403);
        $batch = $request->validate([
            'requestId' => 'required|uuid',
            'boundaries' => 'nullable|array:revision,changes',
            'points' => 'nullable|array:revision,changes',
        ]);
        abort_unless(isset($batch['boundaries']) || isset($batch['points']), 422, 'تغییری برای ذخیره وجود ندارد.');

        DB::transaction(function () use ($request, $batch, $catalog) {
            foreach (['boundaries', 'points'] as $kind) {
                if (!isset($batch[$kind])) {
                    continue;
                }
                $part = $request->duplicate(request: $batch[$kind] + ['requestId' => $batch['requestId']]);
                $part->setJson(new \Symfony\Component\HttpFoundation\InputBag(
                    $batch[$kind] + ['requestId' => $batch['requestId']]
                ));
                $response = $kind === 'boundaries' ? $this->saveMapMappings($part) : $this->saveCityPoints($part, $catalog);
                if (!$response->isSuccessful()) {
                    throw new HttpResponseException($response);
                }
            }
        });

        return response()->json(['success' => true]);
    }

    /* ---------- استان ---------- */

    public function provincesIndex(Request $request)
    {
        $this->authorizeGeographyView();
        $validated = $request->validate(['search' => 'nullable|string|max:200', 'isActive' => 'nullable|boolean']);

        return $this->runCrm(fn () => ['items' => $this->masterData->listProvinces(
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function provincesStore(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        $validated = $request->validate([
            'provinceId'  => 'nullable|integer|exists:CrmProvinces,ProvinceID',
            'displayName' => 'required|string|max:200',
            'sortOrder'   => 'nullable|integer',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->masterData->saveProvince($validated, $this->actorId());

            return ['message' => $res->Message ?? 'استان ذخیره شد.', 'provinceId' => (int) $res->ProvinceID];
        });
    }

    public function provincesToggle(int $provinceId)
    {
        $this->authorizeCrm(self::PERM);

        return $this->runCrm(function () use ($provinceId) {
            $res = $this->masterData->toggleProvinceActive($provinceId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ استان تغییر کرد.'];
        });
    }

    /* ---------- شهرستان (زیرمجموعهٔ استان) ---------- */

    public function countiesIndex(Request $request)
    {
        $this->authorizeGeographyView();
        $validated = $request->validate([
            'provinceId' => 'nullable|integer',
            'search'     => 'nullable|string|max:200',
            'isActive'   => 'nullable|boolean',
        ]);

        return $this->runCrm(fn () => ['items' => $this->masterData->listCounties(
            $validated['provinceId'] ?? null,
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function countiesStore(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        $validated = $request->validate([
            'countyId'    => 'nullable|integer|exists:CrmCounties,CountyID',
            'provinceId'  => 'required|integer|exists:CrmProvinces,ProvinceID',
            'displayName' => 'required|string|max:200',
            'sortOrder'   => 'nullable|integer',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->masterData->saveCounty($validated, $this->actorId());

            return ['message' => $res->Message ?? 'شهرستان ذخیره شد.', 'countyId' => (int) $res->CountyID];
        });
    }

    public function countiesToggle(int $countyId)
    {
        $this->authorizeCrm(self::PERM);

        return $this->runCrm(function () use ($countyId) {
            $res = $this->masterData->toggleCountyActive($countyId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ شهرستان تغییر کرد.'];
        });
    }

    /* ---------- شهر (زیرمجموعهٔ شهرستان) ---------- */

    public function citiesIndex(Request $request)
    {
        $this->authorizeGeographyView();
        $validated = $request->validate([
            'countyId' => 'nullable|integer',
            'search'   => 'nullable|string|max:200',
            'isActive' => 'nullable|boolean',
        ]);

        return $this->runCrm(fn () => ['items' => $this->masterData->listCities(
            $validated['countyId'] ?? null,
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function citiesStore(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        $validated = $request->validate([
            'cityId'      => 'nullable|integer|exists:CrmCities,CityID',
            'countyId'    => 'required|integer|exists:CrmCounties,CountyID',
            'displayName' => 'required|string|max:200',
            'sortOrder'   => 'nullable|integer',
            // جمعیتِ شهر؛ جمعیتِ شهرستان/استان از جمعِ شهرها محاسبه می‌شود و ورودی ندارد
            'population'  => 'nullable|integer|min:0|max:2147483647',
        ], [
            'population.integer' => 'جمعیت باید عددِ صحیح باشد.',
            'population.min' => 'جمعیت نمی‌تواند منفی باشد.',
            'population.max' => 'جمعیت بیش از حدِ مجاز است.',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->masterData->saveCity($validated, $this->actorId());

            return ['message' => $res->Message ?? 'شهر ذخیره شد.', 'cityId' => (int) $res->CityID];
        });
    }

    public function citiesToggle(int $cityId)
    {
        $this->authorizeCrm(self::PERM);

        return $this->runCrm(function () use ($cityId) {
            $res = $this->masterData->toggleCityActive($cityId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ شهر تغییر کرد.'];
        });
    }

    /* ---------- محله (زیرمجموعهٔ شهر) ---------- */

    public function neighborhoodsIndex(Request $request)
    {
        $this->authorizeGeographyView();
        $validated = $request->validate([
            'cityId'   => 'nullable|integer',
            'search'   => 'nullable|string|max:200',
            'isActive' => 'nullable|boolean',
        ]);

        return $this->runCrm(fn () => ['items' => $this->masterData->listNeighborhoods(
            $validated['cityId'] ?? null,
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function neighborhoodsStore(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        $validated = $request->validate([
            'neighborhoodId' => 'nullable|integer|exists:CrmNeighborhoods,NeighborhoodID',
            'cityId'         => 'required|integer|exists:CrmCities,CityID',
            'displayName'    => 'required|string|max:200',
            'sortOrder'      => 'nullable|integer',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->masterData->saveNeighborhood($validated, $this->actorId());

            return ['message' => $res->Message ?? 'محله ذخیره شد.', 'neighborhoodId' => (int) $res->NeighborhoodID];
        });
    }

    public function neighborhoodsToggle(int $neighborhoodId)
    {
        $this->authorizeCrm(self::PERM);

        return $this->runCrm(function () use ($neighborhoodId) {
            $res = $this->masterData->toggleNeighborhoodActive($neighborhoodId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ محله تغییر کرد.'];
        });
    }

    /* ---------- منطقهٔ شهرداری (مستقل) ---------- */

    public function municipalZonesIndex(Request $request)
    {
        $this->authorizeGeographyView();
        $validated = $request->validate(['search' => 'nullable|string|max:200', 'isActive' => 'nullable|boolean']);

        return $this->runCrm(fn () => ['items' => $this->masterData->listMunicipalZones(
            $validated['search'] ?? null,
            array_key_exists('isActive', $validated) ? (bool) $validated['isActive'] : null,
        )]);
    }

    public function municipalZonesStore(Request $request)
    {
        $this->authorizeCrm(self::PERM);
        $validated = $request->validate([
            'municipalZoneId' => 'nullable|integer|exists:CrmMunicipalZones,MunicipalZoneID',
            'displayName'     => 'required|string|max:200',
            'sortOrder'       => 'nullable|integer',
        ]);

        return $this->runCrm(function () use ($validated) {
            $res = $this->masterData->saveMunicipalZone($validated, $this->actorId());

            return ['message' => $res->Message ?? 'منطقهٔ شهرداری ذخیره شد.', 'municipalZoneId' => (int) $res->MunicipalZoneID];
        });
    }

    public function municipalZonesToggle(int $municipalZoneId)
    {
        $this->authorizeCrm(self::PERM);

        return $this->runCrm(function () use ($municipalZoneId) {
            $res = $this->masterData->toggleMunicipalZoneActive($municipalZoneId, $this->actorId());

            return ['message' => $res->Message ?? 'وضعیتِ منطقهٔ شهرداری تغییر کرد.'];
        });
    }
}
