#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = ["pytest"]
# ///
"""Unit tests for tools/pick_location.py.

Run with:  uv run tools/test_pick_location.py
"""

from __future__ import annotations

import importlib.util
import json
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

import pytest

_SPEC = importlib.util.spec_from_file_location(
    "pick_location", Path(__file__).with_name("pick_location.py")
)
pick = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(pick)

BOX = [7.56, 50.34, 7.60, 50.36]

FAKE_IMPORTER = """
import sys
name = sys.argv[1]
print("importing", name, *sys.argv[2:])
if name.startswith("bad"):
    sys.exit(3)
"""


def test_area_of_a_thin_box_at_the_equator():
    assert pick.area_km2((0, -0.01, 0.02, 0.01)) == pytest.approx(0.02 * 0.02 * 111.32 ** 2, rel=1e-3)


def test_area_shrinks_with_latitude():
    assert pick.area_km2((0, 60, 1, 61)) < 0.52 * pick.area_km2((0, 0, 1, 1))


def test_parse_osm_export_link_centres_the_view():
    view = pick.parse_view("https://www.openstreetmap.org/export#map=16/50.44068/7.66688")
    assert view == {"center": [50.44068, 7.66688], "zoom": 16}


def test_parse_link_with_a_box_prefers_the_box():
    view = pick.parse_view(
        "https://www.openstreetmap.org/export?bbox=7.6,50.4,7.7,50.5&layers=N#map=16/50.44/7.66")
    assert view == {"bounds": [7.6, 50.4, 7.7, 50.5]}


def test_parse_link_with_named_box_parameters():
    view = pick.parse_view(
        "https://www.openstreetmap.org/export?minlon=7.6&minlat=50.4&maxlon=7.7&maxlat=50.5")
    assert view == {"bounds": [7.6, 50.4, 7.7, 50.5]}


@pytest.mark.parametrize("text", [
    "7.6,50.4,7.7,50.5", "7.6, 50.4, 7.7, 50.5", "  7.6 50.4 7.7 50.5 ", "7.6;50.4;7.7;50.5"])
def test_parse_plain_box(text):
    assert pick.parse_view(text) == {"bounds": [7.6, 50.4, 7.7, 50.5]}


def test_parse_negative_coordinates():
    assert pick.parse_view("-92.12,46.77,-92.09,46.80") == {"bounds": [-92.12, 46.77, -92.09, 46.8]}


@pytest.mark.parametrize("text", [
    "", "hello", "https://example.org/", "7.6,50.4,7.5,50.5", "7.6,50.4,7.7",
    "https://www.openstreetmap.org/#map=16/95/7.6", "7.6,91,7.7,92"])
def test_parse_rejects_nonsense(text):
    with pytest.raises(ValueError):
        pick.parse_view(text)


def test_slugify():
    assert pick.slugify("Höhr-Grenzhausen, Germany") == "h-hr-grenzhausen-germany"
    assert pick.slugify("  Duluth  ") == "duluth"
    assert pick.slugify("???") == ""


@pytest.mark.parametrize("name", ["", "Koblenz", "../etc", "a b", "-x", "a" * 65, None, 3])
def test_import_rejects_bad_names(name, tmp_path):
    with pytest.raises(ValueError):
        pick.check_import({"name": name, "bounds": BOX}, tmp_path)


def test_import_rejects_an_area_that_is_too_large(tmp_path):
    with pytest.raises(ValueError, match="km2"):
        pick.check_import({"name": "big", "bounds": [7.0, 50.0, 8.0, 51.0]}, tmp_path)


def test_import_rejects_an_existing_location(tmp_path):
    (tmp_path / "koblenz").mkdir()
    (tmp_path / "koblenz" / "map.osm").write_text("<osm/>")
    with pytest.raises(ValueError, match="exists already"):
        pick.check_import({"name": "koblenz", "bounds": BOX}, tmp_path)


def test_import_accepts_a_valid_request(tmp_path):
    name, bounds, region = pick.check_import({"name": "koblenz", "bounds": BOX}, tmp_path)
    assert name == "koblenz"
    assert bounds == tuple(BOX)
    assert region is None


def test_a_location_baked_into_tiles_exists_too(tmp_path):
    (tmp_path / "eifel" / "tiles").mkdir(parents=True)
    with pytest.raises(ValueError, match="exists already"):
        pick.check_import({"name": "eifel", "bounds": BOX}, tmp_path)


def test_existing_locations_read_bounds_from_the_heightmap_metadata(tmp_path):
    (tmp_path / "a").mkdir()
    (tmp_path / "a" / "map.osm").write_text("<osm/>")
    (tmp_path / "a" / "map.dem.json").write_text(json.dumps(
        {"min_lon": 1, "min_lat": 2, "max_lon": 3, "max_lat": 4}))
    (tmp_path / "b").mkdir()
    (tmp_path / "b" / "map.osm").write_text("<osm/>")
    (tmp_path / "tiled" / "tiles").mkdir(parents=True)
    (tmp_path / "tiled" / "tiles" / "manifest.json").write_text("{}")
    (tmp_path / "empty").mkdir()
    (tmp_path / ".cache").mkdir()
    assert pick.existing_locations(tmp_path) == [
        {"name": "a", "bounds": [1, 2, 3, 4]}, {"name": "b", "bounds": None},
        {"name": "tiled", "bounds": None}]


# ─── Regions ─────────────────────────────────────────────────────────────────

REGION = "europe/germany/rheinland-pfalz"
REGION_BOX = [6.0, 48.9, 8.6, 50.95]        # what the region file declares
EIFEL = [6.90, 50.33, 6.96, 50.37]          # ~19 km2, inside it


def _download(tmp_path, region=REGION):
    file = pick.region_file(region, tmp_path)
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_bytes(b"pbf")
    return file


@pytest.fixture
def region_header(monkeypatch):
    monkeypatch.setattr(pick, "header_bounds", lambda file: tuple(REGION_BOX))


def test_a_region_must_be_downloaded_before_an_area_is_cut_from_it(tmp_path):
    with pytest.raises(ValueError, match="not been downloaded"):
        pick.check_import({"name": "eifel", "bounds": EIFEL, "region": REGION}, tmp_path)


def test_a_region_may_be_given_as_its_url(tmp_path, region_header):
    _download(tmp_path)
    url = "https://download.geofabrik.de/europe/germany/rheinland-pfalz-latest.osm.pbf"
    _, _, region = pick.check_import({"name": "eifel", "bounds": EIFEL, "region": url}, tmp_path)
    assert region == REGION


def test_a_region_allows_a_larger_area_than_overpass(tmp_path, region_header):
    _download(tmp_path)
    big = [6.5, 50.0, 6.6, 50.1]
    assert 25 < pick.area_km2(big) < 100
    pick.check_import({"name": "eifel", "bounds": big, "region": REGION}, tmp_path)
    with pytest.raises(ValueError, match="km2"):
        pick.check_import({"name": "eifel", "bounds": big}, tmp_path)


def test_a_region_area_has_an_upper_limit_too(tmp_path, region_header):
    _download(tmp_path)
    with pytest.raises(ValueError, match="km2"):
        pick.check_import({"name": "eifel", "bounds": [6.0, 49.0, 7.0, 50.0], "region": REGION}, tmp_path)


def test_an_area_outside_the_region_is_refused(tmp_path, region_header):
    _download(tmp_path)
    with pytest.raises(ValueError, match="not inside the region"):
        pick.check_import({"name": "koblenz", "bounds": [3.0, 51.0, 3.1, 51.05], "region": REGION}, tmp_path)


def test_downloaded_regions_are_listed_with_their_extent(tmp_path, region_header):
    _download(tmp_path)
    _download(tmp_path, "europe/germany/saarland")
    listed = pick.cached_regions(tmp_path)
    assert [r["region"] for r in listed] == [REGION, "europe/germany/saarland"]
    assert listed[0]["bounds"] == REGION_BOX
    assert listed[0]["size"] == 3


def test_a_region_whose_header_cannot_be_read_is_still_listed(tmp_path, monkeypatch):
    def unreadable(file):
        raise ValueError("no osmium")
    monkeypatch.setattr(pick, "header_bounds", unreadable)
    _download(tmp_path)
    assert pick.cached_regions(tmp_path)[0]["bounds"] is None


def test_the_geofabrik_index_is_read_from_the_cache(tmp_path):
    cache = tmp_path / "index.json"
    cache.write_text(json.dumps({"features": [
        {"properties": {"id": "rheinland-pfalz", "name": "Rheinland-Pfalz", "urls": {"pbf":
            "https://download.geofabrik.de/europe/germany/rheinland-pfalz/rheinland-pfalz-latest.osm.pbf"}}},
        {"properties": {"id": "germany", "name": "Germany", "urls": {"pbf":
            "https://download.geofabrik.de/europe/germany-latest.osm.pbf"}}},
        {"properties": {"id": "no-file", "name": "No file", "urls": {}}},
    ]}))
    assert pick.geofabrik_regions(cache) == [
        {"id": "europe/germany", "name": "Germany"},
        {"id": REGION, "name": "Rheinland-Pfalz"}]


def _wait(job):
    for _ in range(200):
        if not job.running:
            return
        time.sleep(0.05)
    raise AssertionError("the import did not finish")


@pytest.fixture
def fake_importer(tmp_path):
    script = tmp_path / "importer.py"
    script.write_text(FAKE_IMPORTER)
    return script


def test_import_runs_the_importer_with_the_box(tmp_path, fake_importer):
    picker = pick.Picker(tmp_path, fake_importer)
    job = picker.start_import({"name": "koblenz", "bounds": BOX})
    _wait(job)
    assert job.returncode == 0
    assert job.lines == ["importing koblenz --bbox 7.56 50.34 7.6 50.36"]


def test_a_failed_import_removes_its_folder_and_stale_cache(tmp_path, fake_importer):
    picker = pick.Picker(tmp_path, fake_importer)
    (tmp_path / ".cache").mkdir()
    (tmp_path / ".cache" / "bad.osm").write_text("stale")
    (tmp_path / "bad").mkdir()
    job = picker.start_import({"name": "bad", "bounds": BOX})
    assert not (tmp_path / ".cache" / "bad.osm").exists()
    _wait(job)
    assert job.returncode == 3
    # The folder existed before the import, so it is not ours to delete.
    assert (tmp_path / "bad").exists()


def test_a_failed_import_deletes_the_folder_it_created(tmp_path):
    script = tmp_path / "importer.py"
    script.write_text(
        "import sys, pathlib\n"
        f"pathlib.Path({str(tmp_path / 'bad2')!r}).mkdir()\n"
        "sys.exit(1)\n")
    picker = pick.Picker(tmp_path, script)
    job = picker.start_import({"name": "bad2", "bounds": BOX})
    _wait(job)
    assert job.returncode == 1
    assert not (tmp_path / "bad2").exists()


def test_a_region_import_tells_the_importer_which_file_to_cut(tmp_path, fake_importer, region_header):
    _download(tmp_path)
    picker = pick.Picker(tmp_path, fake_importer)
    job = picker.start_import({"name": "eifel", "bounds": EIFEL, "region": REGION})
    _wait(job)
    assert job.lines == [f"importing eifel --region {REGION} --bbox 6.9 50.33 6.96 50.37"]


def test_a_download_job_only_downloads(tmp_path, fake_importer):
    picker = pick.Picker(tmp_path, fake_importer)
    job = picker.start_download({"region": f"https://download.geofabrik.de/{REGION}-latest.osm.pbf", "refresh": True})
    _wait(job)
    assert job.kind == "download"
    assert job.lines == [f"importing --region {REGION} --download-only --refresh"]


@pytest.mark.parametrize("payload", [None, {}, {"region": 3}, {"region": "../../etc"}])
def test_a_download_needs_a_real_region(tmp_path, fake_importer, payload):
    with pytest.raises(ValueError):
        pick.Picker(tmp_path, fake_importer).start_download(payload)


def test_only_one_import_runs_at_a_time(tmp_path):
    script = tmp_path / "importer.py"
    script.write_text("import time\ntime.sleep(1)\n")
    picker = pick.Picker(tmp_path, script)
    job = picker.start_import({"name": "one", "bounds": BOX})
    with pytest.raises(ValueError, match="still being imported"):
        picker.start_import({"name": "two", "bounds": BOX})
    _wait(job)
    picker.start_import({"name": "two", "bounds": BOX})


@pytest.fixture
def server(tmp_path, fake_importer):
    picker = pick.Picker(tmp_path, fake_importer)
    port_holder = [0]
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), pick.make_handler(picker, port_holder))
    port_holder[0] = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{port_holder[0]}", picker
    httpd.shutdown()
    httpd.server_close()


def _request(url, body=None, headers=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, headers=headers or (
        {"Content-Type": "application/json"} if body is not None else {}))
    try:
        with urllib.request.urlopen(request) as response:
            return response.status, json.loads(response.read())
    except urllib.error.HTTPError as err:
        return err.code, json.loads(err.read())


def test_the_page_is_served(server):
    base, _ = server
    with urllib.request.urlopen(base + "/") as response:
        assert b"Pick a location" in response.read()


def test_parse_endpoint(server):
    base, _ = server
    status, body = _request(base + "/api/parse", {"text": "7.6,50.4,7.7,50.5"})
    assert (status, body) == (200, {"bounds": [7.6, 50.4, 7.7, 50.5]})
    status, body = _request(base + "/api/parse", {"text": "nope"})
    assert status == 400 and "error" in body


def test_import_endpoint_reports_the_job(server):
    base, picker = server
    status, body = _request(base + "/api/import", {"name": "koblenz", "bounds": BOX})
    assert status == 200 and body["name"] == "koblenz"
    _wait(picker.job)
    status, body = _request(base + "/api/job?since=0")
    assert status == 200
    assert body["returncode"] == 0 and not body["running"]
    assert body["lines"] == ["importing koblenz --bbox 7.56 50.34 7.6 50.36"]
    status, body = _request(base + "/api/job?since=1")
    assert body["lines"] == []


def test_regions_endpoint_and_state(server, monkeypatch):
    base, _ = server
    monkeypatch.setattr(pick, "geofabrik_regions", lambda: [{"id": REGION, "name": "Rheinland-Pfalz"}])
    assert _request(base + "/api/regions") == (200, [{"id": REGION, "name": "Rheinland-Pfalz"}])
    _, state = _request(base + "/api/state")
    assert state["regions"] == []
    assert state["limits"]["region_max_km2"] == 100


def test_download_endpoint(server):
    base, picker = server
    status, body = _request(base + "/api/download", {"region": REGION})
    assert status == 200 and body["kind"] == "download" and body["name"] == REGION
    _wait(picker.job)
    status, body = _request(base + "/api/download", {"region": "nope nope"})
    assert status == 400


def test_import_endpoint_rejects_a_bad_request(server):
    base, _ = server
    status, body = _request(base + "/api/import", {"name": "../x", "bounds": BOX})
    assert status == 400 and "name" in body["error"]


def test_posts_need_a_json_content_type(server):
    # A cross-site form can send text/plain without a CORS preflight.
    base, picker = server
    status, _ = _request(base + "/api/import", {"name": "koblenz", "bounds": BOX},
                         headers={"Content-Type": "text/plain"})
    assert status == 400
    assert picker.job is None


def test_a_foreign_host_header_is_refused(server):
    base, _ = server
    status, _ = _request(base + "/api/state", headers={"Host": "evil.example"})
    assert status == 403


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
