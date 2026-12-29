#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = [
#     "numpy",
#     "pillow",
# ]
# ///
"""Validate the imported OSM map against the baked DEM for road consistency.

Run from the project root:

    uv run tools/validate_map.py [--osm data/map.osm] [--dem data/map.dem.png]
                                 [--meta data/map.dem.json] [--top 25]

Checks every highway way:
  - nodes missing from the file / outside DEM bounds (height would clamp)
  - grade between consecutive nodes (steep = DEM spike or bridge/tunnel way)
  - "cut-through" segments: DEM height at segment midpoint vs linear
    interpolation of the endpoints. Large positive deviation means the
    terrain bulges above the road ribbon -> you drive under the map.
    Large negative means the road floats over a dip.
  - cross-slope: height difference 5 m either side of the road centerline
    (road draped on a hillside edge, one side buried)
  - duplicate consecutive nodes and very long segments

and the bridges among the drivable roads:
  - a bridge end that connects to no other road ("bridge-gap"): a gap in the
    network where the deck should meet its approach
  - a road without bridge=* whose two ends are bridge ends while the terrain
    drops well below them ("missing-bridge"): most likely a bridge piece that
    lost its tag, so it is laid on the terrain between two raised decks
  - a road with layer >= 1 but no bridge=* over terrain that drops well below
    its ends ("elevated-unbridged"): elevated in OSM, laid on the terrain here

Exit code 1 if any error-level issue is found.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path

import numpy as np
from PIL import Image

GRADE_WARN = 0.12       # 12% between nodes
GRADE_ERROR = 0.25
CUT_WARN_M = 1.0        # midpoint terrain above road ribbon
CUT_ERROR_M = 2.5
FLOAT_WARN_M = -1.5     # midpoint terrain below road ribbon
CROSS_WARN_M = 2.0      # height diff across 10 m span
LONG_SEGMENT_M = 80.0
BRIDGE_DROP_M = 8.0     # terrain this far below a road's ends: it should span

DRIVABLE = {
    "motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link",
    "secondary", "secondary_link", "tertiary", "tertiary_link", "residential",
    "unclassified", "service", "living_street",
}


class Dem:
    """Bilinear DEM sampling, mirroring scripts/height_provider.gd."""

    def __init__(self, png_path: Path, meta_path: Path) -> None:
        meta = json.loads(Path(meta_path).read_text())
        self.min_lat, self.max_lat = meta["min_lat"], meta["max_lat"]
        self.min_lon, self.max_lon = meta["min_lon"], meta["max_lon"]
        self.min_elev, self.max_elev = meta["min_elev"], meta["max_elev"]
        img = Image.open(png_path)
        self.data = np.asarray(img, dtype=np.float64)
        self.h, self.w = self.data.shape[:2]
        print(f"DEM {self.w}x{self.h}, elev {self.min_elev:.1f}..{self.max_elev:.1f} m, "
              f"bounds lat {self.min_lat}..{self.max_lat} lon {self.min_lon}..{self.max_lon}")

    def inside(self, lat: float, lon: float) -> bool:
        return self.min_lat <= lat <= self.max_lat and self.min_lon <= lon <= self.max_lon

    def height(self, lat: float, lon: float) -> float:
        fx = (lon - self.min_lon) / (self.max_lon - self.min_lon) * (self.w - 1)
        fy = (self.max_lat - lat) / (self.max_lat - self.min_lat) * (self.h - 1)
        fx = min(max(fx, 0.0), self.w - 1)
        fy = min(max(fy, 0.0), self.h - 1)
        x0, y0 = int(math.floor(fx)), int(math.floor(fy))
        x1, y1 = min(x0 + 1, self.w - 1), min(y0 + 1, self.h - 1)
        x0, y0 = max(x0, 0), max(y0, 0)
        tx, ty = fx - x0, fy - y0
        v = (self.data[y0, x0] * (1 - tx) * (1 - ty) + self.data[y0, x1] * tx * (1 - ty)
             + self.data[y1, x0] * (1 - tx) * ty + self.data[y1, x1] * tx * ty)
        return self.min_elev + v / 65535.0 * (self.max_elev - self.min_elev)


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def is_bridge(tags: dict[str, str]) -> bool:
    return tags.get("bridge", "no") != "no"


def check_bridges(roads: list[tuple[str, dict[str, str], list[str]]],
                  nodes: dict[str, tuple[float, float]], dem: Dem) -> list[tuple[str, str, str]]:
    """Bridge checks over the drivable roads, as (severity, kind, detail).

    `roads` is (way id, tags, node refs) for every drivable highway way.
    """
    issues = []
    ends_of: dict[str, list[str]] = {}
    nodes_of: dict[str, set[str]] = {}
    for wid, _tags, refs in roads:
        for ref in refs:
            nodes_of.setdefault(ref, set()).add(wid)
        for ref in (refs[0], refs[-1]):
            ends_of.setdefault(ref, []).append(wid)
    bridge_ends = {refs[i] for _wid, tags, refs in roads if is_bridge(tags) for i in (0, -1)}

    for wid, tags, refs in roads:
        name = tags.get("name", f"way {wid}")
        if is_bridge(tags):
            for end, ref in (("start", refs[0]), ("end", refs[-1])):
                # An end at the edge of the extract is cut off, not a gap.
                if ref not in nodes or not dem.inside(*nodes[ref]):
                    continue
                if nodes_of.get(ref, set()) == {wid}:
                    lat, lon = nodes[ref]
                    issues.append(("warn", "bridge-gap",
                                   f"{name}: bridge {end} at {lat:.5f},{lon:.5f} connects to no road"))
            continue
        pts = [nodes[ref] for ref in refs if ref in nodes]
        if len(pts) < 2:
            continue
        heights = [dem.height(lat, lon) for lat, lon in pts]
        drop = min(heights[0], heights[-1]) - min(heights)
        if drop < BRIDGE_DROP_M:
            continue
        lat, lon = pts[len(pts) // 2]
        if refs[0] in bridge_ends and refs[-1] in bridge_ends:
            issues.append(("warn", "missing-bridge",
                           f"{name}: between two bridge ends but not a bridge; terrain "
                           f"{drop:.0f} m below its ends at {lat:.5f},{lon:.5f}"))
            continue
        try:
            layer = int(tags.get("layer", "0"))
        except ValueError:
            layer = 0
        if layer >= 1:
            issues.append(("warn", "elevated-unbridged",
                           f"{name}: layer={layer} without bridge=*; terrain {drop:.0f} m "
                           f"below its ends at {lat:.5f},{lon:.5f}"))
    return issues


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--osm", type=Path, default=Path("data/map.osm"))
    ap.add_argument("--dem", type=Path, default=Path("data/map.dem.png"))
    ap.add_argument("--meta", type=Path, default=Path("data/map.dem.json"))
    ap.add_argument("--top", type=int, default=25,
                    help="How many issues to list (default: 25).")
    args = ap.parse_args(argv)

    dem = Dem(args.dem, args.meta)
    root = ET.parse(args.osm).getroot()
    nodes = {n.get("id"): (float(n.get("lat")), float(n.get("lon")))
             for n in root.iter("node")}
    print(f"OSM: {len(nodes)} nodes")

    issues = []  # (severity, kind, detail)
    kinds = Counter()
    roads = segments = 0
    worst_cut = []
    drivable = []  # (way id, tags, node refs) for the bridge checks

    for way in root.iter("way"):
        tags = {t.get("k"): t.get("v") for t in way.iter("tag")}
        if "highway" not in tags:
            continue
        roads += 1
        name = tags.get("name", f"way {way.get('id')}")
        refs = [nd.get("ref") for nd in way.iter("nd")]
        if tags["highway"] in DRIVABLE and len(refs) >= 2:
            drivable.append((way.get("id"), tags, refs))
        pts = []
        for ref in refs:
            if ref not in nodes:
                issues.append(("error", "missing-node", f"{name}: node {ref} not in file"))
                kinds["missing-node"] += 1
                continue
            lat, lon = nodes[ref]
            if not dem.inside(lat, lon):
                issues.append(("warn", "outside-dem",
                               f"{name}: node {ref} at {lat:.5f},{lon:.5f} outside DEM"))
                kinds["outside-dem"] += 1
            pts.append((lat, lon, dem.height(lat, lon)))

        for (lat1, lon1, h1), (lat2, lon2, h2) in zip(pts, pts[1:]):
            segments += 1
            dist = haversine_m(lat1, lon1, lat2, lon2)
            if dist < 0.1:
                issues.append(("warn", "duplicate-node", f"{name}: duplicate node at {lat1:.5f},{lon1:.5f}"))
                kinds["duplicate-node"] += 1
                continue
            grade = abs(h2 - h1) / dist
            if grade > GRADE_ERROR:
                issues.append(("error", "grade", f"{name}: {grade:.0%} grade over {dist:.0f} m at {lat1:.5f},{lon1:.5f}"))
                kinds["grade"] += 1
            elif grade > GRADE_WARN:
                issues.append(("warn", "grade", f"{name}: {grade:.0%} grade over {dist:.0f} m at {lat1:.5f},{lon1:.5f}"))
                kinds["grade"] += 1
            if dist > LONG_SEGMENT_M:
                kinds["long-segment"] += 1
            # Midpoint cut-through / float check, sampled at quarters too.
            worst = 0.0
            for t in (0.25, 0.5, 0.75):
                mlat, mlon = lat1 + (lat2 - lat1) * t, lon1 + (lon2 - lon1) * t
                dev = dem.height(mlat, mlon) - (h1 + (h2 - h1) * t)
                if abs(dev) > abs(worst):
                    worst = dev
            if worst > CUT_WARN_M or worst < FLOAT_WARN_M:
                sev = "error" if worst > CUT_ERROR_M else "warn"
                kind = "cut-through" if worst > 0 else "floating"
                issues.append((sev, kind,
                               f"{name}: terrain {worst:+.1f} m vs road over {dist:.0f} m segment at {lat1:.5f},{lon1:.5f}"))
                kinds[kind] += 1
                worst_cut.append((abs(worst), name, worst, lat1, lon1))
            # Cross-slope at midpoint: 5 m perpendicular each side.
            mlat, mlon = (lat1 + lat2) / 2, (lon1 + lon2) / 2
            dlat, dlon = lat2 - lat1, lon2 - lon1
            norm = math.hypot(dlat, dlon) or 1.0
            plat, plon = -dlon / norm, dlat / norm
            off_lat = plat * 5.0 / 111320.0
            off_lon = plon * 5.0 / (111320.0 * math.cos(math.radians(mlat)))
            cross = abs(dem.height(mlat + off_lat, mlon + off_lon)
                        - dem.height(mlat - off_lat, mlon - off_lon))
            if cross > CROSS_WARN_M:
                kinds["cross-slope"] += 1
                issues.append(("warn", "cross-slope",
                               f"{name}: {cross:.1f} m across road at {mlat:.5f},{mlon:.5f}"))

    for issue in check_bridges(drivable, nodes, dem):
        issues.append(issue)
        kinds[issue[1]] += 1

    print(f"\nChecked {roads} roads, {segments} segments")
    print("Issue counts:", dict(kinds) or "none")
    errors = [i for i in issues if i[0] == "error"]
    print(f"Errors: {len(errors)}, warnings: {len(issues) - len(errors)}")
    for sev, kind, detail in sorted(issues, key=lambda i: i[0])[:args.top]:
        print(f"  [{sev}] {kind}: {detail}")
    if worst_cut:
        print("\nWorst cut-through/float spots (drive here to see it):")
        for _, name, dev, lat, lon in sorted(worst_cut, reverse=True)[:10]:
            print(f"  {name}: {dev:+.1f} m at {lat:.5f},{lon:.5f}  "
                  f"https://www.openstreetmap.org/#map=18/{lat:.5f}/{lon:.5f}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
