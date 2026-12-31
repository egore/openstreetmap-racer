extends GdUnitTestSuite

## A road gaining or losing a lane in the travel direction (two to three, three to
## two). A car keeps its lane counted from the kerb on its right; a lane the next
## road lacks is dropped to the nearest one it has. Either way the car's line has
## to stay continuous across the junction and keep to a lane's width of the road.

const OSMParser := preload("res://scripts/osm_parser.gd")

const WEST := 1
const JOIN := 2
const EAST := 3


func _add_node(data: OSMParser.OSMData, id: int, pos: Vector3) -> void:
	var n := OSMParser.OSMNode.new()
	n.id = id
	n.local_pos = pos
	data.nodes[id] = n


func _add_way(data: OSMParser.OSMData, id: int, node_ids: Array[int], tags: Dictionary) -> void:
	var way := OSMParser.OSMWay.new()
	way.id = id
	way.node_ids = node_ids
	way.tags = tags
	data.ways[id] = way


## A one-way road running east that has `before` lanes up to the origin and `after`
## lanes beyond it.
func _roads(before: int, after: int) -> Array[TrafficRoadNetwork.Road]:
	var data := OSMParser.OSMData.new()
	_add_node(data, WEST, Vector3(-150, 0, 0))
	_add_node(data, JOIN, Vector3.ZERO)
	_add_node(data, EAST, Vector3(150, 0, 0))
	_add_way(data, 10, [WEST, JOIN], {"highway": "primary", "oneway": "yes", "lanes": str(before)})
	_add_way(data, 20, [JOIN, EAST], {"highway": "primary", "oneway": "yes", "lanes": str(after)})
	var net := TrafficRoadNetwork.new()
	net.build(data)
	var out: Array[TrafficRoadNetwork.Road] = []
	for way_id: int in [10, 20]:
		for road: TrafficRoadNetwork.Road in net.get_roads():
			if road.way_id == way_id:
				out.append(road)
	return out


## Z of the lane the car steers along, at the junction, as it leaves `a` for `b`.
func _z_at_junction(a: TrafficRoadNetwork.Road, b: TrafficRoadNetwork.Road, lane: int) -> Array[float]:
	var cont := TrafficRoadNetwork.Continuation.new(b, false)
	var meet := TrafficRoadNetwork.junction_lane_offset(a, true, cont, lane)
	var leaving := TrafficCar._lane_of(a.points, TrafficRoadNetwork.lane_offset(a, lane), NAN, meet)
	var entering := TrafficCar._lane_of(b.points, TrafficRoadNetwork.lane_offset(b, lane), meet, NAN)
	return [leaving[leaving.size() - 1].z, entering[0].z]


func test_two_to_three_lanes_every_lane_meets_its_own_continuation() -> void:
	var roads := _roads(2, 3)
	for lane: int in range(2):
		var z := _z_at_junction(roads[0], roads[1], lane)
		assert_float(z[0]).is_equal_approx(z[1], 0.01)


func test_three_to_two_lanes_every_lane_meets_its_own_continuation() -> void:
	var roads := _roads(3, 2)
	for lane: int in range(3):
		var z := _z_at_junction(roads[0], roads[1], lane)
		assert_float(z[0]).is_equal_approx(z[1], 0.01)


func test_two_to_three_lanes_keeps_the_cars_in_different_lanes() -> void:
	var roads := _roads(2, 3)
	var right := _z_at_junction(roads[0], roads[1], 0)[0]
	var left := _z_at_junction(roads[0], roads[1], 1)[0]
	assert_float(right - left).is_greater(2.0)


func test_the_lane_the_narrower_road_lacks_merges_into_its_leftmost() -> void:
	var roads := _roads(3, 2)
	var dropped := _z_at_junction(roads[0], roads[1], 2)[0]
	var leftmost := _z_at_junction(roads[0], roads[1], 1)[0]
	assert_float(absf(dropped - leftmost)).is_less(TrafficLane.LANE_SLIDE)
	assert_float(TrafficRoadNetwork.lane_offset(roads[1], 2)).is_equal_approx(
		TrafficRoadNetwork.lane_offset(roads[1], 1), 0.001)


func test_the_lane_follows_the_road_when_it_stays_inside_the_asphalt() -> void:
	for pair: Array in [[2, 3], [3, 2]]:
		var roads := _roads(pair[0], pair[1])
		for lane: int in range(pair[0]):
			var cont := TrafficRoadNetwork.Continuation.new(roads[1], false)
			var meet := TrafficRoadNetwork.junction_lane_offset(roads[0], true, cont, lane)
			var limit := minf(roads[0].width, roads[1].width) * 0.5
			assert_float(absf(meet)).is_less(limit)
