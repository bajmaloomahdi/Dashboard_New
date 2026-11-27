"""Build the local GeoNames catalog from a complete, explicitly supplied IR.zip."""
import hashlib
import json
import sys
import re
import unicodedata
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BOUNDARIES = ROOT / "public/geo-map-assets/irn-ocha-v01"
OUTPUT = ROOT / "resources/geo-map/city-points"


def inside_ring(x, y, ring):
    inside = False
    x1, y1 = ring[-1][:2]
    for x2, y2, *_ in ring:
        if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
            inside = not inside
        x1, y1 = x2, y2
    return inside


def load_counties():
    tiles = defaultdict(list)
    provinces = {p["id"]: p["properties"]["name"] for p in json.loads((BOUNDARIES / "iran.geojson").read_text(encoding="utf-8"))["features"]}
    names = {}
    for path in sorted((BOUNDARIES / "counties").glob("*.geojson")):
        for feature in json.loads(path.read_text(encoding="utf-8"))["features"]:
            names[feature["id"]] = (provinces[path.stem], feature["properties"]["name"])
            geometry = feature["geometry"]
            polygons = geometry["coordinates"]
            if geometry["type"] == "Polygon":
                polygons = [polygons]
            for polygon in polygons:
                xs, ys = zip(*(point[:2] for point in polygon[0]))
                west, east, south, north = min(xs), max(xs), min(ys), max(ys)
                entry = (feature["id"], (west, south, east, north), polygon)
                for tx in range(int(west), int(east) + 1):
                    for ty in range(int(south), int(north) + 1):
                        tiles[tx, ty].append(entry)
    return tiles, names


def normalize(value):
    value = unicodedata.normalize("NFKC", value).translate(str.maketrans("يىك", "ییک"))
    value = re.sub(r"^(?:استان|شهرستان)\s+", "", value.strip())
    return re.sub(r"[\s\u200c\u200e\u200f\u064b-\u065f]+", "", value).casefold()


def names_of(fields):
    return list(dict.fromkeys(filter(None, [fields[1], fields[2], *fields[3].split(",")])))


def main(archive):
    tiles, county_names = load_counties()
    catalog = defaultdict(list)
    counts = Counter()
    admin1, admin2 = defaultdict(set), defaultdict(set)
    with zipfile.ZipFile(archive) as source, source.open("IR.txt") as stream:
        for line in stream:
            fields = line.decode("utf-8").rstrip("\r\n").split("\t")
            if len(fields) == 19 and fields[7] in {"ADM1", "ADM2"}:
                parent_names = admin1[fields[10]] if fields[7] == "ADM1" else admin2[fields[10], fields[11]]
                parent_names.update(map(normalize, names_of(fields)))
    with zipfile.ZipFile(archive) as source, source.open("IR.txt") as stream:
        for line in stream:
            fields = line.decode("utf-8").rstrip("\r\n").split("\t")
            if len(fields) != 19 or fields[6] != "P" or fields[7] in {"PPLH", "PPLQ", "PPLX", "PPLW"}:
                continue
            counts["populated"] += 1
            y, x = float(fields[4]), float(fields[5])
            parents = set()
            for code, (west, south, east, north), polygon in tiles[int(x), int(y)]:
                if west <= x <= east and south <= y <= north and inside_ring(x, y, polygon[0]):
                    if not any(inside_ring(x, y, hole) for hole in polygon[1:]):
                        parents.add(code)
            if len(parents) != 1:
                counts["outsideOrAmbiguous"] += 1
                continue
            aliases = names_of(fields)
            name = next((value for value in aliases if any("\u0600" <= c <= "\u06ff" for c in value)), fields[1])
            county = parents.pop()
            province_name, county_name = map(normalize, county_names[county])
            province_aliases = admin1.get(fields[10], set())
            county_aliases = admin2.get((fields[10], fields[11]), set())
            conflict = (bool(province_aliases) and province_name not in province_aliases
                        or bool(county_aliases) and county_name not in county_aliases)
            catalog[county].append({
                "id": int(fields[0]), "name": name, "aliases": aliases,
                "lng": round(x, 6), "lat": round(y, 6), "kind": fields[7],
                "admin1": fields[10], "admin2": fields[11], "adminConflict": conflict,
            })
            if conflict:
                counts["adminConflict"] += 1
            counts["inside"] += 1
    OUTPUT.mkdir(parents=True, exist_ok=True)
    for county, rows in sorted(catalog.items()):
        (OUTPUT / f"{county}.json").write_text(json.dumps(rows, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    manifest = {
        "source": "https://download.geonames.org/export/dump/IR.zip",
        "license": "CC BY 4.0", "attribution": "GeoNames",
        "sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
        "boundaryDataset": "irn-ocha-v01", "counties": len(catalog), **counts,
    }
    (OUTPUT / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(manifest))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
