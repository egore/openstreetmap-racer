extends GdUnitTestSuite

## Unit tests for TrafficRoadNetwork, the drivable-road graph the traffic system
## routes AI cars along.
##
## The network turns parsed OSM ways into a flat list of drivable roads carrying
## a width and a width-scaled car capacity. These tests pin the contract the
## spawner relies on:
##
##   1. Only drivable highway=* ways become roads (footways/cycleways/areas out).
##   2. Width comes from the highway class, overridable by lanes/width tags,
##      matching how the road *mesh* is drawn so cars sit on the asphalt.
##   3. Capacity scales with BOTH length and width — the "larger street = more
##      cars" rule the feature is built around.
##   4. Degenerate ways (single node, missing nodes) are dropped, not crashed on.

const TrafficRoadNetwork := preload("res://scripts/traffic/traffic_road_network.gd")
const OSMParser := preload("res://scripts/osm_parser.gd")


# ─── Fixtures ────────────────────────────────────────────────────────────────

## Build an OSMData with a straight highway way of the given type running along
## +X for `length` meters (two nodes). Extra tags merge onto the way.
func _data_with_road(highway_type: String, length: float, extra: Dictionary = {}) -> OSMParser.OSMData:
	var data := OSMParser.OSMData.new()
	var n0 := OSMParser.OSMNode.new()
	n0.id = 1
	n0.local_pos = Vector3(0, 0, 0)
	var n1 := OSMParser.OSMNode.new()
	n1.id = 2
	n1.local_pos = Vector3(length, 0, 0)
	data.nodes[1] = n0
	data.nodes[2] = n1

	var way := OSMParser.OSMWay.new()
	way.id = 100
	way.node_ids = [1, 2]
	way.tags = {"highway": highway_type}
	for k: String in extra:
		way.tags[k] = extra[k]
	data.ways[100] = way
	return data


func _first_road(data: OSMParser.OSMData) -> TrafficRoadNetwork.Road:
	var net := TrafficRoadNetwork.new()
	net.build(data)
	var roads := net.get_roads()
	return roads[0] if roads.size() > 0 else null


# ─── Drivability filtering ───────────────────────────────────────────────────

func test_drivable_road_becomes_a_road() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("residential", 100.0))
	assert_int(net.road_count()).is_equal(1)


func test_footway_is_not_drivable() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("footway", 100.0))
	assert_int(net.road_count()).is_equal(0)


func test_cycleway_and_path_excluded() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("cycleway", 100.0))
	assert_int(net.road_count()).is_equal(0)
	net.build(_data_with_road("path", 100.0))
	assert_int(net.road_count()).is_equal(0)


func test_area_highway_excluded() -> void:
	# A pedestrian plaza polygon (area=yes) is not a line to drive down.
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("pedestrian", 100.0, {"area": "yes"}))
	assert_int(net.road_count()).is_equal(0)


func test_non_highway_way_ignored() -> void:
	var data := OSMParser.OSMData.new()
	var way := OSMParser.OSMWay.new()
	way.id = 1
	way.node_ids = [1, 2]
	way.tags = {"building": "yes"}
	data.ways[1] = way
	var net := TrafficRoadNetwork.new()
	net.build(data)
	assert_int(net.road_count()).is_equal(0)


# ─── Width resolution ────────────────────────────────────────────────────────

func test_width_from_highway_type() -> void:
	var road := _first_road(_data_with_road("primary", 100.0))
	assert_float(road.width).is_equal_approx(8.0, 0.001)


func test_lanes_tag_overrides_width() -> void:
	var road := _first_road(_data_with_road("residential", 100.0, {"lanes": "4"}))
	assert_float(road.width).is_equal_approx(4 * 3.5, 0.001)


func test_explicit_width_tag_wins() -> void:
	var road := _first_road(_data_with_road("residential", 100.0, {"width": "15"}))
	assert_float(road.width).is_equal_approx(15.0, 0.001)


# ─── One-way detection ───────────────────────────────────────────────────────

func test_oneway_yes_is_one_way() -> void:
	var road := _first_road(_data_with_road("primary", 100.0, {"oneway": "yes"}))
	assert_bool(road.one_way).is_true()


func test_default_is_two_way() -> void:
	var road := _first_road(_data_with_road("primary", 100.0))
	assert_bool(road.one_way).is_false()


# ─── Capacity: the "bigger street = more cars" rule ──────────────────────────

func test_capacity_grows_with_length() -> void:
	var short_road := _first_road(_data_with_road("primary", 100.0))
	var long_road := _first_road(_data_with_road("primary", 400.0))
	assert_int(long_road.capacity).is_greater(short_road.capacity)


func test_wider_road_has_more_capacity_at_same_length() -> void:
	# Same length, wider class → more cars. This is the core feature contract.
	var residential := _first_road(_data_with_road("residential", 300.0))  # width 5
	var motorway := _first_road(_data_with_road("motorway", 300.0))        # width 12
	assert_int(motorway.capacity).is_greater(residential.capacity)


func test_capacity_pure_function_matches_lanes() -> void:
	# capacity_for is pure: a 2-lane-worth road (7 m ≈ 2 lanes) over 180 m should
	# hold about twice a 1-lane (3.5 m) road of the same length.
	var one_lane := TrafficRoadNetwork.capacity_for(180.0, 3.5)
	var two_lane := TrafficRoadNetwork.capacity_for(180.0, 7.0)
	assert_int(two_lane).is_greater(one_lane)


func test_tiny_width_yields_zero_capacity() -> void:
	assert_int(TrafficRoadNetwork.capacity_for(1000.0, 1.0)).is_equal(0)


func test_zero_length_yields_zero_capacity() -> void:
	assert_int(TrafficRoadNetwork.capacity_for(0.0, 8.0)).is_equal(0)


# ─── Degenerate input ────────────────────────────────────────────────────────

func test_single_node_way_dropped() -> void:
	var data := OSMParser.OSMData.new()
	var n := OSMParser.OSMNode.new()
	n.id = 1
	data.nodes[1] = n
	var way := OSMParser.OSMWay.new()
	way.id = 1
	way.node_ids = [1]
	way.tags = {"highway": "residential"}
	data.ways[1] = way
	var net := TrafficRoadNetwork.new()
	net.build(data)
	assert_int(net.road_count()).is_equal(0)


func test_missing_node_refs_dropped() -> void:
	# Way references nodes that aren't in the dataset → fewer than 2 points.
	var data := OSMParser.OSMData.new()
	var way := OSMParser.OSMWay.new()
	way.id = 1
	way.node_ids = [99, 98]
	way.tags = {"highway": "residential"}
	data.ways[1] = way
	var net := TrafficRoadNetwork.new()
	net.build(data)
	assert_int(net.road_count()).is_equal(0)


func test_build_null_data_is_empty() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(null)
	assert_int(net.road_count()).is_equal(0)


func test_total_capacity_sums_roads() -> void:
	var data := _data_with_road("primary", 400.0)
	# Add a second drivable road.
	var n2 := OSMParser.OSMNode.new()
	n2.id = 3
	n2.local_pos = Vector3(0, 0, 300)
	data.nodes[3] = n2
	var way2 := OSMParser.OSMWay.new()
	way2.id = 101
	way2.node_ids = [1, 3]
	way2.tags = {"highway": "residential"}
	data.ways[101] = way2

	var net := TrafficRoadNetwork.new()
	net.build(data)
	var sum := 0
	for r: TrafficRoadNetwork.Road in net.get_roads():
		sum += r.capacity
	assert_int(net.total_capacity()).is_equal(sum)


# ─── Nearest point (player spawn) ────────────────────────────────────────────

func test_nearest_point_projects_onto_the_centreline() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("residential", 100.0))
	var hit := net.nearest_point(Vector3(30, 5, 12))
	assert_vector(hit["position"]).is_equal_approx(Vector3(30, 0, 0), Vector3.ONE * 0.001)
	assert_vector(hit["direction"]).is_equal_approx(Vector3.RIGHT, Vector3.ONE * 0.001)


func test_nearest_point_clamps_to_the_road_ends() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("residential", 100.0))
	var hit := net.nearest_point(Vector3(-40, 0, 3))
	assert_vector(hit["position"]).is_equal_approx(Vector3.ZERO, Vector3.ONE * 0.001)


func test_nearest_point_skips_roads_narrower_than_asked() -> void:
	var net := TrafficRoadNetwork.new()
	net.build(_data_with_road("service", 100.0))
	assert_bool(net.nearest_point(Vector3.ZERO, 4.0).is_empty()).is_true()
	assert_bool(net.nearest_point(Vector3.ZERO).is_empty()).is_false()


func test_nearest_point_on_empty_network_is_empty() -> void:
	assert_bool(TrafficRoadNetwork.new().nearest_point(Vector3.ZERO).is_empty()).is_true()


func test_cars_drive_the_rounded_centreline() -> void:
	# The visible road rounds its corners (RoadCentreline); a car following the
	# raw node polyline would cut across the verge on the outside of the bend.
	var data := _data_with_road("residential", 40.0)
	var corner := OSMParser.OSMNode.new()
	corner.id = 3
	corner.local_pos = Vector3(40, 0, 40)
	data.nodes[3] = corner
	data.ways[100].node_ids = [1, 2, 3] as Array[int]
	var road := _first_road(data)
	assert_object(road).is_not_null()
	if road == null:
		return
	assert_int(road.points.size()).is_greater(3)
	for p: Vector3 in road.points:
		assert_bool(p.x <= 40.0001 and p.z >= -0.0001) \
			.override_failure_message("(%.2f, %.2f) left the corner" % [p.x, p.z]) \
			.is_true()
	assert_float(road.length).is_less(80.0)


# ─── Bridges and tunnels ─────────────────────────────────────────────────────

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
	w.tags = tags
	return w


func test_tunnel_road_carries_no_traffic() -> void:
	# A tunnel is not drawn, so a car on it would be driving across open ground.
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0, 0), 2: _node(2, 200, 0)}
	data.ways = {1: _way(1, [1, 2], {"highway": "primary", "tunnel": "yes", "layer": "-1"})}
	var net := TrafficRoadNetwork.new()
	net.build(data)
	assert_int(net.road_count()).is_equal(0)


func test_cars_drive_on_the_deck_of_a_bridge_not_under_it() -> void:
	# Over a road below: the deck is 5 m up in the middle, and the route the cars
	# follow has to be too.
	var data := OSMParser.OSMData.new()
	data.nodes = {
		1: _node(1, -120, 0), 2: _node(2, 120, 0), 3: _node(3, 0, -60), 4: _node(4, 0, 60)}
	data.ways = {
		1: _way(1, [1, 2], {"highway": "primary", "bridge": "yes", "layer": "1"}),
		2: _way(2, [3, 4], {"highway": "primary"})}
	var net := TrafficRoadNetwork.new()
	net.build(data)
	var deck: TrafficRoadNetwork.Road = null
	for road: TrafficRoadNetwork.Road in net.get_roads():
		if road.way_id == 1:
			deck = road
	assert_object(deck).is_not_null()
	if deck == null:
		return
	var top := 0.0
	for p: Vector3 in deck.points:
		top = maxf(top, p.y)
	assert_float(top) \
		.override_failure_message("the route over a bridge must follow its deck") \
		.is_greater_equal(4.9)
	assert_float(deck.points[0].y).is_equal_approx(0.0, 0.05)


func test_a_bridge_route_is_dense_enough_to_show_the_deck() -> void:
	# Two nodes 240 m apart would otherwise be a straight line, hump and all.
	var data := OSMParser.OSMData.new()
	data.nodes = {1: _node(1, 0, 0), 2: _node(2, 240, 0)}
	data.ways = {1: _way(1, [1, 2], {"highway": "primary", "bridge": "yes", "layer": "1"})}
	var net := TrafficRoadNetwork.new()
	net.build(data)
	assert_int(net.get_roads()[0].points.size()).is_greater(10)


func _overpass_net() -> TrafficRoadNetwork:
	var data := OSMParser.OSMData.new()
	data.nodes = {
		1: _node(1, -120, 0), 2: _node(2, 120, 0), 3: _node(3, 0, -60), 4: _node(4, 0, 60)}
	data.ways = {
		1: _way(1, [1, 2], {"highway": "primary", "bridge": "yes", "layer": "1"}),
		2: _way(2, [3, 4], {"highway": "primary"})}
	var net := TrafficRoadNetwork.new()
	net.build(data)
	return net


func test_a_car_on_the_deck_is_given_the_deck_height() -> void:
	var net := _overpass_net()
	assert_float(net.deck_height_at(0.0, 0.0, 5.0)).is_equal_approx(5.0, 0.2)


func test_a_car_under_the_bridge_is_not_put_on_its_deck() -> void:
	# The road below shares the deck's x/z; only its own height tells them apart.
	var net := _overpass_net()
	assert_bool(is_nan(net.deck_height_at(0.0, 0.0, 0.0))).is_true()


func test_beside_the_deck_there_is_no_deck() -> void:
	var net := _overpass_net()
	assert_bool(is_nan(net.deck_height_at(0.0, 30.0, 5.0))).is_true()
