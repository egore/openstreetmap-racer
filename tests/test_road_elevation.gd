extends GdUnitTestSuite

## RoadElevation: which ways ride above the ground, how high each must be to clear
## what it crosses, and how the roads meeting a raised bridge end ramp up to it.

const OSMParser := preload("res://scripts/osm_parser.gd")
const RoadElevation := preload("res://scripts/road_elevation.gd")
const BridgeProfile := preload("res://scripts/bridge_profile.gd")


func _node(id: int, x: float, z: float, y: float = 0.0) -> OSMParser.OSMNode:
	var n := OSMParser.OSMNode.new()
	n.id = id
	n.local_pos = Vector3(x, y, z)
	return n


func _way(id: int, node_ids: Array, tags: Dictionary) -> OSMParser.OSMWay:
	var w := OSMParser.OSMWay.new()
	w.id = id
	var ids: Array[int] = []
	for n: int in node_ids:
		ids.append(n)
	w.node_ids = ids
	w.tags = tags
	return w


func _nodes(list: Array) -> Dictionary:
	var out := {}
	for n: OSMParser.OSMNode in list:
		out[n.id] = n
	return out


func _bridge(id: int, node_ids: Array) -> OSMParser.OSMWay:
	return _way(id, node_ids, {"highway": "primary", "bridge": "yes", "layer": "1"})


func _road(id: int, node_ids: Array) -> OSMParser.OSMWay:
	return _way(id, node_ids, {"highway": "primary"})


func _flat(_x: float, _z: float) -> float:
	return 0.0


func _plan(ways: Array, nodes: Dictionary) -> RoadElevation:
	return RoadElevation.plan(ways, nodes, Callable(self, "_flat"))


func _lift(plan: RoadElevation.Plan, s: float) -> float:
	return plan.height_at(s, 0.0)


# ─── Which ways are elevated ─────────────────────────────────────────────────

func test_no_bridges_means_an_empty_plan() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 100, 0)])
	assert_bool(_plan([_road(1, [1, 2])], nodes).is_empty()).is_true()


func test_a_layer_tag_alone_does_not_lift_a_road() -> void:
	# A ramp tagged layer=1 is not a bridge; lifting it 5 m was the old bug.
	var nodes := _nodes([_node(1, 0, 0), _node(2, 100, 0)])
	var way := _way(1, [1, 2], {"highway": "primary", "layer": "1"})
	assert_bool(_plan([way], nodes).is_empty()).is_true()


func test_a_tunnel_is_never_elevated() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 300, 0)])
	var way := _way(1, [1, 2], {"highway": "primary", "tunnel": "yes", "layer": "-1"})
	assert_bool(_plan([way], nodes).is_empty()).is_true()


func test_a_bridge_gets_a_plan_anchored_on_the_ground() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 200, 0)])
	var plan := _plan([_bridge(1, [1, 2])], nodes).plan_for(1)
	assert_object(plan).is_not_null()
	if plan == null:
		return
	assert_float(_lift(plan, 0.0)).is_equal_approx(0.0, 0.01)
	assert_float(_lift(plan, plan.length)).is_equal_approx(0.0, 0.01)
	assert_float(_lift(plan, plan.length * 0.5)).is_greater(0.5)


func test_a_short_bridge_over_nothing_in_particular_stays_nearly_flat() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 12, 0)])
	var plan := _plan([_bridge(1, [1, 2])], nodes).plan_for(1)
	if plan == null:
		return  # flush with the terrain is also correct
	assert_float(plan.max_lift).is_less(0.5)


# ─── What a bridge clears ────────────────────────────────────────────────────

func test_a_bridge_clears_the_road_it_crosses() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var elev := _plan([_bridge(1, [1, 2]), _road(2, [3, 4])], nodes)
	var plan := elev.plan_for(1)
	assert_float(_lift(plan, 150.0)) \
		.override_failure_message("a bridge must clear a car on the road below") \
		.is_greater_equal(4.9)


func test_a_bridge_is_not_raised_where_it_crosses_nothing() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var plan := _plan([_bridge(1, [1, 2]), _road(2, [3, 4])], nodes).plan_for(1)
	assert_float(_lift(plan, 40.0)).is_less(3.0)


func test_a_road_on_the_same_layer_is_not_cleared() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var other := _way(2, [3, 4], {"highway": "primary", "bridge": "yes", "layer": "1"})
	var plan := _plan([_bridge(1, [1, 2]), other], nodes).plan_for(1)
	assert_float(_lift(plan, 150.0)).is_less(4.0)


func test_a_road_joined_to_the_bridge_is_not_something_it_crosses() -> void:
	# A side road that meets the bridge at a node is connected to it, not under it.
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, 0), _node(4, 0, 40)])
	var bridge := _bridge(1, [1, 3, 2])
	var plan := _plan([bridge, _road(2, [3, 4])], nodes).plan_for(1)
	# The junction pins the deck to the ground at the middle.
	assert_float(_lift(plan, 150.0)).is_less(0.1)


func test_a_canal_is_cleared_by_more_than_a_ditch() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var canal := _way(2, [3, 4], {"waterway": "canal"})
	var ditch := _way(2, [3, 4], {"waterway": "ditch"})
	var over_canal := _plan([_bridge(1, [1, 2]), canal], nodes).plan_for(1)
	var over_ditch := _plan([_bridge(1, [1, 2]), ditch], nodes).plan_for(1)
	assert_float(_lift(over_canal, 150.0)).is_greater_equal(2.9)
	assert_float(_lift(over_ditch, 150.0)).is_less(_lift(over_canal, 150.0))


func test_a_railway_below_is_cleared() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var rail := _way(2, [3, 4], {"railway": "rail"})
	var plan := _plan([_bridge(1, [1, 2]), rail], nodes).plan_for(1)
	assert_float(_lift(plan, 150.0)).is_greater_equal(5.4)


func test_a_tunnel_below_is_not_cleared() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var tunnel := _way(2, [3, 4], {"highway": "primary", "tunnel": "yes", "layer": "-1"})
	var plan := _plan([_bridge(1, [1, 2]), tunnel], nodes).plan_for(1)
	assert_float(_lift(plan, 150.0)).is_less(2.0)


# ─── Terrain ─────────────────────────────────────────────────────────────────

func test_a_bridge_rides_over_a_hill_in_its_way() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 400, 0)])
	var hill := func(x: float, _z: float) -> float:
		return 6.0 * exp(-pow((x - 200.0) / 50.0, 2.0))
	var plan := RoadElevation.plan([_bridge(1, [1, 2])], nodes, hill).plan_for(1)
	assert_float(plan.height_at(200.0, 6.0)).is_greater_equal(6.9)


func test_the_deck_is_anchored_to_the_ground_height_at_each_end() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 200, 0)])
	var slope := func(x: float, _z: float) -> float:
		return 0.02 * x
	var plan := RoadElevation.plan([_bridge(1, [1, 2])], nodes, slope).plan_for(1)
	assert_float(plan.height_at(0.0, 0.0)).is_equal_approx(0.0, 0.01)
	assert_float(plan.height_at(plan.length, 4.0)).is_equal_approx(4.0, 0.01)


# ─── Bridges mapped as several ways ──────────────────────────────────────────

func test_a_viaduct_in_several_ways_does_not_dip_at_the_joints() -> void:
	var nodes := _nodes([
		_node(1, 0, 0), _node(2, 150, 0), _node(3, 300, 0), _node(4, 450, 0)])
	var ways := [_bridge(1, [1, 2]), _bridge(2, [2, 3]), _bridge(3, [3, 4])]
	var elev := _plan(ways, nodes)
	var first := elev.plan_for(1)
	assert_object(first).is_not_null()
	assert_float(_lift(first, first.length)) \
		.override_failure_message("the deck came down to the ground at a joint") \
		.is_greater(0.9)


func test_ways_of_a_run_agree_about_the_height_at_their_shared_node() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 150, 0), _node(3, 300, 0)])
	var elev := _plan([_bridge(1, [1, 2]), _bridge(2, [3, 2])], nodes)
	var a := elev.plan_for(1)
	var b := elev.plan_for(2)
	# Way 2 runs against the run: its end is the shared node.
	assert_float(_lift(a, a.length)).is_equal_approx(_lift(b, b.length), 0.01)


# ─── Approach ramps ──────────────────────────────────────────────────────────

func _overpass(extra_arm: bool = false) -> RoadElevation:
	# A 40 m overpass of a crossing road, with 200 m of road either side of it.
	var list := [
		_node(1, -240, 0), _node(2, -20, 0), _node(3, 20, 0), _node(4, 240, 0),
		_node(5, 0, -40), _node(6, 0, 40)]
	var ways := [
		_road(1, [1, 2]), _bridge(2, [2, 3]), _road(3, [3, 4]), _road(4, [5, 6])]
	if extra_arm:
		list.append(_node(7, -20, 30))
		ways.append(_road(5, [2, 7]))
	return _plan(ways, _nodes(list))


func test_the_deck_of_an_overpass_reaches_the_clearance_by_ramping_the_approaches() -> void:
	var elev := _overpass()
	var bridge := elev.plan_for(2)
	assert_float(_lift(bridge, bridge.length * 0.5)) \
		.override_failure_message("a 40 m overpass cannot clear 5 m without approach ramps") \
		.is_greater_equal(4.9)


func test_the_approach_roads_rise_to_meet_the_bridge() -> void:
	var elev := _overpass()
	var approach := elev.plan_for(1)
	assert_object(approach).is_not_null()
	assert_int(approach.kind).is_equal(RoadElevation.KIND_APPROACH)
	var bridge := elev.plan_for(2)
	# The way's last point is the bridge's first: same height there.
	assert_float(approach.height_at(approach.length, 0.0)) \
		.is_equal_approx(_lift(bridge, 0.0), 0.05)
	# And it is back on the ground well before its far end.
	assert_float(approach.height_at(0.0, 0.0)).is_equal_approx(0.0, 0.01)


func test_an_approach_ramp_never_climbs_faster_than_the_grade() -> void:
	var approach := _overpass().plan_for(1)
	var worst := 0.0
	var step := 2.0
	var s := 0.0
	while s + step <= approach.length:
		worst = maxf(worst, absf(approach.height_at(s + step, 0.0) - approach.height_at(s, 0.0)) / step)
		s += step
	assert_float(worst).is_less_equal(BridgeProfile.MAX_GRADE + 0.001)


func test_an_approach_never_sinks_below_the_terrain() -> void:
	var approach := _overpass().plan_for(1)
	assert_float(approach.height_at(10.0, 3.0)).is_greater_equal(3.0)


func test_a_junction_at_the_bridge_end_keeps_it_on_the_ground() -> void:
	# A side street meeting the bridge end is a junction: its cap is draped on the
	# terrain, so that end cannot be raised or ramped.
	var elev := _overpass(true)
	var bridge := elev.plan_for(2)
	assert_float(_lift(bridge, 0.0)).is_equal_approx(0.0, 0.01)
	assert_object(elev.plan_for(1)).is_null()


func test_a_bridge_over_a_ditch_makes_no_approach_ramps() -> void:
	# Default clearance is small enough that no road has to be lifted for it.
	var nodes := _nodes([
		_node(1, -100, 0), _node(2, -10, 0), _node(3, 10, 0), _node(4, 100, 0)])
	var elev := _plan([_road(1, [1, 2]), _bridge(2, [2, 3]), _road(3, [3, 4])], nodes)
	assert_object(elev.plan_for(1)).is_null()
	assert_object(elev.plan_for(3)).is_null()


# ─── Using a plan ────────────────────────────────────────────────────────────

func test_elevate_sets_the_height_of_each_point() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 200, 0)])
	var plan := _plan([_bridge(1, [1, 2])], nodes).plan_for(1)
	var pts := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0), Vector3(200, 0, 0)])
	var out := plan.elevate(pts, 0.0, Callable(self, "_flat"))
	assert_float(out[0].y).is_equal_approx(0.0, 0.01)
	assert_float(out[1].y).is_greater_equal(0.99)
	assert_float(out[2].y).is_equal_approx(0.0, 0.01)


func test_elevated_nodes_are_listed_for_things_mapped_on_them() -> void:
	var nodes := _nodes([_node(1, 0, 0), _node(2, 100, 0), _node(3, 200, 0)])
	var elev := _plan([_bridge(1, [1, 2, 3])], nodes)
	assert_float(float(elev.node_heights.get(2, -1.0))).is_greater_equal(0.99)


func test_subdivide_keeps_every_segment_short() -> void:
	var pts := PackedVector3Array([Vector3(0, 0, 0), Vector3(30, 0, 0)])
	var out := RoadElevation.subdivide_xz(pts, 8.0)
	assert_int(out.size()).is_equal(5)
	for i: int in range(out.size() - 1):
		assert_float(out[i].distance_to(out[i + 1])).is_less_equal(8.0)


# ─── Skyways ─────────────────────────────────────────────────────────────────

func _skyway(id: int, node_ids: Array, tags: Dictionary = {}) -> OSMParser.OSMWay:
	var base := {"highway": "footway", "bridge": "covered", "layer": "1"}
	base.merge(tags, true)
	return _way(id, node_ids, base)


func test_a_skyway_over_a_street_hangs_overhead() -> void:
	# A 30 m covered footbridge across a street: anchored at the ground it could
	# rise less than a metre and would block the street below.
	var nodes := _nodes([
		_node(1, -15, 0), _node(2, 15, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var elev := _plan([_skyway(1, [1, 2]), _road(2, [3, 4])], nodes)
	var plan := elev.plan_for(1)
	assert_object(plan).is_not_null()
	assert_bool(plan.overhead).is_true()
	for s: float in [0.0, 15.0, 30.0]:
		assert_float(_lift(plan, s)) \
			.override_failure_message("skyway floor at %.0f m is one storey up" % s) \
			.is_equal_approx(RoadElevation.SKYWAY_HEIGHT, 0.01)


func test_covered_yes_marks_a_skyway_too() -> void:
	var nodes := _nodes([
		_node(1, -15, 0), _node(2, 15, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var way := _way(1, [1, 2], {"highway": "footway", "bridge": "yes", "covered": "yes", "layer": "1"})
	assert_bool(_plan([way, _road(2, [3, 4])], nodes).plan_for(1).overhead).is_true()


func test_a_skyway_makes_no_approach_ramps() -> void:
	# Its ends are inside buildings; the footways leading on stay on the ground.
	var nodes := _nodes([
		_node(1, -15, 0), _node(2, 15, 0), _node(3, 0, -40), _node(4, 0, 40),
		_node(5, -60, 0)])
	var walk := _way(3, [5, 1], {"highway": "footway"})
	var elev := _plan([_skyway(1, [1, 2]), _road(2, [3, 4]), walk], nodes)
	assert_object(elev.plan_for(3)).is_null()


func test_a_covered_footbridge_over_water_is_an_ordinary_bridge() -> void:
	# A covered bridge across a river (no street below) is walked onto from the
	# banks, so it keeps its ground anchors.
	var nodes := _nodes([
		_node(1, -40, 0), _node(2, 40, 0), _node(3, 0, -80), _node(4, 0, 80)])
	var river := _way(2, [3, 4], {"waterway": "river"})
	var plan := _plan([_skyway(1, [1, 2]), river], nodes).plan_for(1)
	assert_object(plan).is_not_null()
	assert_bool(plan.overhead).is_false()
	assert_float(_lift(plan, 0.0)).is_equal_approx(0.0, 0.01)


func test_a_covered_road_bridge_is_not_a_skyway() -> void:
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40)])
	var covered := _way(1, [1, 2], {"highway": "primary", "bridge": "covered", "layer": "1"})
	var plan := _plan([covered, _road(2, [3, 4])], nodes).plan_for(1)
	assert_bool(plan.overhead).is_false()
	assert_float(_lift(plan, 0.0)).is_equal_approx(0.0, 0.01)


# ─── Side paths ──────────────────────────────────────────────────────────────

## A river valley 200 m wide and 20 m deep between x = -100 and x = 100.
func _valley(x: float, _z: float) -> float:
	return 0.0 if absf(x) < 100.0 else 20.0


## A road bridge across the valley along z = 0, and a sidewalk mapped beside it
## at z = `offset`, split in the middle where a stair (way 5) joins it.
func _bridge_with_sidewalk(offset: float, sidewalk_tags: Dictionary = {}) -> RoadElevation:
	var nodes := _nodes([
		_node(1, -150, 0, 20), _node(2, 150, 0, 20),
		_node(11, -150, offset, 20), _node(12, 0, offset), _node(13, 150, offset, 20),
		_node(14, 0, offset + 20)])
	var tags := {"highway": "footway", "footway": "sidewalk", "bridge": "yes", "layer": "1"}
	tags.merge(sidewalk_tags, true)
	var ways := [
		_bridge(1, [1, 2]),
		_way(2, [11, 12], tags),
		_way(3, [12, 13], tags),
		_way(5, [12, 14], {"highway": "steps", "bridge": "yes", "layer": "1"}),
	]
	return RoadElevation.plan(ways, nodes, Callable(self, "_valley"))


func test_a_sidewalk_beside_a_deck_rides_on_it() -> void:
	var elev := _bridge_with_sidewalk(8.0)
	var road := elev.plan_for(1)
	assert_float(_lift(road, 150.0)).override_failure_message("the road deck spans the valley") \
		.is_greater_equal(19.9)
	for way_id: int in [2, 3]:
		var walk := elev.plan_for(way_id)
		assert_object(walk).is_not_null()
		for s: float in [10.0, 75.0, 140.0]:
			var road_s := s if way_id == 2 else s + 150.0
			assert_float(walk.height_at(s, 0.0)) \
				.override_failure_message("sidewalk %d at %.0f m follows the road deck" % [way_id, s]) \
				.is_equal_approx(road.height_at(road_s, 0.0), 0.5)
	assert_float(float(elev.node_heights[12])) \
		.override_failure_message("the stair junction mid-bridge does not pull the sidewalk down") \
		.is_greater_equal(19.5)


func test_a_footway_far_from_the_deck_is_planned_on_its_own() -> void:
	# 40 m off the road's centreline: a separate footbridge, not its sidewalk.
	var elev := _bridge_with_sidewalk(40.0)
	assert_float(float(elev.node_heights.get(12, 0.0))) \
		.override_failure_message("a separate footbridge keeps its own (pinned) profile") \
		.is_less(1.0)


# ─── Footbridges and footway joins ───────────────────────────────────────────

func test_a_footbridge_over_a_street_clears_it() -> void:
	# A 37 m footbridge across a primary road, reached by steps at one end
	# (Höhr-Grenzhausen, way 52006963). At the 6 % a road may climb it could
	# rise barely a metre and would block the street; steps and footway ramps
	# are steeper, so the deck reaches the clearance.
	var nodes := _nodes([
		_node(1, -18, 0), _node(2, 19, 0), _node(3, 0, -60), _node(4, 0, 60),
		_node(5, -30, 0), _node(6, -18, 10), _node(7, 40, 0)])
	var ways := [
		_way(1, [1, 2], {"highway": "footway", "bridge": "yes", "layer": "1"}),
		_road(2, [3, 4]),
		_way(3, [5, 1], {"highway": "footway"}),
		_way(4, [6, 1], {"highway": "steps"}),
		_way(5, [2, 7], {"highway": "footway"}),
	]
	var plan := _plan(ways, nodes).plan_for(1)
	assert_object(plan).is_not_null()
	assert_float(_lift(plan, 18.0)) \
		.override_failure_message("the footbridge clears the street below") \
		.is_greater_equal(RoadElevation.CLEARANCE_ROAD - 0.05)
	assert_float(_lift(plan, 0.0)).override_failure_message("it starts on the ground") \
		.is_equal_approx(0.0, 0.01)


func test_a_footway_joining_a_road_bridge_does_not_pin_its_deck() -> void:
	# A footpath meets the deck mid-span. It gets no junction cap, so unlike a
	# street it must not pull the deck down to the ground there.
	var nodes := _nodes([
		_node(1, -150, 0), _node(2, 150, 0), _node(3, 0, -40), _node(4, 0, 40),
		_node(5, 20, 0), _node(6, 20, 30)])
	var ways := [
		_bridge(1, [1, 5, 2]),
		_road(2, [3, 4]),
		_way(3, [5, 6], {"highway": "footway"}),
	]
	var plan := _plan(ways, nodes).plan_for(1)
	assert_float(_lift(plan, 150.0)) \
		.override_failure_message("the deck still clears the road it crosses") \
		.is_greater_equal(4.9)
	assert_float(_lift(plan, 170.0)) \
		.override_failure_message("and is not pinned where the footpath joins") \
		.is_greater(3.0)
