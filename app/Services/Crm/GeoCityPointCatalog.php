<?php

namespace App\Services\Crm;

final class GeoCityPointCatalog
{
    private array $catalogs = [];
    private array $boundaries = [];

    public function points(string $county): array
    {
        return $this->catalogs[$county] ??= array_column(
            $this->read(resource_path("geo-map/city-points/{$county}.json")), null, 'id'
        );
    }

    public function candidates(string $county, string $cityName, ?int $savedId = null): array
    {
        $name = $this->normalize($cityName);
        $points = array_values($this->points($county));
        $ranks = ['PPLC' => 5, 'PPLA' => 4, 'PPLA2' => 3, 'PPLA3' => 2, 'PPLA4' => 1];
        foreach ($points as &$point) {
            $aliases = array_map($this->normalize(...), $point['aliases']);
            $point['nameMatch'] = $name === $this->normalize($point['name']) || in_array($name, $aliases, true);
            $point['equivalentIds'] = [$point['id']];
            $point['kindLabel'] = match ($point['kind']) {
                'PPLC' => 'پایتخت',
                'PPLA' => 'مرکز استان',
                'PPLA2' => 'مرکز شهرستان',
                'PPLA3', 'PPLA4' => 'مرکز تقسیمات محلی',
                'PPLF' => 'آبادی کشاورزی',
                'PPLL' => 'آبادی کوچک',
                'PPLR' => 'آبادی مذهبی',
                'PPLS' => 'مجموعه آبادی‌ها',
                default => 'سکونتگاه',
            };
        }
        unset($point);
        usort($points, fn ($a, $b) => [$a['adminConflict'], -($ranks[$a['kind']] ?? 0), $a['id']]
            <=> [$b['adminConflict'], -($ranks[$b['kind']] ?? 0), $b['id']]);
        $centers = [];
        $result = [];
        foreach ($points as $point) {
            $key = $this->normalize($point['name']);
            if (isset($ranks[$point['kind']]) && !$point['adminConflict']) {
                $centers[$key][] = $point['id'];
            }
            if ($point['kind'] === 'PPL' && !$point['adminConflict']) {
                $nearby = array_filter($centers[$key] ?? [], function ($id) use ($result, $point) {
                    $center = $result[$id];
                    return $center['admin1'] === $point['admin1']
                        && (!$center['admin2'] || !$point['admin2'] || $center['admin2'] === $point['admin2'])
                        && count(array_intersect(array_unique(array_map($this->normalize(...), $center['aliases'])),
                            array_map($this->normalize(...), $point['aliases']))) >= 2
                        && $this->distanceKm($center, $point) <= 3;
                });
                if (count($nearby) === 1) {
                    $centerId = reset($nearby);
                    $center = $result[$centerId];
                    $center['aliases'] = $point['aliases'] = array_values(array_unique(array_merge($center['aliases'], $point['aliases'])));
                    $center['nameMatch'] = $point['nameMatch'] = $center['nameMatch'] || $point['nameMatch'];
                    $center['equivalentIds'] = $point['equivalentIds'] = [...$center['equivalentIds'], $point['id']];
                    if ($savedId === $point['id']) {
                        $result[$point['id']] = $point;
                        unset($result[$centerId]);
                        $centers[$key] = array_values(array_diff($centers[$key], [$centerId]));
                    } else {
                        $result[$centerId] = $center;
                    }
                    continue;
                }
            }
            $result[$point['id']] = $point;
        }
        usort($result, fn ($a, $b) => [!$a['nameMatch'], $a['adminConflict'], -($ranks[$a['kind']] ?? 0), $a['name'], $a['id']]
            <=> [!$b['nameMatch'], $b['adminConflict'], -($ranks[$b['kind']] ?? 0), $b['name'], $b['id']]);

        return $result;
    }

    private function distanceKm(array $a, array $b): float
    {
        $lat = deg2rad($b['lat'] - $a['lat']);
        $lng = deg2rad($b['lng'] - $a['lng']);
        $h = sin($lat / 2) ** 2 + cos(deg2rad($a['lat'])) * cos(deg2rad($b['lat'])) * sin($lng / 2) ** 2;

        return 12742 * asin(sqrt(min(1, $h)));
    }

    public function contains(string $province, string $county, float $lng, float $lat): bool
    {
        if (!isset($this->boundaries[$province])) {
            $data = $this->read(public_path("geo-map-assets/irn-ocha-v01/counties/{$province}.geojson"));
            $this->boundaries[$province] = array_column($data['features'] ?? [], 'geometry', 'id');
        }
        $geometry = $this->boundaries[$province][$county] ?? null;
        if (!$geometry) {
            return false;
        }
        $polygons = $geometry['type'] === 'Polygon' ? [$geometry['coordinates']] : $geometry['coordinates'];
        foreach ($polygons as $polygon) {
            if ($this->insideRing($polygon[0], $lng, $lat)
                && !collect(array_slice($polygon, 1))->contains(fn ($hole) => $this->insideRing($hole, $lng, $lat))) {
                return true;
            }
        }

        return false;
    }

    private function insideRing(array $ring, float $lng, float $lat): bool
    {
        $inside = false;
        [$x1, $y1] = $ring[array_key_last($ring)];
        foreach ($ring as [$x2, $y2]) {
            if (($y1 > $lat) !== ($y2 > $lat) && $lng < ($x2 - $x1) * ($lat - $y1) / ($y2 - $y1) + $x1) {
                $inside = !$inside;
            }
            [$x1, $y1] = [$x2, $y2];
        }

        return $inside;
    }

    public function normalize(string $name): string
    {
        return mb_strtolower(preg_replace('/[\s\x{200c}\x{200e}\x{200f}\x{064b}-\x{065f}]+/u', '', strtr($name, ['ي' => 'ی', 'ى' => 'ی', 'ك' => 'ک'])));
    }

    private function read(string $path): array
    {
        return is_file($path) ? json_decode(file_get_contents($path), true, flags: JSON_THROW_ON_ERROR) : [];
    }
}
