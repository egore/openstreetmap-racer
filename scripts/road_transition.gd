class_name RoadTransition
extends RefCounted

const RoadProfileScript := preload("res://scripts/road_profile.gd")
const RoadLaneSpecScript := preload("res://scripts/road_lane_spec.gd")

## How one end of a road way blends into the way that continues it.
##
## OSM splits a street into separate ways wherever its tags change: a lane is
## added, the carriageway widens, the pavement stops. Two ribbons of different
## width that meet end to end leave a square step in the kerb — a 90° corner that
## no real street has. Real roads change over a taper: a few tens of metres in
## which the edge flares out along an S-curve, with the new lane opening up from
## the side it is added on.
##
## ── Who draws the taper ──────────────────────────────────────────────────────
## The WIDER of the two ways. It starts at the shared node exactly as wide as its
## narrower neighbour, so the neighbour needs to know nothing and the two ribbons
## meet edge to edge, and it reaches its own width a taper-length further on.
## Every way works this out from its own end, so tiles that share the way agree
## without exchanging anything (see RoadNetworkContext.links).
##
## ── Which side the lane is added on ──────────────────────────────────────────
## From the directional lane counts (see RoadLaneSpec). A gain in the forward
## lanes opens on the side forward traffic keeps to — the right in right-hand
## traffic, the left in left-hand — and a gain in the backward lanes on the other.
## That is all OSM says: `lanes:forward` / `lanes:backward` are the only tags that
## place a lane on a side, and the lane-by-lane tags (turn:lanes, change:lanes)
## describe what a lane may DO, not where it sits.
##
## The same end also records which pavements stop at the shared node, so the
## kerb can ramp down to nothing instead of ending in a blunt block.
##
## Left and right are relative to the way's own direction, as everywhere in the
## ribbon builder. Everything here is pure: tags in, numbers out.

## The narrower road must be at least this much narrower before a taper is drawn;
## a few decimetres of difference is mapping noise, not a lane.
const MIN_WIDTH_DELTA := 1.0
## Taper length per metre of width gained, and its bounds. A whole lane (3.5 m)
## takes about 42 m, which a driver can follow without a visible kink.
const TAPER_PER_METRE := 12.0
const MIN_TAPER := 12.0
const MAX_TAPER := 45.0
## A taper that the way is too short to fit is dropped rather than squeezed.
const MIN_USEFUL_LENGTH := 6.0
## Length over which a pavement ramps down to nothing.
const SIDEWALK_DROP := 6.0
## Spacing of the ribbon stations laid through a transition, so the curve is
## drawn as a curve and not as one long chord.
const STATION_STEP := 2.0

## Which end of the way this describes.
var at_start: bool = true
## Taper length in metres; 0 when the carriageway keeps its width.
var length: float = 0.0
## Carriageway width and lane layout of the narrower neighbour, which is what the
## ribbon looks like AT the shared node.
var narrow_width: float = 0.0
var narrow_lanes: int = 1
## Boundary index (counted from the left edge) of the neighbour's direction
## divider, or -1 when it has none.
var narrow_divider: int = -1
## Lanes this way has over its neighbour on each side.
var add_left: int = 0
var add_right: int = 0
## Pavements that stop at the shared node.
var sidewalk_drop_left: bool = false
var sidewalk_drop_right: bool = false
## Length over which they ramp down; 0 when none does.
var sidewalk_length: float = 0.0


## True when the carriageway flares.
func has_taper() -> bool:
	return length > 0.0


## True when a pavement ramps down.
func has_sidewalk_drop() -> bool:
	return sidewalk_length > 0.0


## How far from the end the ribbon needs stations laid for this transition.
func zone_length() -> float:
	return maxf(length, sidewalk_length)


## The 0..1 progress of the S-curve. Flat at both ends, so the road leaves its
## neighbour parallel to it and meets its own straight run without a kink. The
## asphalt shader evaluates the same smoothstep.
static func smooth(t: float) -> float:
	var c := clampf(t, 0.0, 1.0)
	return c * c * (3.0 - 2.0 * c)


## Carriageway half-width at `along` metres from the way's start.
static func half_width_at(
		body_half: float, along: float, road_length: float,
		start: RoadTransition, end: RoadTransition) -> float:
	var half := body_half
	if start != null and start.has_taper() and along < start.length:
		half = lerpf(start.narrow_width * 0.5, body_half, smooth(along / start.length))
	var to_end := road_length - along
	if end != null and end.has_taper() and to_end < end.length:
		half = lerpf(end.narrow_width * 0.5, body_half, smooth(to_end / end.length))
	return half


## How much of a pavement's full width is present at `along`: 1 along the road,
## ramping to 0 at an end where that side's pavement stops.
static func sidewalk_scale(
		on_left: bool, along: float, road_length: float,
		start: RoadTransition, end: RoadTransition) -> float:
	var scale := 1.0
	if start != null and start.has_sidewalk_drop() \
			and (start.sidewalk_drop_left if on_left else start.sidewalk_drop_right):
		scale = minf(scale, clampf(along / start.sidewalk_length, 0.0, 1.0))
	if end != null and end.has_sidewalk_drop() \
			and (end.sidewalk_drop_left if on_left else end.sidewalk_drop_right):
		scale = minf(scale, clampf((road_length - along) / end.sidewalk_length, 0.0, 1.0))
	return scale


## `points` with extra stations laid through the transition zones at either end.
##
## `along0` is the distance from the way's start to points[0]; `road_length` is
## the way's whole length. Stations are interpolated in plan and in height, so
## the terrain draping that follows treats them as ordinary vertices.
static func densify(
		points: PackedVector3Array, along0: float, road_length: float,
		start: RoadTransition, end: RoadTransition) -> PackedVector3Array:
	var zone_a := start.zone_length() if start != null else 0.0
	var zone_b := end.zone_length() if end != null else 0.0
	if points.size() < 2 or (zone_a <= 0.0 and zone_b <= 0.0):
		return points

	var raw: Array[float] = []
	var d_start := STATION_STEP
	while d_start < zone_a:
		raw.append(d_start)
		d_start += STATION_STEP
	if zone_a > 0.0:
		raw.append(zone_a)
	var d_end := STATION_STEP
	while d_end < zone_b:
		raw.append(road_length - d_end)
		d_end += STATION_STEP
	if zone_b > 0.0:
		raw.append(road_length - zone_b)
	raw.sort()
	var marks := PackedFloat32Array()
	for m: float in raw:
		if marks.is_empty() or m - marks[marks.size() - 1] > 0.05:
			marks.append(m)

	var out := PackedVector3Array()
	out.append(points[0])
	var travelled := along0
	for i: int in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg := Vector2(b.x - a.x, b.z - a.z).length()
		if seg > 0.0001:
			for m: float in marks:
				if m > travelled + 0.01 and m < travelled + seg - 0.01:
					out.append(a.lerp(b, (m - travelled) / seg))
		out.append(b)
		travelled += seg
	return out


## Every node where exactly two road ways meet end to end and nothing else
## touches: node id -> [[way, at_start], [way, at_start]].
##
## That is a road continuing into its next stretch, as opposed to an intersection
## (three or more arms, see RoadJunctionSolver). A way passing through the node
## also rules it out, as does a loop closing on itself.
static func find_links(ways: Array, is_road_fn: Callable) -> Dictionary:
	var ends: Dictionary = {}
	var through: Dictionary = {}
	for way: OSMParser.OSMWay in ways:
		var n := way.node_ids.size()
		if n < 2 or not is_road_fn.call(way):
			continue
		for i: int in range(1, n - 1):
			through[way.node_ids[i]] = true
		for at_start: bool in [true, false]:
			var nid: int = way.node_ids[0] if at_start else way.node_ids[n - 1]
			if not ends.has(nid):
				ends[nid] = []
			(ends[nid] as Array).append([way, at_start])

	var out: Dictionary = {}
	for nid: int in ends:
		var here: Array = ends[nid]
		if here.size() != 2 or through.has(nid):
			continue
		if (here[0][0] as OSMParser.OSMWay).id == (here[1][0] as OSMParser.OSMWay).id:
			continue
		out[nid] = here
	return out


## The transition at one end of `way`, or null when it simply carries on.
##
## `other` is the way continuing it from that node, `other_at_start` which of its
## ends meets there. `max_length` is the room the way has before something else
## (an intersection, its far end) needs the ground.
static func plan(
		way: OSMParser.OSMWay, at_start: bool,
		other: OSMParser.OSMWay, other_at_start: bool,
		region: RoadRegion, max_length: float) -> RoadTransition:
	var left_hand := region != null and region.drives_on_left()
	var mine := _layout(way, left_hand)
	var theirs := _layout(other, left_hand)
	# Two ways that both END at the node run against each other, so the
	# neighbour's left is this way's right.
	if at_start == other_at_start:
		theirs = _mirrored(theirs)

	var t := RoadTransition.new()
	t.at_start = at_start

	if mine["marked"] and theirs["marked"] \
			and float(mine["width"]) - float(theirs["width"]) >= MIN_WIDTH_DELTA:
		var length := clampf(
			(float(mine["width"]) - float(theirs["width"])) * TAPER_PER_METRE,
			MIN_TAPER, MAX_TAPER)
		length = minf(length, max_length)
		if length >= MIN_USEFUL_LENGTH:
			t.length = length
			t.narrow_width = theirs["width"]
			t.narrow_lanes = theirs["lanes"]
			t.narrow_divider = theirs["divider"]
			var more_forward := maxi(int(mine["fwd"]) - int(theirs["fwd"]), 0)
			var more_backward := maxi(int(mine["bwd"]) - int(theirs["bwd"]), 0)
			if left_hand:
				t.add_left = more_forward
				t.add_right = more_backward
			else:
				t.add_right = more_forward
				t.add_left = more_backward

	t.sidewalk_drop_left = bool(mine["left"]) and not bool(theirs["left"])
	t.sidewalk_drop_right = bool(mine["right"]) and not bool(theirs["right"])
	if t.sidewalk_drop_left or t.sidewalk_drop_right:
		t.sidewalk_length = minf(SIDEWALK_DROP, max_length)
		if t.sidewalk_length < MIN_USEFUL_LENGTH * 0.5:
			t.sidewalk_length = 0.0
			t.sidewalk_drop_left = false
			t.sidewalk_drop_right = false

	if not t.has_taper() and not t.has_sidewalk_drop():
		return null
	return t


static func _layout(way: OSMParser.OSMWay, left_hand: bool) -> Dictionary:
	var ht := RoadProfileScript.highway_type(way)
	var spec := RoadLaneSpecScript.from_tags(ht, way.tags)
	var sides := RoadProfileScript.sidewalk_sides(way.tags)
	return {
		"width": RoadProfileScript.width_for(way),
		"marked": spec.marked,
		"lanes": spec.lane_count,
		"fwd": spec.forward_lanes,
		"bwd": spec.backward_lanes,
		"divider": spec.divider_from_left(left_hand),
		"left": sides["left"],
		"right": sides["right"],
	}


## The same road seen from the opposite direction.
static func _mirrored(layout: Dictionary) -> Dictionary:
	var out := layout.duplicate()
	out["fwd"] = layout["bwd"]
	out["bwd"] = layout["fwd"]
	out["left"] = layout["right"]
	out["right"] = layout["left"]
	var two_way: bool = int(layout["fwd"]) > 0 and int(layout["bwd"]) > 0 \
		and int(layout["divider"]) >= 0
	if two_way:
		out["divider"] = int(layout["lanes"]) - int(layout["divider"])
	return out
