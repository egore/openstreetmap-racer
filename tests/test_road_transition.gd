extends GdUnitTestSuite

## Where a road changes width or loses its pavement against the way that
## continues it, the ribbon must blend over a stretch instead of stepping at 90°.
##
## RoadTransition decides what each way does at its ends (pure data); the way
## builder turns that into geometry, and the asphalt shader into lane lines. This
## suite pins the decisions and the geometry. (The shader is covered by running
## the game: it cannot be compiled headless.)

const OSMParser := preload("res://scripts/osm_parser.gd")
const OSMWayBuilder := preload("res://scripts/osm_way_builder.gd")
const RoadNetworkContext := preload("res://scripts/road_network_context.gd")
const RoadTransition := preload("res://scripts/road_transition.gd")
const RoadRegion := preload("res://scripts/road_region.gd")
const RoadLaneSpec := preload("res://scripts/road_lane_spec.gd")
const RoadMaterialFactory := preload("res://scripts/road_material_factory.gd")

const NARROW := 7.0    # two residential lanes
const WIDE := 10.5     # three of them


func _node(id: int, x: float, z: float) -> OSMParser.OSMNode:
	var n := OSMParser.OSMNode.new()
	n.id = id
	n.local_pos = Vector3(x, 0.0, z)
	return n


func _way(id: int, node_ids: Array, tags: Dictionary) -> OSMParser.OSMWay:
	var w := OSMParser.OSMWay.new()
	w.id = id
	var ids: Array[int] = []
	for n: int in node_ids:
		ids.append(n)
	w.node_ids = ids
	var t := {"highway": "residential", "sidewalk": "no"}
	t.merge(tags, true)
	w.tags = t
	return w


func _is_road(w: OSMParser.OSMWay) -> bool:
	return true


## Way 1 (z 0..100) runs into way 2 (z 100..200); both along +Z.
func _pair(tags_a: Dictionary, tags_b: Dictionary, b_reversed: bool = false) -> Dictionary:
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0.0, 0.0), 2: _node(2, 0.0, 100.0), 3: _node(3, 0.0, 200.0)}
	var a := _way(1, [1, 2], tags_a)
	var b := _way(2, [3, 2] if b_reversed else [2, 3], tags_b)
	data.ways = {1: a, 2: b}
	var ways: Array = [a, b]
	return {"data": data, "a": a, "b": b, "net": RoadNetworkContext.build(ways, ways, data.nodes, [])}


# ─── links ───────────────────────────────────────────────────────────────────

func test_two_ways_ending_at_a_node_are_a_link() -> void:
	var fx := _pair({}, {})
	var net: RoadNetworkContext = fx["net"]
	var other := net.continuation_of(1, 2)
	assert_int(other.size()).is_equal(2)
	assert_int((other[0] as OSMParser.OSMWay).id).is_equal(2)
	assert_bool(other[1]).is_true()


func test_an_intersection_is_not_a_link() -> void:
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0, 0), 2: _node(2, 0, 100), 3: _node(3, 0, 200), 4: _node(4, 50, 100)}
	var ways: Array = [_way(1, [1, 2], {}), _way(2, [2, 3], {}), _way(3, [2, 4], {})]
	var net := RoadNetworkContext.build(ways, ways, data.nodes, [])
	assert_bool(net.continuation_of(1, 2).is_empty()).is_true()


func test_a_way_passing_through_is_not_a_link() -> void:
	var ways: Array = [_way(1, [1, 2, 3], {}), _way(2, [2, 4], {})]
	assert_bool(RoadTransition.find_links(ways, _is_road).is_empty()).is_true()


func test_a_loop_closing_on_itself_is_not_a_link() -> void:
	var ways: Array = [_way(1, [1, 2, 3, 1], {})]
	assert_bool(RoadTransition.find_links(ways, _is_road).is_empty()).is_true()


# ─── plan ────────────────────────────────────────────────────────────────────

func _plan(a_tags: Dictionary, b_tags: Dictionary, wide_is_b: bool = true,
		region: RoadRegion = null, b_reversed: bool = false) -> RoadTransition:
	var fx := _pair(a_tags, b_tags, b_reversed)
	var a: OSMParser.OSMWay = fx["a"]
	var b: OSMParser.OSMWay = fx["b"]
	if wide_is_b:
		# B starts at the shared node (or ends there when reversed).
		return RoadTransition.plan(b, not b_reversed, a, false, region, 50.0)
	return RoadTransition.plan(a, false, b, not b_reversed, region, 50.0)


func test_the_wider_way_flares_out_of_the_narrower() -> void:
	var t := _plan({}, {"lanes": "3"})
	assert_object(t).is_not_null()
	assert_float(t.narrow_width).is_equal_approx(NARROW, 0.01)
	assert_float(t.length).is_equal_approx(42.0, 0.01)
	assert_int(t.narrow_lanes).is_equal(2)


func test_the_narrower_way_does_not_change() -> void:
	assert_object(_plan({}, {"lanes": "3"}, false)).is_null()


func test_equal_roads_need_no_transition() -> void:
	assert_object(_plan({}, {})).is_null()


func test_a_few_decimetres_are_not_a_lane() -> void:
	assert_object(_plan({"width": "7"}, {"width": "7.6"})).is_null()


func test_the_taper_is_cut_to_the_room_the_way_has() -> void:
	var fx := _pair({}, {"lanes": "3"})
	var t := RoadTransition.plan(fx["b"], true, fx["a"], false, null, 20.0)
	assert_float(t.length).is_equal_approx(20.0, 0.01)
	# A way with no room for a useful taper does not get one.
	assert_object(RoadTransition.plan(fx["b"], true, fx["a"], false, null, 4.0)).is_null()


func test_an_added_forward_lane_opens_on_the_right_in_right_hand_traffic() -> void:
	var t := _plan({"lanes": "2"}, {"lanes": "3", "lanes:forward": "2", "lanes:backward": "1"})
	assert_int(t.add_right).is_equal(1)
	assert_int(t.add_left).is_equal(0)


func test_an_added_forward_lane_opens_on_the_left_in_left_hand_traffic() -> void:
	var t := _plan({"lanes": "2"}, {"lanes": "3", "lanes:forward": "2", "lanes:backward": "1"},
		true, RoadRegion.for_style(RoadRegion.DrivingSide.LEFT, RoadRegion.GiveWayStyle.DASHED))
	assert_int(t.add_left).is_equal(1)
	assert_int(t.add_right).is_equal(0)


func test_an_added_backward_lane_opens_on_the_other_side() -> void:
	var t := _plan({"lanes": "2"}, {"lanes": "3", "lanes:forward": "1", "lanes:backward": "2"})
	assert_int(t.add_left).is_equal(1)
	assert_int(t.add_right).is_equal(0)


func test_a_neighbour_running_the_other_way_swaps_the_sides() -> void:
	# The narrow neighbour is digitised against this way, so its forward lane is
	# this way's backward one: only the way's own extra lane counts as added.
	var t := _plan({"lanes": "2"}, {"lanes": "3", "lanes:forward": "2", "lanes:backward": "1"},
		true, null, true)
	# B ends at the node here, so it is the reversed way: its forward lanes (2)
	# now face the neighbour's 1, and the extra one is a forward lane again.
	assert_int(t.add_right + t.add_left).is_equal(1)


func test_widening_with_no_new_lane_flares_without_adding_one() -> void:
	var t := _plan({"width": "7"}, {"width": "9"})
	assert_object(t).is_not_null()
	assert_int(t.add_left + t.add_right).is_equal(0)


func test_a_pavement_that_stops_ramps_down() -> void:
	var t := _plan({"sidewalk": "no"}, {"sidewalk": "both"})
	assert_object(t).is_not_null()
	assert_bool(t.has_sidewalk_drop()).is_true()
	assert_bool(t.sidewalk_drop_left).is_true()
	assert_bool(t.sidewalk_drop_right).is_true()
	assert_bool(t.has_taper()).is_false()


func test_only_the_missing_side_ramps_down() -> void:
	var t := _plan({"sidewalk": "left"}, {"sidewalk": "both"})
	assert_bool(t.sidewalk_drop_right).is_true()
	assert_bool(t.sidewalk_drop_left).is_false()


func test_pavement_sides_follow_the_neighbour_when_it_runs_the_other_way() -> void:
	# A's left kerb is, seen from B (which runs against A), B's right.
	var t := _plan({"sidewalk": "left"}, {"sidewalk": "both"}, true, null, true)
	assert_bool(t.sidewalk_drop_left).is_true()
	assert_bool(t.sidewalk_drop_right).is_false()


func test_a_pavement_the_neighbour_shares_needs_no_ramp() -> void:
	assert_object(_plan({"sidewalk": "both"}, {"sidewalk": "both"})).is_null()


# ─── the curve ───────────────────────────────────────────────────────────────

func _flare() -> RoadTransition:
	var t := RoadTransition.new()
	t.length = 40.0
	t.narrow_width = NARROW
	return t


func test_the_edge_starts_at_the_neighbours_and_ends_at_its_own() -> void:
	var t := _flare()
	assert_float(RoadTransition.half_width_at(5.25, 0.0, 200.0, t, null)).is_equal_approx(3.5, 0.001)
	assert_float(RoadTransition.half_width_at(5.25, 40.0, 200.0, t, null)).is_equal_approx(5.25, 0.001)
	assert_float(RoadTransition.half_width_at(5.25, 120.0, 200.0, t, null)).is_equal_approx(5.25, 0.001)


func test_the_flare_is_an_s_curve() -> void:
	var t := _flare()
	var quarter := RoadTransition.half_width_at(5.25, 10.0, 200.0, t, null)
	var mid := RoadTransition.half_width_at(5.25, 20.0, 200.0, t, null)
	assert_float(mid).is_equal_approx(4.375, 0.001)
	# Eases in: a quarter of the way along it has covered less than a quarter.
	assert_float(quarter - 3.5).is_less(0.25 * 1.75)


func test_the_far_end_flares_the_same_way() -> void:
	var t := _flare()
	assert_float(RoadTransition.half_width_at(5.25, 200.0, 200.0, null, t)).is_equal_approx(3.5, 0.001)
	assert_float(RoadTransition.half_width_at(5.25, 160.0, 200.0, null, t)).is_equal_approx(5.25, 0.001)


func test_a_pavement_ramps_to_nothing() -> void:
	var t := RoadTransition.new()
	t.sidewalk_length = 6.0
	t.sidewalk_drop_left = true
	assert_float(RoadTransition.sidewalk_scale(true, 0.0, 100.0, t, null)).is_equal_approx(0.0, 0.001)
	assert_float(RoadTransition.sidewalk_scale(true, 3.0, 100.0, t, null)).is_equal_approx(0.5, 0.001)
	assert_float(RoadTransition.sidewalk_scale(true, 30.0, 100.0, t, null)).is_equal_approx(1.0, 0.001)
	assert_float(RoadTransition.sidewalk_scale(false, 0.0, 100.0, t, null)).is_equal_approx(1.0, 0.001)


func test_stations_are_laid_through_the_zone_only() -> void:
	var t := _flare()
	var line := PackedVector3Array([Vector3(0, 0, 0), Vector3(0, 0, 100)])
	var out := RoadTransition.densify(line, 0.0, 100.0, t, null)
	assert_float(out[0].z).is_equal(0.0)
	assert_float(out[out.size() - 1].z).is_equal(100.0)
	# Every 2 m up to 40 m, then straight to the far end.
	assert_int(out.size()).is_equal(22)
	assert_float(out[out.size() - 2].z).is_equal_approx(40.0, 0.001)


func test_stations_respect_where_the_span_starts() -> void:
	var t := _flare()
	var line := PackedVector3Array([Vector3(0, 0, 30), Vector3(0, 0, 100)])
	var out := RoadTransition.densify(line, 30.0, 100.0, t, null)
	assert_float(out[1].z).is_equal_approx(32.0, 0.001)
	assert_float(out[out.size() - 2].z).is_equal_approx(40.0, 0.001)


func test_stations_leave_a_plain_road_alone() -> void:
	var line := PackedVector3Array([Vector3(0, 0, 0), Vector3(0, 0, 100)])
	assert_int(RoadTransition.densify(line, 0.0, 100.0, null, null).size()).is_equal(2)


# ─── geometry ────────────────────────────────────────────────────────────────

## X extent of the mesh's vertices within `band` metres of `z`.
func _width_near(mesh: Mesh, z: float, band: float = 0.6) -> float:
	var mdt := MeshDataTool.new()
	if mdt.create_from_surface(mesh, 0) != OK:
		return -1.0
	var lo := INF
	var hi := -INF
	for vi: int in range(mdt.get_vertex_count()):
		var v := mdt.get_vertex(vi)
		if absf(v.z - z) <= band:
			lo = minf(lo, v.x)
			hi = maxf(hi, v.x)
	return hi - lo


func _build(fx: Dictionary, which: String) -> MeshInstance3D:
	var builder := OSMWayBuilder.new()
	builder.network = fx["net"]
	return builder.build_road(fx[which], fx["data"])


func test_the_wider_ribbon_meets_the_narrow_one_edge_to_edge() -> void:
	var fx := _pair({}, {"lanes": "3"})
	var narrow := _build(fx, "a")
	var wide := _build(fx, "b")
	var at_node_narrow := _width_near(narrow.mesh, 100.0)
	var at_node_wide := _width_near(wide.mesh, 100.0)
	narrow.free()
	wide.free()
	assert_float(at_node_narrow).is_equal_approx(NARROW, 0.01)
	assert_float(at_node_wide) \
		.override_failure_message("the flare must start as wide as its neighbour, got %.2f" % at_node_wide) \
		.is_equal_approx(NARROW, 0.01)


func test_the_wider_ribbon_reaches_full_width_after_the_taper() -> void:
	var fx := _pair({}, {"lanes": "3"})
	var wide := _build(fx, "b")
	var mid := _width_near(wide.mesh, 120.0)
	var full := _width_near(wide.mesh, 142.0)
	var beyond := _width_near(wide.mesh, 200.0)
	wide.free()
	var s := RoadTransition.smooth(20.0 / 42.0)
	assert_float(mid).is_equal_approx(NARROW + (WIDE - NARROW) * s, 0.05)
	assert_float(full).is_equal_approx(WIDE, 0.01)
	assert_float(beyond).is_equal_approx(WIDE, 0.01)


func test_there_is_no_square_step_at_the_node() -> void:
	# Along the flared edge no two neighbouring stations jump by more than the
	# slope of the curve allows, which is what a 90° step would break.
	var fx := _pair({}, {"lanes": "3"})
	var wide := _build(fx, "b")
	var previous := _width_near(wide.mesh, 100.0)
	var worst := 0.0
	var z := 102.0
	while z <= 140.0:
		var w := _width_near(wide.mesh, z)
		worst = maxf(worst, absf(w - previous))
		previous = w
		z += 2.0
	wide.free()
	assert_float(worst) \
		.override_failure_message("edge jumped %.2f m between stations" % worst) \
		.is_less(0.4)


func test_the_flare_works_for_a_neighbour_digitised_the_other_way() -> void:
	var fx := _pair({}, {"lanes": "3"}, true)
	var wide := _build(fx, "b")
	var at_node := _width_near(wide.mesh, 100.0)
	var far := _width_near(wide.mesh, 142.0)
	wide.free()
	assert_float(at_node).is_equal_approx(NARROW, 0.01)
	assert_float(far).is_equal_approx(WIDE, 0.01)


func test_a_wide_way_ending_in_a_narrow_one_flares_at_its_far_end() -> void:
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0.0, 0.0), 2: _node(2, 0.0, 100.0), 3: _node(3, 0.0, 200.0)}
	var a := _way(1, [1, 2], {"lanes": "3"})
	var b := _way(2, [2, 3], {})
	data.ways = {1: a, 2: b}
	var ways: Array = [a, b]
	var builder := OSMWayBuilder.new()
	builder.network = RoadNetworkContext.build(ways, ways, data.nodes, [])
	var mi := builder.build_road(a, data)
	var at_node := _width_near(mi.mesh, 100.0)
	var before := _width_near(mi.mesh, 58.0)
	mi.free()
	assert_float(at_node).is_equal_approx(NARROW, 0.01)
	assert_float(before).is_equal_approx(WIDE, 0.01)


func test_without_a_network_roads_keep_their_width() -> void:
	var fx := _pair({}, {"lanes": "3"})
	var builder := OSMWayBuilder.new()
	var mi := builder.build_road(fx["b"], fx["data"])
	var at_node := _width_near(mi.mesh, 100.0)
	mi.free()
	assert_float(at_node).is_equal_approx(WIDE, 0.01)


func test_a_pavement_that_stops_narrows_to_a_point() -> void:
	var fx := _pair({"sidewalk": "no"}, {"sidewalk": "both"})
	var b := _build(fx, "b")
	var mdt := MeshDataTool.new()
	assert_int(b.mesh.get_surface_count()).is_equal(2)
	assert_int(mdt.create_from_surface(b.mesh, 1)).is_equal(OK)
	var near_x := 0.0
	var far_x := 0.0
	for vi: int in range(mdt.get_vertex_count()):
		var v := mdt.get_vertex(vi)
		if v.z < 100.5:
			near_x = maxf(near_x, absf(v.x))
		elif v.z > 105.5 and v.z < 150.0:
			far_x = maxf(far_x, absf(v.x))
	b.free()
	# At the stop the pavement closes up on the carriageway edge (3.5 m out);
	# once ramped up it stands a full 1.8 m beyond it.
	assert_float(near_x) \
		.override_failure_message("pavement must close up at the node, got %.2f" % near_x) \
		.is_less(3.6)
	assert_float(far_x).is_equal_approx(3.5 + 1.8, 0.05)


# ─── material ────────────────────────────────────────────────────────────────

func test_the_taper_reaches_the_shader() -> void:
	var t := _flare()
	t.narrow_lanes = 2
	t.narrow_divider = 1
	t.add_right = 1
	var spec := RoadLaneSpec.from_tags("residential", {"lanes": "3"})
	var mat := RoadMaterialFactory.create_road_material(
		"residential", Color.GRAY, spec, WIDE, 200.0, null, false, t, null) as ShaderMaterial
	var a: Vector4 = mat.get_shader_parameter("taper_start_a")
	var b: Vector4 = mat.get_shader_parameter("taper_start_b")
	assert_float(a.x).is_equal(40.0)
	assert_float(a.y).is_equal(NARROW)
	assert_float(a.z).is_equal(2.0)
	assert_float(b.y).is_equal(1.0)
	assert_float(mat.get_shader_parameter("divider_index")).is_equal(1.0)
