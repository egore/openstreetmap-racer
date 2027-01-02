#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""Import a drivable location: OSM extract, DEM bake and validation in one go.

Run from the project root:

    uv run tools/import_location.py koblenz --bbox 7.56 50.34 7.62 50.37
    uv run tools/import_location.py duluth --center 46.7867 -92.1005 --radius-km 2

The extract comes from the Overpass API by default. For larger areas, and for
working offline, cut it from a Geofabrik region file instead:

    uv run tools/import_location.py --region europe/germany/rheinland-pfalz --download-only
    uv run tools/import_location.py eifel --region europe/germany/rheinland-pfalz \\
        --bbox 6.85 50.33 7.05 50.42

--region takes a Geofabrik path or the URL of its .osm.pbf page, and downloads the
file once into locations/.cache/regions/ (--refresh downloads it again).
--pbf uses a .osm.pbf you already have. Cutting needs the osmium command line
tool (brew install osmium-tool). A region can be far larger than the game can
hold, so it is the area you cut that becomes the location: up to ~10 km2 as one
map.osm, beyond that as a streaming tile cache (see tools/bake_osm_tiles.py).

Creates locations/<name>/ containing:

    map.osm        OpenStreetMap extract (Overpass API, like the export page;
                   instead tiles/ with manifest.json for a large area)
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
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bake_osm_tiles  # noqa: E402
from bake_dem import copernicus_tiles_for_bounds  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / "locations" / ".cache"
REGIONS = CACHE / "regions"
USER_AGENT = {"User-Agent": "openstreetmap-racer-import/1.0"}
OVERPASS_HOSTS = (
    "overpass-api.de",
    "overpass.kumi.systems",
    "overpass.private.coffee",
)
# A cached extract smaller than this is an error page, not a map.
MIN_OSM_BYTES = 100_000
KM_PER_DEG_LAT = 111.32
# The game loads a single map.osm whole; above this area it streams tiles.
SINGLE_FILE_MAX_KM2 = 10.0
# The tile baker keeps every node of the area in memory.
TILED_MAX_KM2 = 100.0
TILE_SIZE = 200.0
GEOFABRIK = "https://download.geofabrik.de"
REGION_SEGMENT = r"[a-z0-9]+(?:[-_][a-z0-9]+)*"
REGION_PATTERN = re.compile(rf"^{REGION_SEGMENT}(?:/{REGION_SEGMENT})*$")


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


def area_km2(bounds: tuple[float, float, float, float]) -> float:
    min_lon, min_lat, max_lon, max_lat = bounds
    width = (max_lon - min_lon) * KM_PER_DEG_LAT * math.cos(math.radians((min_lat + max_lat) / 2))
    return width * (max_lat - min_lat) * KM_PER_DEG_LAT


def dem_width(bounds: tuple[float, float, float, float]) -> int:
    """Heightmap width in pixels: one per ~10 m, so the smoothing window covers
    the same distance on a large area as on a small one (512 px up to ~5 km)."""
    min_lon, min_lat, max_lon, max_lat = bounds
    width_m = (max_lon - min_lon) * 111132.0 * math.cos(math.radians((min_lat + max_lat) / 2))
    return max(512, min(3072, round(width_m / 10)))


def region_path(text: str) -> str:
    """The Geofabrik path of a region given as a path or as the URL of its
    .osm.pbf, e.g. "europe/germany/rheinland-pfalz". ValueError when it is
    none of those."""
    path = text.strip()
    if "://" in path:
        parts = urllib.parse.urlsplit(path)
        if parts.hostname != "download.geofabrik.de":
            raise ValueError("a region URL must be on download.geofabrik.de")
        path = parts.path
    path = path.strip("/")
    for suffix in ("-latest.osm.pbf", ".osm.pbf", ".html"):
        if path.endswith(suffix):
            path = path[: -len(suffix)]
            break
    if not REGION_PATTERN.match(path):
        raise ValueError(
            f"'{text}' is not a Geofabrik region, e.g. europe/germany/rheinland-pfalz")
    # Geofabrik keeps a region in a folder of its own, rheinland-pfalz/rheinland-pfalz-
    # latest.osm.pbf; its older address without the folder still redirects there.
    parts = path.split("/")
    if len(parts) > 1 and parts[-1] == parts[-2]:
        path = "/".join(parts[:-1])
    return path


def region_file(region: str) -> Path:
    """Where the download of `region` (a region_path) is kept. A path holds no
    double underscore, so "__" stands for "/" without ambiguity."""
    return REGIONS / (region.replace("/", "__") + "-latest.osm.pbf")


def require_osmium() -> str:
    osmium = shutil.which("osmium")
    if osmium is None:
        raise SystemExit(
            "Cutting an area from a region file needs the osmium command line tool:\n"
            "  brew install osmium-tool      (macOS)\n"
            "  apt install osmium-tool       (Debian/Ubuntu)")
    return osmium


def fetch_region(region: str, refresh: bool = False) -> Path:
    """The Geofabrik extract of `region`, downloaded unless it is cached."""
    dest = region_file(region)
    if dest.exists() and not refresh:
        print(f"cached: {dest.name}")
        return dest
    url = bake_osm_tiles.geofabrik_url(region)
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    print(f"downloading {url}")
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=USER_AGENT),
                                    timeout=60) as response, open(part, "wb") as out:
            total = int(response.headers.get("Content-Length") or 0)
            done, shown = 0, 0
            while chunk := response.read(1 << 20):
                out.write(chunk)
                done += len(chunk)
                if total and done * 10 // total > shown:
                    shown = done * 10 // total
                    print(f"  {shown * 10}% ({done / 1e6:.0f} of {total / 1e6:.0f} MB)", flush=True)
    except urllib.error.HTTPError as exc:
        part.unlink(missing_ok=True)
        if exc.code == 404:
            raise SystemExit(f"Geofabrik has no region '{region}' (see {GEOFABRIK}/)")
        raise SystemExit(f"download failed: {exc}")
    except BaseException:
        part.unlink(missing_ok=True)
        raise
    part.replace(dest)
    try:
        bake_osm_tiles._verify_md5(dest, url)
    except SystemExit:
        dest.unlink(missing_ok=True)
        raise
    print(f"  {dest.stat().st_size / 1e6:.0f} MB -> {dest}")
    return dest


def pbf_bounds(pbf: Path) -> tuple[float, float, float, float] | None:
    """The bounding box a .osm.pbf declares in its header (min_lon, min_lat,
    max_lon, max_lat), without reading the data."""
    result = subprocess.run(
        [require_osmium(), "fileinfo", "--json", str(pbf)],
        capture_output=True, text=True, timeout=120)
    if result.returncode != 0:
        raise SystemExit(f"osmium cannot read {pbf}:\n{result.stderr}")
    boxes = json.loads(result.stdout).get("header", {}).get("boxes") or []
    return tuple(boxes[0]) if boxes else None


def extract_map_osm(pbf: Path, bounds: tuple[float, float, float, float], dest: Path) -> Path:
    """Cut `bounds` out of `pbf` as one .osm file, with the whole of every way
    that reaches into it, like the extract of the export page."""
    min_lon, min_lat, max_lon, max_lat = bounds
    print(f"cutting {min_lon},{min_lat},{max_lon},{max_lat} out of {pbf.name}")
    result = subprocess.run(
        [require_osmium(), "extract", "-b", f"{min_lon},{min_lat},{max_lon},{max_lat}",
         "-s", "complete_ways", "--set-bounds", "--overwrite",
         "-f", "osm,add_metadata=false", "-o", str(dest), str(pbf)],
        capture_output=True, text=True)
    if result.returncode != 0:
        dest.unlink(missing_ok=True)
        raise SystemExit(f"osmium extract failed:\n{result.stdout}{result.stderr}")
    print(f"  {dest.stat().st_size / 1e6:.1f} MB -> {dest}")
    return dest


def bake_tiles(pbf: Path, bounds: tuple[float, float, float, float], out_dir: Path) -> None:
    """Cut `bounds` out of `pbf` into the streaming tile cache of a location."""
    print("baking tiles...")
    subprocess.run(
        ["uv", "run", "tools/bake_osm_tiles.py", "--pbf", str(pbf),
         "--bounds", *[repr(b) for b in bounds],
         "--tile-size", str(TILE_SIZE), "--out-dir", str(out_dir)],
        check=True, cwd=ROOT)


def bounds_from_center(lat: float, lon: float, radius_km: float) -> tuple[float, float, float, float]:
    dlat = radius_km / KM_PER_DEG_LAT
    dlon = radius_km / (KM_PER_DEG_LAT * math.cos(math.radians(lat)))
    return (lon - dlon, lat - dlat, lon + dlon, lat + dlat)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", nargs="?", help="location folder name, e.g. koblenz")
    ap.add_argument("--bbox", nargs=4, type=float, metavar=("MINLON", "MINLAT", "MAXLON", "MAXLAT"))
    ap.add_argument("--center", nargs=2, type=float, metavar=("LAT", "LON"))
    ap.add_argument("--radius-km", type=float, default=2.0,
                    help="half the side of the square around --center (default: 2)")
    source = ap.add_mutually_exclusive_group()
    source.add_argument("--region", metavar="PATH_OR_URL",
                        help="cut the area out of this Geofabrik region, e.g. "
                             "europe/germany/rheinland-pfalz (downloaded once)")
    source.add_argument("--pbf", type=Path, metavar="FILE",
                        help="cut the area out of this .osm.pbf file")
    ap.add_argument("--download-only", action="store_true",
                    help="only download the --region file, import nothing")
    ap.add_argument("--refresh", action="store_true",
                    help="download the --region file again even if it is cached")
    ap.add_argument("--tiles", action="store_true",
                    help="bake a streaming tile cache instead of one map.osm "
                         f"(the default above {SINGLE_FILE_MAX_KM2:g} km2 of a region or .pbf)")
    ap.add_argument("--smooth", type=int, default=9,
                    help="DEM median-filter window in pixels (default: 9; 0 = off)")
    ap.add_argument("--smooth-passes", type=int, default=2,
                    help="DEM median-filter passes (default: 2)")
    ap.add_argument("--activate", action="store_true",
                    help="also copy the map files over data/map.*")
    ap.add_argument("--skip-validate", action="store_true",
                    help="do not run tools/validate_map.py")
    args = ap.parse_args(argv)

    pbf: Path | None = args.pbf
    region = ""
    if args.region:
        try:
            region = region_path(args.region)
        except ValueError as exc:
            ap.error(str(exc))
        pbf = fetch_region(region, args.refresh)
        if args.download_only:
            return 0
    elif args.download_only:
        ap.error("--download-only needs --region")
    if pbf is not None and not pbf.exists():
        ap.error(f"no such file: {pbf}")

    if not args.name:
        ap.error("give the location a name")
    if not re.match(r"^[a-z0-9][a-z0-9_-]*$", args.name):
        ap.error("the name may only hold a-z, 0-9, - and _")
    if args.bbox:
        bounds = tuple(args.bbox)
    elif args.center:
        bounds = bounds_from_center(args.center[0], args.center[1], args.radius_km)
    else:
        ap.error("give --bbox or --center")
    area = area_km2(bounds)

    tiled = args.tiles or (pbf is not None and area > SINGLE_FILE_MAX_KM2)
    if tiled and pbf is None:
        ap.error("--tiles needs --region or --pbf: Overpass areas are imported as one map.osm")
    if tiled and args.activate:
        ap.error("--activate copies a single map.osm; it cannot activate a tile cache")
    if tiled and area > TILED_MAX_KM2:
        print(f"warning: {area:.0f} km2 is above {TILED_MAX_KM2:g} km2; baking it needs a lot of memory")

    if pbf is not None:
        header = pbf_bounds(pbf)
        if header is not None:
            min_lon, min_lat, max_lon, max_lat = bounds
            h_min_lon, h_min_lat, h_max_lon, h_max_lat = header
            if min_lon < h_min_lon or min_lat < h_min_lat or max_lon > h_max_lon or max_lat > h_max_lat:
                ap.error(f"the area is not inside {pbf.name}, which covers "
                         f"{h_min_lon},{h_min_lat},{h_max_lon},{h_max_lat}")

    loc = ROOT / "locations" / args.name
    loc.mkdir(parents=True, exist_ok=True)
    if pbf is None:
        shutil.rmtree(loc / "tiles", ignore_errors=True)
        shutil.copy(fetch_osm(bounds, CACHE / f"{args.name}.osm"), loc / "map.osm")
        osm_source = "OpenStreetMap via Overpass (ODbL)"
    elif tiled:
        # The game streams tiles/ when it exists, and a stale map.osm would only confuse.
        (loc / "map.osm").unlink(missing_ok=True)
        bake_tiles(pbf, bounds, loc / "tiles")
    else:
        shutil.rmtree(loc / "tiles", ignore_errors=True)
        extract_map_osm(pbf, bounds, loc / "map.osm")
    if pbf is not None:
        osm_source = (f"OpenStreetMap via Geofabrik {region} (ODbL)" if region
                      else f"OpenStreetMap, {pbf.name} (ODbL)")

    dem_args: list[str] = []
    for tile in copernicus_tiles_for_bounds(bounds):
        dem_args += ["--dem", str(fetch(tile["https"], CACHE / f"{tile['name']}.tif"))]

    print("baking DEM...")
    subprocess.run(
        ["uv", "run", "tools/bake_dem.py", *dem_args,
         "--bounds", *[str(b) for b in bounds],
         "--width", str(dem_width(bounds)),
         "--out-png", str(loc / "map.dem.png"),
         "--out-json", str(loc / "map.dem.json"),
         "--smooth", str(args.smooth), "--smooth-passes", str(args.smooth_passes),
         "--source", "Copernicus GLO-30"],
        check=True, cwd=ROOT)

    summary = ""
    if tiled:
        print("skipping validation: validate_map.py reads a single map.osm")
    elif not args.skip_validate:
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
        "format": "tiles" if tiled else "osm",
        "osm_source": osm_source,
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
