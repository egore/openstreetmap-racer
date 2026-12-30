class_name RoadElevation
extends RefCounted

const RoadProfileScript := preload("res://scripts/road_profile.gd")
const RoadCentrelineScript := preload("res://scripts/road_centreline.gd")
const BridgeProfileScript := preload("res://scripts/bridge_profile.gd")
const RoadJunctionSolverScript := preload("res://scripts/road_junction_solver.gd")

## Plans the vertical shape of every elevated road in a set of ways: which ones
## are bridges, how high each must ride to clear what it crosses, and which
## ground-level roads have to ramp up to meet a bridge that is higher than its
## approaches.
##
## Pure and deterministic, like RoadJunctionSolver, and for the same reason:
## every tile plans against the same halo of ways and so builds the same deck,
## whatever the tile boundary does to the way. The plan is a function of the ways,
## their nodes and the terrain only. Every input has a bounded reach (a ramp is at
## most MAX_RAMP long, a clearance ramps over at most ~85 m), which is what lets a
## tile plan a 650 m bridge from the part of the map it can see.
##
## ── What a plan is ───────────────────────────────────────────────────────────
## A BRIDGE plan carries a BridgeProfile: the absolute surface height along the
## way. Bridge ways that join end to end (a viaduct mapped as several ways) are
## planned as ONE run, or each would dip to the ground at every joint.
##
## An APPROACH plan belongs to a ground-level way that meets a raised bridge end.
## It is not a profile of its own: the road keeps following the terrain and rises
## only as far as the ramp from the bridge end requires.
##
## Only a bridge end that is a plain continuation of one other road can be raised.
## A junction stays on the ground because its cap is draped on the terrain. Only
## streets form junction caps, so a footpath joining a deck does not hold it down.
##
## ── Footbridges ──────────────────────────────────────────────────────────────
## A footbridge is climbed by steps and steep ramps, not at the 6 % a road is
## built to. Its deck may climb at WALK_MAX_GRADE, so a short footbridge over a
## street reaches the clearance instead of staying a metre above the road.
##
## ── Piers ────────────────────────────────────────────────────────────────────
## allows_pier() tells BridgeStructure where a pier may stand: not in a street or
## on a railway below the deck.
##
## ── Side paths ───────────────────────────────────────────────────────────────
## A bridge's sidewalks and cycle tracks are often mapped as footways of their
## own beside the carriageway, split wherever a stair or crossing path joins
## them. Planned on their own, each piece would be anchored at the ground at its
## ends, which can be an island or the river bank below, and so sag far below
## the road deck it is built onto. A footway, path or cycleway bridge that runs
## alongside a planned road deck (parallel, within SIDE_PATH_GAP of its edge)
## therefore takes the deck's height wherever it runs beside it. Road decks are
## planned first so their profiles exist when the side paths are.
##
## ── Skyways ──────────────────────────────────────────────────────────────────
## A covered footway bridge over a street (Minneapolis' skyways, mapped as
## bridge=covered or covered=yes) is a corridor between the upper floors of two
## buildings, not a ramp from the pavement. Anchored at the ground like any other
## bridge, its short span could hardly rise and would wall off the street below.
## Such a run is hung SKYWAY_HEIGHT above the ground for its whole length instead,
## with no ramps, and its plan is `overhead`: nothing underneath and no collider,
## so cars drive beneath it.

const KIND_BRIDGE := 0
const KIND_APPROACH := 1

## Spacing of the stations a bridge profile is solved at.
const STATION_STEP := 8.0

## Longest ramp laid onto an approach road. At the grade limit this is a rise of
## 9 m, more than any clearance asked for below.
const MAX_RAMP := 150.0

## A bridge end is only raised (and its approach ramped) when the deck needs to be
## at least this much higher than the ground there. Below that a ramp is more
## geometry than the bridge is worth.
const MIN_RAMP_LIFT := 0.75

## A bridge whose deck never rises this far above the ground is drawn flush with
## the terrain like any other road.
const MIN_LIFT := 0.15

## How far above what it crosses the deck should be, by what is crossed.
const CLEARANCE_DEFAULT := 1.0
const CLEARANCE_ROAD := 5.0
const CLEARANCE_PATH := 2.8
const CLEARANCE_RAIL := 5.5
const CLEARANCE_WATERWAY := 3.0

## Extra length each side of a crossing over which the clearance is kept.
const CROSSING_MARGIN := 2.0

## Flattest angle a crossing is taken at; a bridge running nearly parallel to
## what it crosses would otherwise ask for clearance over an enormous stretch.
const MIN_CROSSING_SIN := 0.25

const _RAIL_VALUES := {
	"rail": true, "light_rail": true, "subway": true, "tram": true,
	"narrow_gauge": true, "monorail": true, "funicular": true,
	"preserved": true, "disused": true, "miniature": true,
}
const _WATER_WIDTHS := {
	"river": 12.0, "canal": 8.0, "stream": 2.0, "ditch": 1.0, "drain": 1.0,
}
const _WATER_DEFAULT_WIDTH := 2.0
const _NAVIGABLE := {"river": true, "canal": true}

## Height of a skyway's floor above the street: one storey up, which clears any
## road (CLEARANCE_ROAD) with room to spare.
const SKYWAY_HEIGHT := 6.0

## A footway bridge is a side path of a road deck where it runs within this far
## (m) of the deck's edge...
const SIDE_PATH_GAP := 6.0
## ...within this angle of the deck's direction (cosine)...
const SIDE_PATH_PARALLEL := 0.9
## ...for at least this share of its length.
const SIDE_PATH_SHARE := 0.5

## Steepest a footbridge's deck climbs (rise / run): a flight of steps, ~35 deg.
const WALK_MAX_GRADE := 0.7

## Room (m) a pier keeps from the edge of a street or railway below.
const PIER_KERB_GAP := 1.0

## Ways a ramp may be walked across; a safety stop for degenerate data.
const _MAX_HOPS := 64

const _CLASS_ROAD := &"road"
const _CLASS_RAIL := &"rail"
const _CLASS_WATER := &"water"


## One way's vertical plan.
class Plan:
	var way_id: int = 0
	var kind: int = KIND_BRIDGE
	## Length of the way's own centreline, in metres.
	var length: float = 0.0
	## BRIDGE: the profile of the whole run this way belongs to, the distance at
	## which this way starts along it, and whether the way runs against the run.
	var profile: BridgeProfileScript = null
	var offset: float = 0.0
	var reversed: bool = false
	## APPROACH: absolute height of the ramp at the way's first / last point
	## (-INF where no ramp starts there).
	var start_ramp: float = -INF
	var end_ramp: float = -INF
	## BRIDGE: greatest height of the deck above the ground.
	var max_lift: float = 0.0
	## BRIDGE: a skyway hung between buildings; nothing below it, no collider.
	var overhead: bool = false

	## Surface height at distance `s` along the way. A bridge is independent of the
	## terrain below it; an approach road never sinks beneath `ground_y`.
	func height_at(s: float, ground_y: float) -> float:
		var d := clampf(s, 0.0, length)
		if kind == KIND_BRIDGE:
			return profile.height_at(offset + (length - d if reversed else d))
		var h := ground_y
		if start_ramp > -INF:
			h = maxf(h, start_ramp - BridgeProfileScript.MAX_GRADE * d)
		if end_ramp > -INF:
			h = maxf(h, end_ramp - BridgeProfileScript.MAX_GRADE * (length - d))
		return h

	## Distance the plan's deck is above the ground at `s`.
	func lift_at(s: float, ground_y: float) -> float:
		return maxf(0.0, height_at(s, ground_y) - ground_y)

	func is_bridge() -> bool:
		return kind == KIND_BRIDGE

	## Set the height of every point of a polyline that starts `start_along`
	## metres along the way. `ground_fn` is `func(x, z) -> float`; without it the
	## points' own heights are the ground. With `keep_ground_y` a point the plan
	## does not lift keeps the height it came with (so a caller whose points are
	## already on the ground is not made to re-sample it).
	func elevate(
			points: PackedVector3Array, start_along: float,
			ground_fn: Callable = Callable(), keep_ground_y: bool = false) -> PackedVector3Array:
		var out := points.duplicate()
		var s := start_along
		for i: int in range(out.size()):
			if i > 0:
				s += Vector2(out[i].x - out[i - 1].x, out[i].z - out[i - 1].z).length()
			var p := out[i]
			var ground := p.y
			if ground_fn.is_valid():
				ground = ground_fn.call(p.x, p.z)
			var h := height_at(s, ground)
			if keep_ground_y and kind == KIND_APPROACH and h - ground < 0.02:
				continue
			out[i] = Vector3(p.x, h, p.z)
		return out


## way_id -> Plan for every way that is raised, or ramps up to something raised.
var plans: Dictionary = {}
## Raised road decks planned so far, for side paths to follow: Array of
## { "pts": centreline, "along": its cumulative length, "half_width": float,
##   "profile": BridgeProfile }.
var _decks: Array = []
## Where no pier may stand: the streets and railways on the ground, as Array of
## { "pts": PackedVector2Array, "half_width": float, "min", "max" (Vector2) }.
var _keep_clear: Array = []
## Nodes where streets meet in a junction cap; only those pin a deck down.
var _cap_nodes: Dictionary = {}
## node id -> absolute surface height, for the nodes of elevated ways (so things
## mapped at a node, such as a street lamp on a bridge, can be put on the deck).
var node_heights: Dictionary = {}


func is_empty() -> bool:
	return plans.is_empty()


func plan_for(way_id: int) -> Plan:
	return plans.get(way_id, null)


## Plan the elevated roads among `ways` (roads, railways and waterways; anything
## else is ignored). `nodes` is id -> OSMNode, `ground_fn` is `func(x, z) -> float`
## giving the terrain surface (invalid: the nodes' own heights are the ground),
## and `pinned` the junction nodes the road centreline keeps sharp.
static func plan(
		ways: Array, nodes: Dictionary, ground_fn: Callable = Callable(),
		pinned: Dictionary = {}) -> RoadElevation:
	var out := RoadElevation.new()
	var bridge_ids := {}
	for way: OSMParser.OSMWay in ways:
		if _is_bridge_candidate(way, nodes):
			bridge_ids[way.id] = true
	if bridge_ids.is_empty():
		return out

	var by_class := _index_by_class(ways, nodes)
	var crossers := _collect_crossers(ways, nodes)
	out._cap_nodes = RoadJunctionSolverScript.find_junction_nodes(
		ways, nodes, func(w: OSMParser.OSMWay) -> bool: return RoadProfileScript.is_drivable(w))
	out._keep_clear = _keep_clear_zones(crossers)
	var visited := {}
	var runs: Array = []
	var walk_runs: Array = []
	for way: OSMParser.OSMWay in ways:
		if not bridge_ids.has(way.id) or visited.has(way.id):
			continue
		var run := _build_run(way, by_class, bridge_ids, visited)
		if _is_walk_run(run):
			walk_runs.append(run)
		else:
			runs.append(run)
	# Road decks first: side paths take their height from them.
	for run: Array in runs + walk_runs:
		out._plan_run(run, by_class, crossers, nodes, ground_fn, pinned)
	return out


# ─── Classification ──────────────────────────────────────────────────────────

static func _class_of(way: OSMParser.OSMWay) -> StringName:
	if way.tags.has("highway"):
		return _CLASS_ROAD if RoadProfileScript.is_road(way) else &""
	if _RAIL_VALUES.has(String(way.tags.get("railway", ""))):
		return _CLASS_RAIL
	if way.tags.has("waterway"):
		return _CLASS_WATER
	return &""


static func _underground(way: OSMParser.OSMWay) -> bool:
	if RoadProfileScript.is_tunnel(way):
		return true
	return way.tags.has("culvert") or String(way.tags.get("tunnel", "")) != ""


## A covered bridge for people on foot (or bikes): a skyway candidate. Whether it
## is hung overhead also depends on it crossing a street (see _plan_run).
static func _is_covered_walkway(way: OSMParser.OSMWay) -> bool:
	var covered := String(way.tags.get("bridge", "")) == "covered" \
		or String(way.tags.get("covered", "no")) not in ["no", ""]
	return covered and not RoadProfileScript.is_drivable(way)


## True when every way of a run is a road nobody drives on (footway, path,
## cycleway, steps, ...).
static func _is_walk_run(run: Array) -> bool:
	for seg: Dictionary in run:
		var way: OSMParser.OSMWay = seg["way"]
		if _class_of(way) != _CLASS_ROAD or RoadProfileScript.is_drivable(way):
			return false
	return true


static func _is_bridge_candidate(way: OSMParser.OSMWay, nodes: Dictionary) -> bool:
	if _class_of(way) == &"" or not RoadProfileScript.is_bridge(way):
		return false
	if _underground(way) or way.node_ids.size() < 2:
		return false
	return nodes.has(way.node_ids[0]) and nodes.has(way.node_ids[way.node_ids.size() - 1])


## Per class: { "ways": id -> way, "arms": node id -> { "deg": int, "ends": [way ids] } }.
##
## `deg` counts the arms leaving a node as RoadJunctionSolver does (a way's end is
## one, a way passing through is two) and `ends` lists the ways that finish there,
## which is what tells a plain continuation (two ways ending) from a junction.
static func _index_by_class(ways: Array, nodes: Dictionary) -> Dictionary:
	var out := {}
	for cls: StringName in [_CLASS_ROAD, _CLASS_RAIL, _CLASS_WATER]:
		out[cls] = {"ways": {}, "arms": {}}
	for way: OSMParser.OSMWay in ways:
		var cls := _class_of(way)
		if cls == &"" or _underground(way) or way.node_ids.size() < 2:
			continue
		var entry: Dictionary = out[cls]
		(entry["ways"] as Dictionary)[way.id] = way
		var arms: Dictionary = entry["arms"]
		var last := way.node_ids.size() - 1
		for i: int in range(way.node_ids.size()):
			var nid: int = way.node_ids[i]
			if not nodes.has(nid):
				continue
			if not arms.has(nid):
				arms[nid] = {"deg": 0, "ends": []}
			var info: Dictionary = arms[nid]
			if i == 0 or i == last:
				info["deg"] = int(info["deg"]) + 1
				(info["ends"] as Array).append(way.id)
			else:
				info["deg"] = int(info["deg"]) + 2
	return out


## The way that carries on from `way_id` at `node_id`, or -1 when the node is a
## junction, a dead end or anything but two ways simply meeting end to end.
static func _continuation(arms: Dictionary, node_id: int, way_id: int) -> int:
	var info: Variant = arms.get(node_id, null)
	if info == null or int(info["deg"]) != 2:
		return -1
	var ends: Array = info["ends"]
	if ends.size() != 2:
		return -1
	var other: int = ends[1] if ends[0] == way_id else ends[0]
	return -1 if other == way_id else other


# ─── Runs ────────────────────────────────────────────────────────────────────

## A chain of bridge ways joined end to end: Array of { "way", "reversed" }.
static func _build_run(
		seed_way: OSMParser.OSMWay, by_class: Dictionary, bridge_ids: Dictionary,
		visited: Dictionary) -> Array:
	var cls := _class_of(seed_way)
	var entry: Dictionary = by_class[cls]
	var ways_by_id: Dictionary = entry["ways"]
	var arms: Dictionary = entry["arms"]
	var segs: Array = [{"way": seed_way, "reversed": false}]
	visited[seed_way.id] = true

	# Forward from the run's tail.
	while true:
		var tail: Dictionary = segs[segs.size() - 1]
		var node := _tail_node(tail)
		var next_id := _continuation(arms, node, (tail["way"] as OSMParser.OSMWay).id)
		if next_id < 0 or visited.has(next_id) or not bridge_ids.has(next_id):
			break
		var next_way: OSMParser.OSMWay = ways_by_id[next_id]
		visited[next_id] = true
		segs.append({"way": next_way, "reversed": next_way.node_ids[0] != node})

	# Backward from the run's head.
	while true:
		var head: Dictionary = segs[0]
		var node := _head_node(head)
		var prev_id := _continuation(arms, node, (head["way"] as OSMParser.OSMWay).id)
		if prev_id < 0 or visited.has(prev_id) or not bridge_ids.has(prev_id):
			break
		var prev_way: OSMParser.OSMWay = ways_by_id[prev_id]
		visited[prev_id] = true
		# The previous way must END at `node` to precede the head.
		segs.push_front({"way": prev_way, "reversed": prev_way.node_ids[prev_way.node_ids.size() - 1] != node})
	return segs


static func _head_node(seg: Dictionary) -> int:
	var way: OSMParser.OSMWay = seg["way"]
	return way.node_ids[way.node_ids.size() - 1] if seg["reversed"] else way.node_ids[0]


static func _tail_node(seg: Dictionary) -> int:
	var way: OSMParser.OSMWay = seg["way"]
	return way.node_ids[0] if seg["reversed"] else way.node_ids[way.node_ids.size() - 1]


# ─── Crossings ───────────────────────────────────────────────────────────────

## Everything a bridge may have to clear, as an Array of
## { "way", "pts" (Vector2 in XZ), "min", "max" (bounds), "width", "clearance",
##   "layer", "water" }.
static func _collect_crossers(ways: Array, nodes: Dictionary) -> Array:
	var out: Array = []
	for way: OSMParser.OSMWay in ways:
		var cls := _class_of(way)
		if cls == &"" or _underground(way) or way.node_ids.size() < 2:
			continue
		var pts := PackedVector2Array()
		for nid: int in way.node_ids:
			if nodes.has(nid):
				var p: Vector3 = nodes[nid].local_pos
				pts.append(Vector2(p.x, p.z))
		if pts.size() < 2:
			continue
		var lo := pts[0]
		var hi := pts[0]
		for p: Vector2 in pts:
			lo = lo.min(p)
			hi = hi.max(p)
		var width := 0.0
		var clearance := CLEARANCE_DEFAULT
		match cls:
			_CLASS_ROAD:
				width = RoadProfileScript.width_for(way) + 1.0
				clearance = CLEARANCE_ROAD if RoadProfileScript.is_paved(
					RoadProfileScript.highway_type(way)) else CLEARANCE_PATH
			_CLASS_RAIL:
				width = 4.0
				clearance = CLEARANCE_RAIL
			_CLASS_WATER:
				var kind := String(way.tags.get("waterway", ""))
				width = _WATER_WIDTHS.get(kind, _WATER_DEFAULT_WIDTH)
				var explicit := String(way.tags.get("width", "")).to_float()
				if explicit > 0.0:
					width = explicit
				clearance = CLEARANCE_WATERWAY if _NAVIGABLE.has(kind) else CLEARANCE_DEFAULT
		out.append({
			"way": way, "pts": pts, "min": lo, "max": hi, "width": width,
			"clearance": clearance, "layer": RoadProfileScript.layer_of(way),
			"water": cls == _CLASS_WATER, "bridge": RoadProfileScript.is_bridge(way),
		})
	return out


## The crossers a pier must keep out of: streets and railways on the ground.
static func _keep_clear_zones(crossers: Array) -> Array:
	var out: Array = []
	for c: Dictionary in crossers:
		var way: OSMParser.OSMWay = c["way"]
		if c["water"] or c["bridge"]:
			continue
		if _class_of(way) == _CLASS_ROAD and not RoadProfileScript.is_drivable(way):
			continue
		var half := float(c["width"]) * 0.5 + PIER_KERB_GAP
		out.append({
			"pts": c["pts"], "half_width": half,
			"min": (c["min"] as Vector2) - Vector2(half, half),
			"max": (c["max"] as Vector2) + Vector2(half, half)})
	return out


## True when a pier of footprint radius `radius` (m) may stand at `xz`: clear of
## every street and railway on the ground.
func allows_pier(xz: Vector2, radius: float) -> bool:
	for zone: Dictionary in _keep_clear:
		var lo: Vector2 = zone["min"]
		var hi: Vector2 = zone["max"]
		if xz.x < lo.x - radius or xz.y < lo.y - radius or xz.x > hi.x + radius or xz.y > hi.y + radius:
			continue
		var pts: PackedVector2Array = zone["pts"]
		var reach := float(zone["half_width"]) + radius
		for i: int in range(pts.size() - 1):
			var nearest := Geometry2D.get_closest_point_to_segment(xz, pts[i], pts[i + 1])
			if nearest.distance_to(xz) < reach:
				return false
	return true


## Fold every crossing of the run's centreline into `clearance` (per station).
static func _apply_crossings(
		run_pts: PackedVector3Array, run_along: PackedFloat32Array,
		stations: PackedFloat32Array, clearance: PackedFloat32Array,
		crossers: Array, run_ids: Dictionary, run_node_ids: Dictionary,
		bridge_layer: int) -> void:
	var lo := Vector2(run_pts[0].x, run_pts[0].z)
	var hi := lo
	for p: Vector3 in run_pts:
		lo = lo.min(Vector2(p.x, p.z))
		hi = hi.max(Vector2(p.x, p.z))

	for c: Dictionary in crossers:
		var cway: OSMParser.OSMWay = c["way"]
		if run_ids.has(cway.id):
			continue
		var cmin: Vector2 = c["min"]
		var cmax: Vector2 = c["max"]
		if cmax.x < lo.x or cmin.x > hi.x or cmax.y < lo.y or cmin.y > hi.y:
			continue
		# A way that shares a node with the bridge is joined to it, not under it.
		var joined := false
		for nid: int in cway.node_ids:
			if run_node_ids.has(nid):
				joined = true
				break
		if joined:
			continue
		# Water passes under any bridge; roads and rails only when they are lower.
		if not c["water"] and int(c["layer"]) >= bridge_layer:
			continue

		var cpts: PackedVector2Array = c["pts"]
		for i: int in range(run_pts.size() - 1):
			var a := Vector2(run_pts[i].x, run_pts[i].z)
			var b := Vector2(run_pts[i + 1].x, run_pts[i + 1].z)
			var seg_dir := b - a
			var seg_len := seg_dir.length()
			if seg_len < 0.001:
				continue
			for k: int in range(cpts.size() - 1):
				var hit: Variant = Geometry2D.segment_intersects_segment(a, b, cpts[k], cpts[k + 1])
				if hit == null:
					continue
				var cross_dir := (cpts[k + 1] - cpts[k]).normalized()
				var sin_angle := maxf(absf(seg_dir.normalized().cross(cross_dir)), MIN_CROSSING_SIN)
				var at := run_along[i] + a.distance_to(hit as Vector2)
				var reach := (float(c["width"]) * 0.5 + CROSSING_MARGIN) / sin_angle + STATION_STEP * 0.5
				var need: float = c["clearance"]
				for j: int in range(stations.size()):
					if absf(stations[j] - at) <= reach:
						clearance[j] = maxf(clearance[j], need)


# ─── Planning one run ────────────────────────────────────────────────────────

func _plan_run(
		run: Array, by_class: Dictionary, crossers: Array, nodes: Dictionary,
		ground_fn: Callable, pinned: Dictionary) -> void:
	var cls := _class_of((run[0]["way"] as OSMParser.OSMWay))
	var entry: Dictionary = by_class[cls]
	var arms: Dictionary = entry["arms"]

	# One centreline for the whole run, built from each way's own line so the
	# deck follows exactly what the ribbons are drawn along.
	var run_pts := PackedVector3Array()
	var seg_offsets := PackedFloat32Array()
	var seg_lines: Array = []
	var run_ids := {}
	var run_node_ids := {}
	var bridge_layer := 1
	for seg: Dictionary in run:
		var way: OSMParser.OSMWay = seg["way"]
		var line := RoadCentrelineScript.of_way(way, nodes, pinned)
		seg_lines.append(line)
		run_ids[way.id] = true
		bridge_layer = maxi(bridge_layer, RoadProfileScript.layer_of(way))
		for nid: int in way.node_ids:
			run_node_ids[nid] = true
		seg_offsets.append(_length_of(run_pts))
		var pts := line.points
		if seg["reversed"]:
			var flipped := PackedVector3Array()
			for i: int in range(pts.size() - 1, -1, -1):
				flipped.append(pts[i])
			pts = flipped
		if run_pts.is_empty():
			run_pts.append_array(pts)
		else:
			for i: int in range(1, pts.size()):
				run_pts.append(pts[i])
	var run_along := RoadCentrelineScript.cumulative_along(run_pts)
	if run_pts.size() < 2:
		return
	var length := run_along[run_along.size() - 1]
	if length < 0.5:
		return

	var count := maxi(2, ceili(length / STATION_STEP) + 1)
	var stations := PackedFloat32Array()
	var ground := PackedFloat32Array()
	var clearance := PackedFloat32Array()
	stations.resize(count)
	ground.resize(count)
	clearance.resize(count)
	for i: int in range(count):
		var s := length * float(i) / float(count - 1)
		stations[i] = s
		ground[i] = _ground_at(_point_at(run_pts, run_along, s), ground_fn)
		clearance[i] = CLEARANCE_DEFAULT
	_apply_crossings(
		run_pts, run_along, stations, clearance, crossers, run_ids, run_node_ids,
		bridge_layer)

	var skyway := true
	for seg: Dictionary in run:
		skyway = skyway and _is_covered_walkway(seg["way"])
	if skyway:
		var crosses_street := false
		for c: float in clearance:
			crosses_street = crosses_street or c >= CLEARANCE_ROAD
		if crosses_street:
			_plan_skyway(run, seg_lines, seg_offsets, stations, ground, nodes)
			return

	var pins := _junction_pins(run, seg_lines, seg_offsets, arms, stations, ground, _cap_nodes)
	var grade := WALK_MAX_GRADE if _is_walk_run(run) else BridgeProfileScript.MAX_GRADE
	# A side path rides on the road deck beside it. Its deck heights replace the
	# junction pins: a footway meeting another one gets no junction cap, so
	# nothing on the ground needs it there.
	var side := _side_path_heights(run_pts, run_along, stations) if _is_walk_run(run) else {}
	var is_side_path := side.size() >= ceili(count * SIDE_PATH_SHARE)
	if is_side_path:
		pins = side.duplicate()
		pins.erase(0)
		pins.erase(count - 1)

	# How high each end would like to be, were it free to rise: the lowest height
	# from which the deck can still climb to everything it must clear. Only a real
	# crossing asks for this; the clearance every bridge gets over bare ground is
	# not worth ramping a road up to.
	var want_start := -INF
	var want_end := -INF
	for i: int in range(count):
		var need := ground[i]
		if clearance[i] > CLEARANCE_DEFAULT + 0.01:
			need += clearance[i]
		want_start = maxf(want_start, need - grade * (stations[i] - stations[0]))
		want_end = maxf(want_end, need - grade * (stations[count - 1] - stations[i]))

	var head_seg: Dictionary = run[0]
	var tail_seg: Dictionary = run[run.size() - 1]
	var start_node := _head_node(head_seg)
	var end_node := _tail_node(tail_seg)
	var head_way: OSMParser.OSMWay = head_seg["way"]
	var tail_way: OSMParser.OSMWay = tail_seg["way"]
	var start_height: float = _raised_end(
		want_start, ground[0], start_node, head_way.id, entry, nodes, pinned)
	var end_height: float = _raised_end(
		want_end, ground[count - 1], end_node, tail_way.id, entry, nodes, pinned)
	# The two ends cannot differ by more than the deck can climb between them: a
	# short bridge whose far end is stuck on the ground cannot have its near end
	# raised, or the deck would have to be a wall.
	var span := grade * length
	for _pass: int in range(2):
		start_height = maxf(ground[0], minf(start_height, end_height + span))
		if start_height - ground[0] < MIN_RAMP_LIFT:
			start_height = ground[0]
		end_height = maxf(ground[count - 1], minf(end_height, start_height + span))
		if end_height - ground[count - 1] < MIN_RAMP_LIFT:
			end_height = ground[count - 1]
	# A side path's ends are where the deck is, raised or not.
	if is_side_path:
		start_height = float(side.get(0, start_height))
		end_height = float(side.get(count - 1, end_height))
	var ramps: Array = []   # [{ node, from_way, height }]
	if start_height > ground[0]:
		ramps.append({"node": start_node, "from_way": head_way.id, "height": start_height})
	if end_height > ground[count - 1]:
		ramps.append({"node": end_node, "from_way": tail_way.id, "height": end_height})

	var profile := BridgeProfileScript.solve(
		stations, ground, clearance, start_height, end_height, pins, grade)
	var max_lift := 0.0
	for i: int in range(count):
		max_lift = maxf(max_lift, profile.heights[i] - ground[i])
	if max_lift < MIN_LIFT:
		return

	_store_run(run, seg_lines, seg_offsets, profile, max_lift, false, nodes)
	if cls == _CLASS_ROAD and not _is_walk_run(run):
		var half_width := 0.0
		for seg: Dictionary in run:
			half_width = maxf(half_width, RoadProfileScript.width_for(seg["way"]) * 0.5)
		_decks.append({
			"pts": run_pts, "along": run_along, "half_width": half_width, "profile": profile})

	for ramp: Dictionary in ramps:
		_lay_ramp(
			int(ramp["node"]), int(ramp["from_way"]), float(ramp["height"]),
			entry, nodes, pinned, ground_fn)


## Hang a skyway run SKYWAY_HEIGHT above the ground at both ends. The deck runs
## straight between them (BridgeProfile never sags below its chord), whatever the
## street below does; no approach is ramped, as its ends are inside buildings.
func _plan_skyway(
		run: Array, seg_lines: Array, seg_offsets: PackedFloat32Array,
		stations: PackedFloat32Array, ground: PackedFloat32Array, nodes: Dictionary) -> void:
	var count := stations.size()
	var clearance := PackedFloat32Array()
	clearance.resize(count)
	clearance.fill(SKYWAY_HEIGHT)
	var profile := BridgeProfileScript.solve(
		stations, ground, clearance,
		ground[0] + SKYWAY_HEIGHT, ground[count - 1] + SKYWAY_HEIGHT)
	var max_lift := 0.0
	for i: int in range(count):
		max_lift = maxf(max_lift, profile.heights[i] - ground[i])
	_store_run(run, seg_lines, seg_offsets, profile, max_lift, true, nodes)


## Give every way of a planned run its BRIDGE plan, and record the deck height at
## each of its nodes.
func _store_run(
		run: Array, seg_lines: Array, seg_offsets: PackedFloat32Array,
		profile: BridgeProfileScript, max_lift: float, overhead: bool,
		nodes: Dictionary) -> void:
	for k: int in range(run.size()):
		var seg: Dictionary = run[k]
		var way: OSMParser.OSMWay = seg["way"]
		var line: RoadCentrelineScript = seg_lines[k]
		var plan := Plan.new()
		plan.way_id = way.id
		plan.kind = KIND_BRIDGE
		plan.length = line.along[line.along.size() - 1]
		plan.profile = profile
		plan.offset = seg_offsets[k]
		plan.reversed = seg["reversed"]
		plan.max_lift = max_lift
		plan.overhead = overhead
		plans[way.id] = plan
		for i: int in range(way.node_ids.size()):
			var nid: int = way.node_ids[i]
			var a := line.along_at_node(i)
			if a < 0.0 or not nodes.has(nid):
				continue
			# A node shared with another planned way (a stair landing on a
			# sidewalk deck) keeps the higher surface: whatever is mapped there
			# stands on the deck.
			node_heights[nid] = maxf(float(node_heights.get(nid, -INF)), plan.height_at(a, 0.0))


## Deck height at each station of a footway run where it runs beside a planned
## road deck: station index -> height. Empty when it runs beside none.
func _side_path_heights(
		run_pts: PackedVector3Array, run_along: PackedFloat32Array,
		stations: PackedFloat32Array) -> Dictionary:
	var out := {}
	if _decks.is_empty():
		return out
	for i: int in range(stations.size()):
		var s := stations[i]
		var p := _point_at(run_pts, run_along, s)
		var dir := _point_at(run_pts, run_along, s + 1.0) - _point_at(run_pts, run_along, s - 1.0)
		var dir2 := Vector2(dir.x, dir.z).normalized()
		var best_d := INF
		for deck: Dictionary in _decks:
			var hit := _nearest_on(deck["pts"], deck["along"], Vector2(p.x, p.z))
			var d: float = hit["distance"]
			var deck_len: float = (deck["along"] as PackedFloat32Array)[(deck["along"] as PackedFloat32Array).size() - 1]
			var at: float = hit["along"]
			if d > float(deck["half_width"]) + SIDE_PATH_GAP or d >= best_d:
				continue
			# Beyond the deck's ends the path is on the approach, not the bridge.
			if at <= 0.0 or at >= deck_len:
				continue
			if absf(dir2.dot(hit["direction"])) < SIDE_PATH_PARALLEL:
				continue
			best_d = d
			out[i] = (deck["profile"] as BridgeProfileScript).height_at(at)
	return out


## The point of a polyline nearest to `q` (XZ): { "distance", "along",
## "direction" (unit Vector2 of the segment it lies on) }.
static func _nearest_on(
		pts: PackedVector3Array, along: PackedFloat32Array, q: Vector2) -> Dictionary:
	var best := {"distance": INF, "along": 0.0, "direction": Vector2.ZERO}
	for i: int in range(pts.size() - 1):
		var a := Vector2(pts[i].x, pts[i].z)
		var b := Vector2(pts[i + 1].x, pts[i + 1].z)
		var ab := b - a
		var len2 := ab.length_squared()
		if len2 < 0.0001:
			continue
		var t := clampf((q - a).dot(ab) / len2, 0.0, 1.0)
		var d := q.distance_to(a + ab * t)
		if d < float(best["distance"]):
			best = {
				"distance": d, "along": along[i] + t * sqrt(len2),
				"direction": ab / sqrt(len2)}
	return best


## Height an end of the run can be raised to, or its ground height when it cannot
## (a junction, a dead end, no way carrying on, or too little lift to bother).
static func _raised_end(
		want: float, ground_y: float, node_id: int, from_way: int,
		entry: Dictionary, nodes: Dictionary, pinned: Dictionary) -> float:
	if want - ground_y < MIN_RAMP_LIFT:
		return ground_y
	var reach := _ramp_reach(node_id, from_way, entry, nodes, pinned)
	var height := minf(want, ground_y + BridgeProfileScript.MAX_GRADE * reach)
	return height if height - ground_y >= MIN_RAMP_LIFT else ground_y


## How far a ramp can run from a bridge end along the roads that carry on from
## it: to the first node that is not a plain continuation (where the road must be
## back on the ground), or MAX_RAMP. Zero when nothing carries on.
static func _ramp_reach(
		node_id: int, from_way: int, entry: Dictionary, nodes: Dictionary,
		pinned: Dictionary) -> float:
	var arms: Dictionary = entry["arms"]
	var ways_by_id: Dictionary = entry["ways"]
	var cur := node_id
	var prev := from_way
	var dist := 0.0
	var hops := 0
	while dist < MAX_RAMP and hops < _MAX_HOPS:
		hops += 1
		var next_id := _continuation(arms, cur, prev)
		if next_id < 0:
			return dist
		var way: OSMParser.OSMWay = ways_by_id[next_id]
		if RoadProfileScript.is_bridge(way):
			return dist
		var line := RoadCentrelineScript.of_way(way, nodes, pinned)
		dist += line.along[line.along.size() - 1]
		cur = way.node_ids[way.node_ids.size() - 1] if way.node_ids[0] == cur else way.node_ids[0]
		prev = next_id
	return MAX_RAMP


## Give every ground-level way along the ramp from a raised bridge end its share
## of the ramp.
func _lay_ramp(
		node_id: int, from_way: int, height: float, entry: Dictionary,
		nodes: Dictionary, pinned: Dictionary, ground_fn: Callable) -> void:
	var arms: Dictionary = entry["arms"]
	var ways_by_id: Dictionary = entry["ways"]
	var cur := node_id
	var prev := from_way
	var dist := 0.0
	var hops := 0
	while dist < MAX_RAMP and hops < _MAX_HOPS:
		hops += 1
		var next_id := _continuation(arms, cur, prev)
		if next_id < 0:
			return
		var way: OSMParser.OSMWay = ways_by_id[next_id]
		if RoadProfileScript.is_bridge(way):
			return
		var line := RoadCentrelineScript.of_way(way, nodes, pinned)
		var plan: Plan = plans.get(way.id, null)
		if plan == null:
			plan = Plan.new()
			plan.way_id = way.id
			plan.kind = KIND_APPROACH
			plan.length = line.along[line.along.size() - 1]
			plans[way.id] = plan
		var here := height - BridgeProfileScript.MAX_GRADE * dist
		var forward: bool = way.node_ids[0] == cur
		if forward:
			plan.start_ramp = maxf(plan.start_ramp, here)
		else:
			plan.end_ramp = maxf(plan.end_ramp, here)
		node_heights[cur] = maxf(float(node_heights.get(cur, -INF)), here)
		dist += plan.length
		cur = way.node_ids[way.node_ids.size() - 1] if forward else way.node_ids[0]
		prev = next_id
		if height - BridgeProfileScript.MAX_GRADE * dist <= _ground_node(cur, nodes, ground_fn):
			return


## Stations that must sit on the ground: the interior nodes of the run where
## streets meet it in a junction (`caps`). Its junction cap is draped on the
## terrain, so the deck has to come down to it. A footpath joining the deck gets
## no cap and pins nothing.
static func _junction_pins(
		run: Array, seg_lines: Array, seg_offsets: PackedFloat32Array,
		arms: Dictionary, stations: PackedFloat32Array,
		ground: PackedFloat32Array, caps: Dictionary) -> Dictionary:
	var pins := {}
	var last := stations.size() - 1
	if last < 2:
		return pins
	for k: int in range(run.size()):
		var way: OSMParser.OSMWay = (run[k] as Dictionary)["way"]
		var reversed: bool = (run[k] as Dictionary)["reversed"]
		var line: RoadCentrelineScript = seg_lines[k]
		var seg_len := line.along[line.along.size() - 1]
		for i: int in range(1, way.node_ids.size() - 1):
			var info: Variant = arms.get(way.node_ids[i], null)
			if info == null or int(info["deg"]) <= 2 or not caps.has(way.node_ids[i]):
				continue
			var a := line.along_at_node(i)
			if a < 0.0:
				continue
			var s := seg_offsets[k] + (seg_len - a if reversed else a)
			var idx := clampi(roundi(s / stations[last] * float(last)), 1, last - 1)
			pins[idx] = ground[idx]
	return pins


# ─── Geometry helpers ────────────────────────────────────────────────────────

static func _length_of(pts: PackedVector3Array) -> float:
	var total := 0.0
	for i: int in range(1, pts.size()):
		total += Vector2(pts[i].x - pts[i - 1].x, pts[i].z - pts[i - 1].z).length()
	return total


static func _ground_at(p: Vector3, ground_fn: Callable) -> float:
	return ground_fn.call(p.x, p.z) if ground_fn.is_valid() else p.y


static func _ground_node(node_id: int, nodes: Dictionary, ground_fn: Callable) -> float:
	var p: Vector3 = nodes[node_id].local_pos
	return _ground_at(p, ground_fn)


## The point `s` metres along a polyline whose cumulative XZ length is `along`.
static func _point_at(
		pts: PackedVector3Array, along: PackedFloat32Array, s: float) -> Vector3:
	if s <= 0.0:
		return pts[0]
	for i: int in range(1, pts.size()):
		if along[i] >= s:
			var span := along[i] - along[i - 1]
			if span <= 0.0:
				return pts[i]
			return pts[i - 1].lerp(pts[i], (s - along[i - 1]) / span)
	return pts[pts.size() - 1]


## `pts` with extra points so no segment is longer than `step` metres in XZ.
static func subdivide_xz(pts: PackedVector3Array, step: float) -> PackedVector3Array:
	if pts.size() < 2 or step <= 0.0:
		return pts
	var out := PackedVector3Array()
	out.append(pts[0])
	for i: int in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var len := Vector2(b.x - a.x, b.z - a.z).length()
		var pieces := maxi(1, ceili(len / step))
		for k: int in range(1, pieces + 1):
			out.append(a.lerp(b, float(k) / float(pieces)))
	return out
