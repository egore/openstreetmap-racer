extends GdUnitTestSuite

## Bridges and their approaches as the way builder lays them: the deck at the
## height RoadElevation plans for it, ramps up to a high bridge end that are solid,
## and the terrain the whole thing is anchored to.

const OSMParser := preload("res://scripts/osm_parser.gd")
const OSMWayBuilder := preload("res://scripts/osm_way_builder.gd")
const RoadNetworkContext := preload("res://scripts/road_network_context.gd")


## A terrain with one 6 m hill centred on x = 200, standing in for a DEM.
class HillTerrain extends HeightProvider:
	func is_ready() -> bool:
		return true

	func sample_mesh_height(x: float, _z: float) -> float:
		return 6.0 * exp(-pow((x - 200.0) / 50.0, 2.0))

	func sample_local_xz(x: float, z: float) -> float:
		return sample_mesh_height(x, z)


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
	w.tags = {"sidewalk": "no"}
	w.tags.merge(tags, true)
	return w


## Vertex heights of the road surface whose x lies in [x0, x1]: Vector2(min, max).
func _y_range(mi: MeshInstance3D, x0: float, x1: float) -> Vector2:
	var mdt := MeshDataTool.new()
	assert_int(mdt.create_from_surface(mi.mesh, 0)).is_equal(OK)
	var lo := INF
	var hi := -INF
	for vi: int in range(mdt.get_vertex_count()):
		var v := mdt.get_vertex(vi)
		if v.x < x0 or v.x > x1:
			continue
		lo = minf(lo, v.y)
		hi = maxf(hi, v.y)
	return Vector2(lo, hi)


# ─── A bridge over a hill ────────────────────────────────────────────────────

func _hill_bridge() -> MeshInstance3D:
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0.0, 0.0), 2: _node(2, 400.0, 0.0)}
	var way := _way(1, [1, 2], {"highway": "primary", "bridge": "yes", "layer": "1"})
	data.ways = {1: way}
	var builder := OSMWayBuilder.new()
	var terrain := HillTerrain.new()
	builder.height_provider = terrain
	builder.terrain_grid_step = 6.25
	return builder.build_road(way, data)


func test_a_bridge_rides_over_the_hill_it_spans() -> void:
	var mi := _hill_bridge()
	assert_object(mi).is_not_null()
	if mi == null:
		return
	var crest := _y_range(mi, 195.0, 205.0)
	mi.free()
	assert_float(crest.x) \
		.override_failure_message("the deck must clear the top of the hill") \
		.is_greater_equal(6.9)


func test_a_bridge_meets_the_ground_at_both_ends() -> void:
	var mi := _hill_bridge()
	if mi == null:
		return
	var start := _y_range(mi, -0.5, 0.5)
	var finish := _y_range(mi, 399.5, 400.5)
	mi.free()
	# The road skin is 2 cm; the ground there is ~0, so no step.
	assert_float(start.y).is_less(0.1)
	assert_float(finish.y).is_less(0.1)


func test_the_deck_never_climbs_faster_than_the_grade_limit() -> void:
	# Draped on this hill the road would rise 6 m in 50 m; the deck takes the long
	# way up, at no more than the grade a road can be built to.
	var mi := _hill_bridge()
	if mi == null:
		return
	var mdt := MeshDataTool.new()
	assert_int(mdt.create_from_surface(mi.mesh, 0)).is_equal(OK)
	var edge := {}
	var min_z := INF
	for vi: int in range(mdt.get_vertex_count()):
		min_z = minf(min_z, mdt.get_vertex(vi).z)
	for vi: int in range(mdt.get_vertex_count()):
		var v := mdt.get_vertex(vi)
		if absf(v.z - min_z) < 0.01:
			edge[snappedf(v.x, 0.01)] = v.y
	mi.free()
	var xs: Array = edge.keys()
	xs.sort()
	var worst := 0.0
	for i: int in range(xs.size() - 1):
		var run: float = xs[i + 1] - xs[i]
		if run > 0.5:
			worst = maxf(worst, absf(edge[xs[i + 1]] - edge[xs[i]]) / run)
	assert_float(worst).is_less_equal(0.075)


# ─── An overpass and its approaches ──────────────────────────────────────────

func _overpass() -> Dictionary:
	# A 40 m overpass of a crossing road, with 200 m of road either side of it.
	var data := OSMParser.OSMData.new()
	data.nodes = {
		1: _node(1, -240, 0), 2: _node(2, -20, 0), 3: _node(3, 20, 0), 4: _node(4, 240, 0),
		5: _node(5, 0, -40), 6: _node(6, 0, 40)}
	data.ways = {
		1: _way(1, [1, 2], {"highway": "primary"}),
		2: _way(2, [2, 3], {"highway": "primary", "bridge": "yes", "layer": "1"}),
		3: _way(3, [3, 4], {"highway": "primary"}),
		4: _way(4, [5, 6], {"highway": "primary"})}
	var ways: Array = data.ways.values()
	var builder := OSMWayBuilder.new()
	builder.network = RoadNetworkContext.build(ways, ways, data.nodes, [])
	return {"data": data, "builder": builder}


func test_the_road_climbs_to_meet_the_overpass() -> void:
	var fx := _overpass()
	var data: OSMParser.OSMData = fx["data"]
	var builder: OSMWayBuilder = fx["builder"]
	var mi := builder.build_road(data.ways[1], data)
	assert_object(mi).is_not_null()
	if mi == null:
		return
	var far := _y_range(mi, -240.0, -230.0)
	var near := _y_range(mi, -25.0, -19.0)
	mi.free()
	assert_float(far.y).override_failure_message("ramp starts on the ground").is_less(0.1)
	assert_float(near.y) \
		.override_failure_message("ramp reaches the bridge end's height") \
		.is_greater_equal(3.0)


func test_the_ramp_is_an_embankment_with_a_solid_body() -> void:
	var fx := _overpass()
	var data: OSMParser.OSMData = fx["data"]
	var builder: OSMWayBuilder = fx["builder"]
	var mi := builder.build_road(data.ways[1], data)
	if mi == null:
		return
	var body := mi.get_node_or_null("Structure/Collision")
	var has_body := body != null
	var deepest := INF
	if body != null:
		for col: Node in body.get_children():
			var shape := (col as CollisionShape3D).shape as ConvexPolygonShape3D
			for p: Vector3 in shape.points:
				deepest = minf(deepest, p.y)
	mi.free()
	assert_bool(has_body).override_failure_message("a ramp needs a body").is_true()
	assert_float(deepest).override_failure_message("a ramp must be solid to the ground").is_less(0.0)


func test_the_bridge_and_its_approach_agree_where_they_meet() -> void:
	var fx := _overpass()
	var data: OSMParser.OSMData = fx["data"]
	var builder: OSMWayBuilder = fx["builder"]
	var approach := builder.build_road(data.ways[1], data)
	var bridge := builder.build_road(data.ways[2], data)
	if approach == null or bridge == null:
		return
	var a := _y_range(approach, -21.0, -19.0)
	var b := _y_range(bridge, -21.0, -19.0)
	approach.free()
	bridge.free()
	assert_float(a.y).is_equal_approx(b.x, 0.15)


func test_a_ramp_on_the_flat_is_not_lifted_where_it_does_not_need_to_be() -> void:
	var fx := _overpass()
	var data: OSMParser.OSMData = fx["data"]
	var builder: OSMWayBuilder = fx["builder"]
	var mi := builder.build_road(data.ways[3], data)
	if mi == null:
		return
	var far := _y_range(mi, 200.0, 240.0)
	mi.free()
	assert_float(far.y).is_less(0.1)


# ─── A skyway over a street ──────────────────────────────────────────────────

func test_a_skyway_is_laid_overhead_without_a_collider() -> void:
	var data := OSMParser.OSMData.new()
	data.nodes = {
		1: _node(1, -15, 0), 2: _node(2, 15, 0), 3: _node(3, 0, -60), 4: _node(4, 0, 60)}
	data.ways = {
		1: _way(1, [1, 2], {"highway": "footway", "bridge": "covered", "layer": "1"}),
		2: _way(2, [3, 4], {"highway": "primary"})}
	var ways: Array = data.ways.values()
	var builder := OSMWayBuilder.new()
	builder.network = RoadNetworkContext.build(ways, ways, data.nodes, [])
	var mi := builder.build_road(data.ways[1], data)
	assert_object(mi).is_not_null()
	if mi == null:
		return
	var span := _y_range(mi, -15.0, 15.0)
	var bodies := mi.find_children("*", "StaticBody3D", true, false).size()
	mi.free()
	assert_float(span.x).override_failure_message("the whole skyway is a storey up") \
		.is_greater_equal(5.9)
	assert_int(bodies).override_failure_message("cars drive underneath").is_equal(0)


# ─── Piers keep out of the roads below ───────────────────────────────────────

## Centres (XZ) of the pier colliders under a built bridge: the tall, narrow
## shapes, as opposed to the thin deck slabs and the parapets along the edges.
func _pier_centres(mi: MeshInstance3D) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for body: Node in mi.find_children("*", "StaticBody3D", true, false):
		for col: Node in body.get_children():
			var shape := (col as CollisionShape3D).shape as ConvexPolygonShape3D
			if shape == null:
				continue
			var box := AABB(shape.points[0], Vector3.ZERO)
			for p: Vector3 in shape.points:
				box = box.expand(p)
			if box.size.y > 2.0 and box.size.x < 4.0 and box.size.z < 4.0:
				out.append(Vector2(box.get_center().x, box.get_center().z))
	return out


func test_no_pier_stands_in_a_road_below() -> void:
	# A long viaduct over three parallel streets: the deck is high enough for
	# piers along its whole length, but none may stand in a carriageway.
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, -150, 0), 2: _node(2, 150, 0)}
	var ways := {1: _way(1, [1, 2], {"highway": "primary", "bridge": "yes", "layer": "1"})}
	var street_x := [-90.0, -42.0, 6.0, 54.0, 102.0]
	for i: int in street_x.size():
		var a := 10 + i * 2
		data.nodes[a] = _node(a, street_x[i], -60)
		data.nodes[a + 1] = _node(a + 1, street_x[i], 60)
		ways[a] = _way(a, [a, a + 1], {"highway": "primary"})
	data.ways = ways
	var all: Array = data.ways.values()
	var builder := OSMWayBuilder.new()
	builder.network = RoadNetworkContext.build(all, all, data.nodes, [])
	var mi := builder.build_road(data.ways[1], data)
	assert_object(mi).is_not_null()
	if mi == null:
		return
	var piers := _pier_centres(mi)
	mi.free()
	assert_int(piers.size()).override_failure_message("the viaduct stands on piers") \
		.is_greater(3)
	var half_street := RoadProfile.width_for(data.ways[10]) * 0.5
	for pier: Vector2 in piers:
		for x: float in street_x:
			assert_float(absf(pier.x - x)) \
				.override_failure_message("pier at x=%.1f stands in the street at x=%.0f" % [pier.x, x]) \
				.is_greater(half_street)
