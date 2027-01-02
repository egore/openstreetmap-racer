#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///
"""Pick an area on a map and import it as a drivable location.

Run from the project root:

    uv run tools/pick_location.py

A local page opens in the browser. Shift-drag (or use "Draw area") to select
the area, give it a name and press Import. The import is
tools/import_location.py, so the result is the same as typing the bounding box
by hand: locations/<name>/ with the map, the terrain and the validation, listed
in the title screen's MAP menu.

The page also takes what the OpenStreetMap export page gives you, so the
selection you already made there can be pasted in: the page's address
(https://www.openstreetmap.org/export#map=16/50.44068/7.66688), or the
"minlon,minlat,maxlon,maxlat" box it prints.

The Source menu switches from Overpass to a region file of Geofabrik (for
instance europe/germany/rheinland-pfalz): Download fetches it once, and areas up
to 100 km2 are then cut from it offline. That needs the osmium command line tool.

The server only listens on 127.0.0.1. The map tiles, the place search and
Leaflet itself are loaded by the browser from the internet.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.request
import webbrowser
from collections.abc import Callable
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import import_location  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
LOCATIONS = ROOT / "locations"
CACHE = LOCATIONS / ".cache"
PAGE = Path(__file__).with_name("pick_location.html")
IMPORTER = Path(__file__).with_name("import_location.py")

KM_PER_DEG_LAT = 111.32
# The whole map is parsed into memory at startup; the README puts the
# comfortable limit at ~10 km2.
WARN_AREA_KM2 = 10.0
MAX_AREA_KM2 = 25.0
# Cut from a region file, the area is baked into streaming tiles instead.
MAX_REGION_AREA_KM2 = import_location.TILED_MAX_KM2
GEOFABRIK_INDEX = "https://download.geofabrik.de/index-v1-nogeom.json"
INDEX_MAX_AGE_SECONDS = 7 * 24 * 3600
NAME_PATTERN = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
NUMBER = r"[-+]?\d+(?:\.\d+)?"
FOUR_NUMBERS = re.compile(r"^\s*({n})\s*[,;\s]\s*({n})\s*[,;\s]\s*({n})\s*[,;\s]\s*({n})\s*$".format(n=NUMBER))


def area_km2(bounds: tuple[float, float, float, float]) -> float:
    min_lon, min_lat, max_lon, max_lat = bounds
    height = (max_lat - min_lat) * KM_PER_DEG_LAT
    width = (max_lon - min_lon) * KM_PER_DEG_LAT * math.cos(math.radians((min_lat + max_lat) / 2))
    return width * height


def slugify(text: str) -> str:
    """A location folder name for free text: lower case, a-z 0-9 and dashes."""
    slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return slug[:64].strip("-")


def check_bounds(values: object) -> tuple[float, float, float, float]:
    """`values` as (min_lon, min_lat, max_lon, max_lat), or ValueError."""
    if not isinstance(values, (list, tuple)) or len(values) != 4:
        raise ValueError("a bounding box needs four numbers: minlon, minlat, maxlon, maxlat")
    try:
        min_lon, min_lat, max_lon, max_lat = (float(v) for v in values)
    except (TypeError, ValueError):
        raise ValueError("a bounding box needs four numbers: minlon, minlat, maxlon, maxlat") from None
    if not all(math.isfinite(v) for v in (min_lon, min_lat, max_lon, max_lat)):
        raise ValueError("the bounding box has a value that is not a number")
    if not (-180 <= min_lon < max_lon <= 180):
        raise ValueError("longitudes must lie in -180..180 with minlon < maxlon")
    if not (-90 <= min_lat < max_lat <= 90):
        raise ValueError("latitudes must lie in -90..90 with minlat < maxlat")
    return (min_lon, min_lat, max_lon, max_lat)


def parse_view(text: str) -> dict:
    """What a pasted OSM link or bounding box points at.

    Returns {"bounds": [minlon, minlat, maxlon, maxlat]} for a box and
    {"center": [lat, lon], "zoom": z} for a view; raises ValueError otherwise.
    A box in the link wins over the map position, as on the export page.
    """
    text = text.strip()
    match = FOUR_NUMBERS.match(text)
    if match:
        return {"bounds": list(check_bounds([float(g) for g in match.groups()]))}

    parts = urlsplit(text)
    query = parse_qs(parts.query)
    fragment = parse_qs(parts.fragment)

    if "bbox" in query:
        return {"bounds": list(check_bounds(query["bbox"][0].split(",")))}
    if all(key in query for key in ("minlon", "minlat", "maxlon", "maxlat")):
        return {"bounds": list(check_bounds([query[k][0] for k in ("minlon", "minlat", "maxlon", "maxlat")]))}

    view = (fragment.get("map") or query.get("map") or [""])[0].split("/")
    if len(view) == 3:
        try:
            zoom, lat, lon = int(float(view[0])), float(view[1]), float(view[2])
        except ValueError:
            pass
        else:
            if -90 <= lat <= 90 and -180 <= lon <= 180:
                return {"center": [lat, lon], "zoom": zoom}
    raise ValueError(
        "not recognised: paste an openstreetmap.org link or four numbers "
        "(minlon, minlat, maxlon, maxlat)")


def existing_locations(locations_dir: Path = LOCATIONS) -> list[dict]:
    """The imported locations with their bounds (from their heightmap metadata)."""
    found = []
    if not locations_dir.is_dir():
        return found
    for folder in sorted(p for p in locations_dir.iterdir() if p.is_dir() and not p.name.startswith(".")):
        if not ((folder / "map.osm").is_file() or (folder / "tiles" / "manifest.json").is_file()):
            continue
        bounds = None
        try:
            meta = json.loads((folder / "map.dem.json").read_text())
            bounds = [meta["min_lon"], meta["min_lat"], meta["max_lon"], meta["max_lat"]]
        except (OSError, ValueError, KeyError):
            pass
        found.append({"name": folder.name, "bounds": bounds})
    return found


def region_file(region: str, locations_dir: Path = LOCATIONS) -> Path:
    return locations_dir / ".cache" / "regions" / import_location.region_file(region).name


def header_bounds(file: Path) -> tuple[float, float, float, float] | None:
    """What the region file declares it covers; ValueError when that cannot be read."""
    try:
        return import_location.pbf_bounds(file)
    except (SystemExit, subprocess.SubprocessError) as exc:
        raise ValueError(str(getattr(exc, "code", None) or exc)) from None


def cached_regions(locations_dir: Path = LOCATIONS) -> list[dict]:
    """The region files downloaded so far, with the area each one covers."""
    regions_dir = locations_dir / ".cache" / "regions"
    found = []
    if not regions_dir.is_dir():
        return found
    for file in sorted(regions_dir.glob("*-latest.osm.pbf")):
        try:
            bounds = header_bounds(file)
        except ValueError:
            bounds = None
        found.append({
            "region": file.name[: -len("-latest.osm.pbf")].replace("__", "/"),
            "size": file.stat().st_size,
            "downloaded": time.strftime("%Y-%m-%d", time.localtime(file.stat().st_mtime)),
            "bounds": list(bounds) if bounds else None,
        })
    return found


def geofabrik_regions(cache: Path = CACHE / "geofabrik-index.json") -> list[dict]:
    """Every region Geofabrik offers as {"id": path, "name": label}. The index is
    fetched at most once a week; a stale copy serves when Geofabrik cannot be
    reached."""
    text = None
    if cache.is_file() and time.time() - cache.stat().st_mtime < INDEX_MAX_AGE_SECONDS:
        text = cache.read_text()
    else:
        try:
            request = urllib.request.Request(GEOFABRIK_INDEX, headers=import_location.USER_AGENT)
            with urllib.request.urlopen(request, timeout=30) as response:
                text = response.read().decode()
            cache.parent.mkdir(parents=True, exist_ok=True)
            cache.write_text(text)
        except OSError:
            text = cache.read_text() if cache.is_file() else None
    regions = []
    try:
        features = json.loads(text or "{}").get("features", [])
    except ValueError:
        features = []
    for feature in features:
        properties = feature.get("properties", {})
        url = (properties.get("urls") or {}).get("pbf")
        if not url:
            continue
        try:
            regions.append({"id": import_location.region_path(url), "name": properties.get("name", "")})
        except ValueError:
            continue
    return sorted(regions, key=lambda r: r["id"])


def check_region(text: object, locations_dir: Path = LOCATIONS) -> str:
    """The Geofabrik path of a region that has been downloaded, or ValueError."""
    if not isinstance(text, str):
        raise ValueError("the region must be text")
    region = import_location.region_path(text)
    if not region_file(region, locations_dir).is_file():
        raise ValueError(f"'{region}' has not been downloaded yet")
    return region


def check_import(payload: object, locations_dir: Path = LOCATIONS) -> tuple[str, tuple[float, float, float, float], str | None]:
    """The (name, bounds, region) of an import request, or ValueError saying
    what is wrong. The region is None for an import from Overpass."""
    if not isinstance(payload, dict):
        raise ValueError("expected a JSON object")
    name = payload.get("name")
    if not isinstance(name, str) or not NAME_PATTERN.match(name):
        raise ValueError("the name may only hold a-z, 0-9, - and _ and must start with a letter or digit")
    bounds = check_bounds(payload.get("bounds"))
    area = area_km2(bounds)
    region = None
    limit = MAX_AREA_KM2
    if payload.get("region"):
        region = check_region(payload["region"], locations_dir)
        limit = MAX_REGION_AREA_KM2
    if area > limit:
        raise ValueError(f"the area is {area:.1f} km2; at most {limit:.0f} km2 can be imported")
    if region is not None:
        covered = header_bounds(region_file(region, locations_dir))
        if covered and not (covered[0] <= bounds[0] and covered[1] <= bounds[1]
                            and bounds[2] <= covered[2] and bounds[3] <= covered[3]):
            raise ValueError(f"the area is not inside the region, which covers "
                             f"{covered[0]},{covered[1]},{covered[2]},{covered[3]}")
    if (locations_dir / name / "map.osm").exists() or (locations_dir / name / "tiles").exists():
        raise ValueError(f"a location called '{name}' exists already; pick another name")
    return name, bounds, region


class ImportJob:
    """One run of import_location.py, its output collected line by line."""

    def __init__(self, name: str, kind: str = "import",
                 on_failure: Callable[[], None] | None = None) -> None:
        self.name = name
        self.kind = kind
        self._on_failure = on_failure
        self.lines: list[str] = []
        self.returncode: int | None = None
        self._lock = threading.Lock()

    def start(self, command: list[str]) -> None:
        self._process = subprocess.Popen(
            command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, bufsize=1)
        threading.Thread(target=self._collect, daemon=True).start()

    def _collect(self) -> None:
        assert self._process.stdout is not None
        for line in self._process.stdout:
            with self._lock:
                self.lines.append(line.rstrip("\n"))
        code = self._process.wait()
        if code != 0 and self._on_failure is not None:
            self._on_failure()
        with self._lock:
            self.returncode = code

    @property
    def running(self) -> bool:
        with self._lock:
            return self.returncode is None

    def snapshot(self, since: int) -> dict:
        with self._lock:
            return {
                "name": self.name,
                "kind": self.kind,
                "running": self.returncode is None,
                "returncode": self.returncode,
                "lines": self.lines[since:],
                "next": len(self.lines),
            }


class Picker:
    """State shared by the request handlers: the one import that may run."""

    def __init__(self, locations_dir: Path = LOCATIONS, importer: Path = IMPORTER) -> None:
        self.locations_dir = locations_dir
        self.importer = importer
        self.job: ImportJob | None = None
        self._lock = threading.Lock()

    def _start(self, job: ImportJob, arguments: list[str],
               before: Callable[[], None] | None = None) -> ImportJob:
        with self._lock:
            if self.job is not None and self.job.running:
                raise ValueError(f"'{self.job.name}' is still being {self.job.kind}ed")
            if before is not None:
                before()
            job.start([sys.executable, "-u", str(self.importer), *arguments])
            self.job = job
            return job

    def start_import(self, payload: object) -> ImportJob:
        name, bounds, region = check_import(payload, self.locations_dir)
        folder = self.locations_dir / name
        # Leave no half-imported folder behind, but never remove one that was
        # already there.
        job = ImportJob(name, "import", None if folder.exists() else (
            lambda: shutil.rmtree(folder, ignore_errors=True)))
        source = ["--region", region] if region else []
        # The importer caches Overpass answers by name only. A leftover of an
        # earlier, failed attempt would silently bring back that attempt's area.
        forget = lambda: (self.locations_dir / ".cache" / f"{name}.osm").unlink(missing_ok=True)  # noqa: E731
        return self._start(job, [name, *source, "--bbox", *[repr(b) for b in bounds]], forget)

    def start_download(self, payload: object) -> ImportJob:
        if not isinstance(payload, dict) or not isinstance(payload.get("region"), str):
            raise ValueError("expected {\"region\": ...}")
        region = import_location.region_path(payload["region"])
        refresh = ["--refresh"] if payload.get("refresh") else []
        return self._start(ImportJob(region, "download"),
                           ["--region", region, "--download-only", *refresh])

    def state(self) -> dict:
        return {
            "locations": existing_locations(self.locations_dir),
            "regions": cached_regions(self.locations_dir),
            "osmium": shutil.which("osmium") is not None,
            "limits": {
                "warn_km2": WARN_AREA_KM2, "max_km2": MAX_AREA_KM2,
                "tiles_km2": import_location.SINGLE_FILE_MAX_KM2,
                "region_max_km2": MAX_REGION_AREA_KM2,
            },
            "job": self.job.snapshot(0) if self.job else None,
        }


def make_handler(picker: Picker, port_holder: list[int]) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: object) -> None:
            pass

        def _host_allowed(self) -> bool:
            # A web page on another site can make the browser talk to
            # localhost; a DNS-rebound name shows up here as a foreign Host.
            return self.headers.get("Host", "") in {
                f"127.0.0.1:{port_holder[0]}", f"localhost:{port_holder[0]}"}

        def _send(self, status: int, body: bytes, content_type: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _json(self, status: int, data: object) -> None:
            self._send(status, json.dumps(data).encode(), "application/json")

        def _read_json(self) -> object:
            if self.headers.get("Content-Type", "").split(";")[0].strip() != "application/json":
                raise ValueError("expected application/json")
            length = int(self.headers.get("Content-Length") or 0)
            if length > 10_000:
                raise ValueError("request too large")
            return json.loads(self.rfile.read(length) or b"null")

        def do_GET(self) -> None:
            if not self._host_allowed():
                return self._json(403, {"error": "forbidden"})
            parts = urlsplit(self.path)
            if parts.path == "/":
                return self._send(200, PAGE.read_bytes(), "text/html; charset=utf-8")
            if parts.path == "/api/state":
                return self._json(200, picker.state())
            if parts.path == "/api/regions":
                return self._json(200, geofabrik_regions())
            if parts.path == "/api/job":
                job = picker.job
                if job is None:
                    return self._json(404, {"error": "no import has been started"})
                since = int(parse_qs(parts.query).get("since", ["0"])[0])
                return self._json(200, job.snapshot(max(since, 0)))
            self._json(404, {"error": "not found"})

        def do_POST(self) -> None:
            if not self._host_allowed():
                return self._json(403, {"error": "forbidden"})
            try:
                payload = self._read_json()
                if self.path == "/api/parse":
                    text = payload.get("text") if isinstance(payload, dict) else None
                    if not isinstance(text, str):
                        raise ValueError("expected {\"text\": ...}")
                    return self._json(200, parse_view(text))
                if self.path == "/api/import":
                    return self._json(200, picker.start_import(payload).snapshot(0))
                if self.path == "/api/download":
                    return self._json(200, picker.start_download(payload).snapshot(0))
            except ValueError as exc:
                return self._json(400, {"error": str(exc)})
            self._json(404, {"error": "not found"})

    return Handler


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=8765, help="port on 127.0.0.1 (default: 8765)")
    ap.add_argument("--no-browser", action="store_true", help="do not open the page")
    args = ap.parse_args(argv)

    port_holder = [args.port]
    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(Picker(), port_holder))
    port_holder[0] = server.server_address[1]
    url = f"http://127.0.0.1:{port_holder[0]}/"
    print(f"Location picker at {url} (Ctrl+C to stop)")
    if not args.no_browser:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
