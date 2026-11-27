"""Build locally hosted map assets from the pinned OCHA GeoJSON archive."""

import hashlib
import json
from pathlib import Path
from zipfile import ZipFile

from shapely import coverage_is_valid, coverage_simplify, is_valid, make_valid
from shapely.geometry import mapping, shape

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "resources/geo-map/source/irn_admin_boundaries.geojson.zip"
OUTPUT = ROOT / "public/geo-map-assets/irn-ocha-v01"
PALETTE = (
    "#c46072", "#518fbd", "#569873", "#ae8550", "#9566af", "#468f97",
    "#d37b58", "#6485b9", "#83964f", "#bc6e96", "#4b9a8c", "#bf9452",
    "#7b73b5", "#ce6664", "#608eaa", "#a174ab", "#69964d", "#bd745c",
    "#578f88", "#9878ba", "#b98357", "#6c83ac", "#759a72", "#cc7485",
    "#508ea8", "#a89658", "#ad77a2", "#418f83", "#bc836b", "#7d85b7", "#8e9b55",
)


def checksum(data):
    return hashlib.sha256(data).hexdigest()


def write(name, value):
    data = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    path = OUTPUT / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return {"bytes": len(data), "sha256": checksum(data)}


def collection(features):
    return {"type": "FeatureCollection", "features": features}


def feature(record, geometry, level, color):
    properties = record["properties"]
    prefix = f"adm{level}"
    return {
        "type": "Feature",
        "id": properties[f"{prefix}_pcode"],
        "properties": {
            "name": properties[f"{prefix}_name1"] or properties[f"{prefix}_name"],
            "parent": properties.get("adm1_pcode") if level == 2 else "IR",
            "color": color,
            "bounds": geometry.bounds,
            "label": [geometry.representative_point().x, geometry.representative_point().y],
        },
        "geometry": mapping(geometry),
    }


def polygonal(geometry):
    if geometry.geom_type in ("Polygon", "MultiPolygon"):
        return geometry
    parts = [part for part in geometry.geoms if part.geom_type in ("Polygon", "MultiPolygon")]
    from shapely import union_all
    return union_all(parts)


with ZipFile(SOURCE) as archive:
    raw = [archive.read(f"irn_admin{level}.geojson") for level in range(3)]
records = [json.loads(data)["features"] for data in raw]
assert [len(level) for level in records] == [1, 31, 429]
assert all(len({f["properties"][f"adm{i}_pcode"] for f in rows}) == len(rows)
           for i, rows in enumerate(records))
original = [[shape(record["geometry"]) for record in rows] for rows in records]
invalid = [[index for index, geom in enumerate(rows) if not is_valid(geom)] for rows in original]
geometries = [[polygonal(make_valid(geom)) if not is_valid(geom) else geom for geom in rows] for rows in original]
assert all(is_valid(geom) and geom.geom_type in ("Polygon", "MultiPolygon") and not geom.is_empty
           for rows in geometries for geom in rows)
coverage = [bool(coverage_is_valid(rows)) for rows in geometries]

# Simplify across the complete national coverage, before splitting by province.
# If the input does not form a valid coverage, preserve its source coordinates.
optimized = []
for index, rows in enumerate(geometries):
    simplified = coverage_simplify(rows, 0.008 if index < 2 else 0.005) if coverage[index] else rows
    assert all(is_valid(geom) and not geom.is_empty for geom in simplified)
    assert not coverage[index] or coverage_is_valid(simplified)
    optimized.append(simplified)

provinces = [feature(record, geom, 1, PALETTE[index]) for index, (record, geom)
             in enumerate(zip(records[1], optimized[1]))]
province_ids = {item["id"] for item in provinces}
counties = {key: [] for key in province_ids}
for record, geom in zip(records[2], optimized[2]):
    parent = record["properties"]["adm1_pcode"]
    group = counties[parent]
    group.append(feature(record, geom, 2, PALETTE[len(group) % len(PALETTE)]))

files = {
    "iran.geojson": write("iran.geojson", collection(provinces)),
    "country.geojson": write("country.geojson", collection([feature(records[0][0], optimized[0][0], 0, PALETTE[0])])),
}
for key, rows in sorted(counties.items()):
    name = f"counties/{key}.geojson"
    files[name] = write(name, collection(rows))
manifest = {
    "source": "OCHA / HDX — Iran (Islamic Republic of) Subnational Administrative Boundaries",
    "url": "https://data.humdata.org/dataset/cod-ab-irn",
    "license": "CC BY 3.0 IGO",
    "version": "v01",
    "source_sha256": checksum(SOURCE.read_bytes()),
    "original_bytes": [len(data) for data in raw],
    "counts": [1, 31, 429],
    "invalid_original_indices": invalid,
    "valid_source_coverage": coverage,
    "files": files,
}
write("manifest.json", manifest)
print(json.dumps({key: value for key, value in manifest.items() if key != "files"}))
print("optimized bytes:", files["country.geojson"]["bytes"], files["iran.geojson"]["bytes"],
      sum(info["bytes"] for name, info in files.items() if name.startswith("counties/")))
