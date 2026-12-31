extends GdUnitTestSuite

## Where one-way carriageways run into a two-way road, as at a motorway exit: the
## off-ramp and the on-ramp are separate one-way ways that meet the two-way ramp at
## one node, and for their last metres their centrelines are less than a car apart.
## Each lane has to leave the other room, or the two cars each find the other in
## their way and neither moves.

const OSMParser := preload("res://scripts/osm_parser.gd")

## Closest two oncoming cars' footprints can be before they count as in each
## other's way: both half widths and the avoidance margin.
const CLEARANCE := 2.0 * 0.9 + TrafficAvoidance.MARGIN

const FORK := 1
const OFF_RAMP_START := 2
const ON_RAMP_END := 3
const STEM_END := 4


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


## A ramp fork at the origin: the two-way stem runs west, the one-way off-ramp
## comes in from the east-north-east (the exiting car's right is -Z) and the
## one-way on-ramp leaves to the east, about 10 degrees apart.
func _fork() -> TrafficRoadNetwork:
	var data := OSMParser.OSMData.new()
	_add_node(data, FORK, Vector3.ZERO)
	_add_node(data, OFF_RAMP_START, Vector3(150, 0, -30))
	_add_node(data, ON_RAMP_END, Vector3(150, 0, 5))
	_add_node(data, STEM_END, Vector3(-120, 0, 10))
	_add_way(data, 10, [OFF_RAMP_START, FORK], {"highway": "motorway_link", "oneway": "yes"})
	_add_way(data, 20, [FORK, ON_RAMP_END], {"highway": "motorway_link", "oneway": "yes"})
	_add_way(data, 30, [FORK, STEM_END], {"highway": "motorway_link", "oneway": "no", "lanes": "2"})
	var net := TrafficRoadNetwork.new()
	net.build(data)
	return net


func _road(net: TrafficRoadNetwork, way_id: int) -> TrafficRoadNetwork.Road:
	for road: TrafficRoadNetwork.Road in net.get_roads():
		if road.way_id == way_id:
			return road
	return null


func _reversed(points: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i: int in range(points.size() - 1, -1, -1):
		out.append(points[i])
	return out


## Smallest distance between two lanes, over the first `reach` metres of each
## measured from the fork.
func _closest(a: PackedVector3Array, b: PackedVector3Array, reach: float) -> float:
	var best := INF
	var d := 0.0
	while d <= reach:
		var p := TrafficLane.point_at(a, d)
		var e := 0.0
		while e <= reach:
			var q := TrafficLane.point_at(b, e)
			best = minf(best, Vector2(p.x - q.x, p.z - q.z).length())
			e += 0.5
		d += 0.5
	return best


func test_exit_and_entry_lanes_keep_a_car_apart_where_the_ramps_meet() -> void:
	var net := _fork()
	var off_ramp := _road(net, 10)
	var on_ramp := _road(net, 20)
	var stem := _road(net, 30)

	var exiting := TrafficRoadNetwork.Continuation.new(stem, false)
	var entering := TrafficRoadNetwork.Continuation.new(on_ramp, false)
	var exit_offset := TrafficRoadNetwork.junction_lane_offset(off_ramp, true, exiting)
	var entry_offset := TrafficRoadNetwork.junction_lane_offset(stem, false, entering)

	var exit_lane := TrafficCar._lane_of(off_ramp.points, TrafficRoadNetwork.lane_offset(off_ramp), NAN, exit_offset)
	var entry_lane := TrafficCar._lane_of(on_ramp.points, TrafficRoadNetwork.lane_offset(on_ramp), entry_offset, NAN)

	assert_float(_closest(_reversed(exit_lane), entry_lane, 30.0)).is_greater(CLEARANCE)


func test_without_the_slide_the_ramps_share_a_lane_at_the_fork() -> void:
	var net := _fork()
	var off_ramp := _road(net, 10)
	var on_ramp := _road(net, 20)
	var exit_lane := TrafficCar._lane_of(off_ramp.points, 0.0)
	var entry_lane := TrafficCar._lane_of(on_ramp.points, 0.0)
	assert_float(_closest(_reversed(exit_lane), entry_lane, 30.0)).is_less(CLEARANCE)


func test_one_way_ramp_meets_the_right_hand_lane_of_the_two_way_stem() -> void:
	var net := _fork()
	var stem := _road(net, 30)
	var exit_offset := TrafficRoadNetwork.junction_lane_offset(
		_road(net, 10), true, TrafficRoadNetwork.Continuation.new(stem, false))
	assert_float(exit_offset).is_equal_approx(TrafficRoadNetwork.lane_offset(stem), 0.001)
	assert_float(exit_offset).is_equal_approx(1.75, 0.001)


func test_a_turn_keeps_each_road_in_its_own_lane() -> void:
	var data := OSMParser.OSMData.new()
	_add_node(data, 1, Vector3(0, 0, 0))
	_add_node(data, 2, Vector3(-50, 0, 0))
	_add_node(data, 3, Vector3(0, 0, 60))
	_add_way(data, 10, [2, 1], {"highway": "residential", "oneway": "yes"})
	_add_way(data, 20, [1, 3], {"highway": "residential"})
	var net := TrafficRoadNetwork.new()
	net.build(data)
	var turn := TrafficRoadNetwork.Continuation.new(_road(net, 20), false)
	assert_bool(is_nan(TrafficRoadNetwork.junction_lane_offset(_road(net, 10), true, turn))).is_true()

