#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""Import a drivable location: OSM extract, DEM bake and validation in one go.

Run from the project root:

    uv run tools/import_location.py koblenz --bbox 7.56 50.34 7.62 50.37
    uv run tools/import_location.py duluth --center 46.7867 -92.1005 --radius-km 2

Creates locations/<name>/ containing:

    map.osm        OpenStreetMap extract (Overpass API, like the export page)
    map.dem.png    heightmap baked from Copernicus GLO-30 (tools/bake_dem.py)
    map.dem.json   heightmap metadata
    location.json  name, bounds, sources, smoothing and validation summary

The title screen's MAP menu lists every folder under locations/ that has a
map.osm. --activate additionally copies the map files over data/map.*, the
sample map the game loads by default.

Downloads are cached in locations/.cache/, so re-runs are fast and work offline
after the first fetch. Copernicus tiles are ~40 MB each. Overpass is tried on a
few public mirrors, as the main instance often answers 429/504 when busy.

Attribution: map data (c) OpenStreetMap contributors (ODbL); elevation
Copernicus DEM GLO-30 (free, attribution required).
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bake_dem import copernicus_tiles_for_bounds  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "locations" / ".cache"
USER_AGENT = {"User-Agent": "openstreetmap-racer-import/1.0"}
OVERPASS_HOSTS = (
    "overpass-api.de",
    "overpass.kumi.systems",
    "overpass.private.coffee",
)
# A cached extract smaller than this is an error page, not a map.
MIN_OSM_BYTES = 100_000
KM_PER_DEG_LAT = 111.32


def fetch(url: str, dest: Path) -> Path:
    """Download `url` to `dest` unless a non-empty copy is already there."""
    if dest.exists() and dest.stat().st_size > 0:
        print(f"cached: {dest.name}")
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    print(f"downloading {url}")
    request = urllib.request.Request(url, headers=USER_AGENT)
    with urllib.request.urlopen(request, timeout=300) as response, open(dest, "wb") as out:
        shutil.copyfileobj(response, out)
    print(f"  {dest.stat().st_size / 1e6:.1f} MB -> {dest}")
    return dest


def overpass_query(bounds: tuple[float, float, float, float]) -> str:
    """The Overpass QL for what openstreetmap.org's "map call" (the export
    page) returns: the nodes in `bounds`, the ways and relations through them
    and the nodes of those ways. Not the members of the relations: a single
    boundary or route relation would pull in a whole region."""
    min_lon, min_lat, max_lon, max_lat = bounds
    return (
        f"[out:xml][timeout:180][bbox:{min_lat},{min_lon},{max_lat},{max_lon}];"
        "node->.n;way(bn.n)->.w;(rel(bn.n);rel(bw.w);)->.r;"
        "(.n;.w;.r;node(w.w););out meta;")


def post_overpass(host: str, query: str, dest: Path) -> Path:
    """Run `query` on one Overpass mirror and store the answer in `dest`."""
    url = f"https://{host}/api/interpreter"
    print(f"querying {url}")
    request = urllib.request.Request(
        url, data=urllib.parse.urlencode({"data": query}).encode(), headers=USER_AGENT)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(request, timeout=300) as response, open(dest, "wb") as out:
        shutil.copyfileobj(response, out)
    with open(dest, "rb") as answer:
        answer.seek(max(dest.stat().st_size - 2000, 0))
        tail = answer.read().decode("utf-8", "replace")
    # A query that ran out of time or memory is answered with 200 and a remark.
    if "<remark>" in tail and "error" in tail:
        raise RuntimeError(tail[tail.index("<remark>"):].split("</remark>")[0][8:].strip())
    print(f"  {dest.stat().st_size / 1e6:.1f} MB -> {dest}")
    return dest


def fetch_osm(bounds: tuple[float, float, float, float], dest: Path) -> Path:
    """The OSM extract for `bounds`, from the first Overpass mirror that answers."""
    if dest.exists() and dest.stat().st_size > MIN_OSM_BYTES:
        print(f"cached: {dest.name}")
        return dest
    query = overpass_query(bounds)
    last_error: Exception | None = None
    for host in OVERPASS_HOSTS:
        try:
            return post_overpass(host, query, dest)
        except Exception as exc:  # 429/502/504 when a mirror is at capacity
            print(f"{host} failed ({exc}); trying the next mirror")
            last_error = exc
            dest.unlink(missing_ok=True)
    raise SystemExit(f"All Overpass mirrors failed: {last_error}")


def bounds_from_center(lat: float, lon: float, radius_km: float) -> tuple[float, float, float, float]:
    dlat = radius_km / KM_PER_DEG_LAT
    dlon = radius_km / (KM_PER_DEG_LAT * math.cos(math.radians(lat)))
    return (lon - dlon, lat - dlat, lon + dlon, lat + dlat)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", help="location folder name, e.g. koblenz")
    ap.add_argument("--bbox", nargs=4, type=float, metavar=("MINLON", "MINLAT", "MAXLON", "MAXLAT"))
    ap.add_argument("--center", nargs=2, type=float, metavar=("LAT", "LON"))
    ap.add_argument("--radius-km", type=float, default=2.0,
                    help="half the side of the square around --center (default: 2)")
    ap.add_argument("--smooth", type=int, default=9,
                    help="DEM median-filter window in pixels (default: 9; 0 = off)")
    ap.add_argument("--smooth-passes", type=int, default=2,
                    help="DEM median-filter passes (default: 2)")
    ap.add_argument("--activate", action="store_true",
                    help="also copy the map files over data/map.*")
    ap.add_argument("--skip-validate", action="store_true",
                    help="do not run tools/validate_map.py")
    args = ap.parse_args(argv)

    if args.bbox:
        bounds = tuple(args.bbox)
    elif args.center:
        bounds = bounds_from_center(args.center[0], args.center[1], args.radius_km)
    else:
        ap.error("give --bbox or --center")

    loc = ROOT / "locations" / args.name
    loc.mkdir(parents=True, exist_ok=True)
    shutil.copy(fetch_osm(bounds, CACHE / f"{args.name}.osm"), loc / "map.osm")

    dem_args: list[str] = []
    for tile in copernicus_tiles_for_bounds(bounds):
        dem_args += ["--dem", str(fetch(tile["https"], CACHE / f"{tile['name']}.tif"))]

    print("baking DEM...")
    subprocess.run(
        ["uv", "run", "tools/bake_dem.py", *dem_args,
         "--bounds", *[str(b) for b in bounds],
         "--out-png", str(loc / "map.dem.png"),
         "--out-json", str(loc / "map.dem.json"),
         "--smooth", str(args.smooth), "--smooth-passes", str(args.smooth_passes),
         "--source", "Copernicus GLO-30"],
        check=True, cwd=ROOT)

    summary = ""
    if not args.skip_validate:
        print("validating...")
        result = subprocess.run(
            ["uv", "run", "tools/validate_map.py",
             "--osm", str(loc / "map.osm"), "--dem", str(loc / "map.dem.png"),
             "--meta", str(loc / "map.dem.json"), "--top", "5"],
            cwd=ROOT, capture_output=True, text=True)
        print(result.stdout)
        summary = next((line for line in result.stdout.splitlines()
                        if line.startswith("Errors:")), "")

    (loc / "location.json").write_text(json.dumps({
        "name": args.name,
        "bounds": bounds,
        "osm_source": "OpenStreetMap via Overpass (ODbL)",
        "dem_source": "Copernicus GLO-30 DSM"
                      + (", median-smoothed" if args.smooth >= 3 else ""),
        "smooth": args.smooth,
        "smooth_passes": args.smooth_passes,
        "validation": summary,
    }, indent=2) + "\n")

    if args.activate:
        for name in ("map.osm", "map.dem.png", "map.dem.json"):
            shutil.copy(loc / name, ROOT / "data" / name)
        print(f"activated {args.name}: data/map.* updated")
    print(f"done: {loc}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
