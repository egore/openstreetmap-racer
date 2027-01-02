#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = ["pytest"]
# ///
"""Unit tests for the Overpass query of tools/import_location.py.

Run with:  uv run tools/test_import_location.py
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
_SPEC = importlib.util.spec_from_file_location(
    "import_location", Path(__file__).with_name("import_location.py")
)
importer = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(importer)


def test_query_bbox_is_south_west_north_east():
    # Overpass wants lat first; the importer's bounds are lon first.
    query = importer.overpass_query((7.6, 50.4, 7.7, 50.5))
    assert "[bbox:50.4,7.6,50.5,7.7]" in query


def test_query_does_not_pull_in_relation_members():
    # Recursing down from relations would fetch whole boundaries and routes.
    query = importer.overpass_query((7.6, 50.4, 7.7, 50.5))
    assert "(.n;.w;.r;node(w.w););out meta;" in query


def test_query_keeps_negative_coordinates():
    assert "[bbox:46.77,-92.12,46.8,-92.09]" in importer.overpass_query((-92.12, 46.77, -92.09, 46.8))


@pytest.mark.parametrize("text", [
    "europe/germany/rheinland-pfalz",
    "/europe/germany/rheinland-pfalz/",
    "europe/germany/rheinland-pfalz-latest.osm.pbf",
    "https://download.geofabrik.de/europe/germany/rheinland-pfalz-latest.osm.pbf",
    "https://download.geofabrik.de/europe/germany/rheinland-pfalz.html",
    "https://download.geofabrik.de/europe/germany/rheinland-pfalz/rheinland-pfalz-latest.osm.pbf",
    "europe/germany/rheinland-pfalz/rheinland-pfalz",
    "  europe/germany/rheinland-pfalz  "])
def test_region_path_accepts_what_geofabrik_shows(text):
    assert importer.region_path(text) == "europe/germany/rheinland-pfalz"


@pytest.mark.parametrize("text", [
    "", "../etc/passwd", "europe//germany", "Europe/Germany", "europe/germany/../x",
    "https://example.org/europe/germany-latest.osm.pbf", "europe/germany pbf", "-x"])
def test_region_path_rejects_anything_else(text):
    with pytest.raises(ValueError):
        importer.region_path(text)


def test_the_folder_of_a_region_is_not_part_of_its_path():
    assert importer.region_path("africa/africa") == "africa"
    assert importer.region_path("https://download.geofabrik.de/africa/algeria/algeria-latest.osm.pbf") == "africa/algeria"


def test_a_region_is_kept_in_one_flat_file_in_the_cache():
    assert importer.region_file("europe/germany/rheinland-pfalz") == (
        importer.REGIONS / "europe__germany__rheinland-pfalz-latest.osm.pbf")


def test_a_small_area_keeps_the_heightmap_width_it_always_had():
    assert importer.dem_width((7.6, 50.4, 7.65, 50.43)) == 512


def test_a_wide_area_gets_a_pixel_per_ten_metres():
    width = importer.dem_width((7.0, 50.4, 7.3, 50.5))
    assert width == pytest.approx(0.3 * 111132 * 0.6334 / 10, rel=0.01)


def test_the_heightmap_width_is_capped():
    assert importer.dem_width((0.0, 50.0, 2.0, 50.1)) == 3072


def test_area_km2():
    assert importer.area_km2((0.0, -0.01, 0.02, 0.01)) == pytest.approx(0.02 * 0.02 * 111.32 ** 2, rel=1e-3)


@pytest.mark.parametrize("args", [
    ["x", "--bbox", "7.6", "50.4", "7.7", "50.5", "--tiles"],     # Overpass cannot be tiled
    ["--download-only"],                                           # nothing to download
    ["x", "--bbox", "7.6", "50.4", "7.7", "50.5", "--region", "europe/germany", "--pbf", "a.pbf"],
    ["Bad Name", "--bbox", "7.6", "50.4", "7.7", "50.5"],
    ["--bbox", "7.6", "50.4", "7.7", "50.5"],                      # no name
    ["x"],                                                         # no area
    ["x", "--bbox", "7.6", "50.4", "7.7", "50.5", "--pbf", "/nonexistent.osm.pbf"],
])
def test_bad_command_lines_are_refused_before_any_work(args):
    with pytest.raises(SystemExit) as exit_info:
        importer.main(args)
    assert exit_info.value.code == 2


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
