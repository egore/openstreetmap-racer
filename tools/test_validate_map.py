#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = ["pytest", "numpy", "pillow"]
# ///
"""Unit tests for the bridge checks of tools/validate_map.py.

Run with:  uv run tools/test_validate_map.py
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

_SPEC = importlib.util.spec_from_file_location(
    "validate_map", Path(__file__).with_name("validate_map.py")
)
validate = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(validate)


class ValleyDem:
    """Stands in for validate_map.Dem: a 20 m deep valley for lon in (0.001,
    0.003), the extract ending at lon 0.004."""

    def inside(self, lat: float, lon: float) -> bool:
        return 0.0 <= lon <= 0.004

    def height(self, lat: float, lon: float) -> float:
        return 0.0 if 0.001 < lon < 0.003 else 20.0


NODES = {
    "a": (0.0, 0.0), "b": (0.0, 0.001), "c": (0.0, 0.002), "d": (0.0, 0.003),
    "e": (0.0, 0.0035), "edge": (0.0, 0.0045), "side": (0.0005, 0.002),
}


def _kinds(roads: list) -> list[str]:
    return [kind for _sev, kind, _detail in validate.check_bridges(roads, NODES, ValleyDem())]


def test_a_connected_bridge_is_fine() -> None:
    roads = [
        ("1", {"highway": "primary"}, ["a", "b"]),
        ("2", {"highway": "primary", "bridge": "yes"}, ["b", "d"]),
        ("3", {"highway": "primary"}, ["d", "e"]),
    ]
    assert _kinds(roads) == []


def test_a_bridge_end_joined_to_nothing_is_a_gap() -> None:
    roads = [
        ("1", {"highway": "primary"}, ["a", "b"]),
        ("2", {"highway": "primary", "bridge": "yes"}, ["b", "d"]),
    ]
    assert _kinds(roads) == ["bridge-gap"]


def test_a_bridge_end_on_another_roads_middle_is_joined() -> None:
    roads = [
        ("1", {"highway": "primary"}, ["a", "b"]),
        ("2", {"highway": "primary", "bridge": "yes"}, ["b", "c"]),
        ("3", {"highway": "primary"}, ["side", "c", "e"]),
    ]
    assert _kinds(roads) == []


def test_a_bridge_cut_off_by_the_extract_is_no_gap() -> None:
    roads = [
        ("1", {"highway": "primary"}, ["a", "b"]),
        ("2", {"highway": "primary", "bridge": "yes"}, ["b", "edge"]),
    ]
    assert _kinds(roads) == []


def test_an_untagged_road_between_bridge_ends_over_a_valley() -> None:
    roads = [
        ("1", {"highway": "primary", "bridge": "yes"}, ["a", "b"]),
        ("2", {"highway": "primary"}, ["b", "c", "d"]),
        ("3", {"highway": "primary", "bridge": "yes"}, ["d", "e"]),
        ("4", {"highway": "primary"}, ["e", "side"]),
        ("5", {"highway": "primary"}, ["side", "a"]),
    ]
    assert _kinds(roads) == ["missing-bridge"]


def test_a_layered_road_over_a_valley_without_bridge_tag() -> None:
    roads = [("1", {"highway": "primary", "layer": "1"}, ["a", "c", "e"])]
    assert _kinds(roads) == ["elevated-unbridged"]


def test_a_road_through_the_valley_is_fine() -> None:
    # Ends down in the valley: it follows the terrain, nothing to span.
    roads = [("1", {"highway": "primary", "layer": "1"}, ["c", "side"])]
    assert _kinds(roads) == []


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
