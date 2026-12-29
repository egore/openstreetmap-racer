extends GdUnitTestSuite

## RoadCentreline rounds the corners of a road's node polyline. What the rest of
## the road system relies on: the ends and pinned nodes stay exactly where they
## are, the curve stays inside the corner and close to the node, and it leaves
## each straight segment without a kink.

const OSMParser := preload("res://scripts/osm_parser.gd")
const RoadCentreline := preload("res://scripts/road_centreline.gd")


func _node(id: int, x: float, z: float) -> OSMParser.OSMNode:
	var n := OSMParser.OSMNode.new()
	n.id = id
	n.local_pos = Vector3(x, 0.0, z)
	return n


func _way(node_ids: Array) -> OSMParser.OSMWay:
	var w := OSMParser.OSMWay.new()
	w.id = 1
	var ids: Array[int] = []
	for n: int in node_ids:
		ids.append(n)
	w.node_ids = ids
	w.tags = {"highway": "residential"}
	return w


## An L: 40 m east, then a right-angle turn and 40 m south.
func _corner() -> Dictionary:
	return {1: _node(1, 0, 0), 2: _node(2, 40, 0), 3: _node(3, 40, 40)}


func test_ends_stay_put() -> void:
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	assert_vector(line.points[0]).is_equal(Vector3(0, 0, 0))
	assert_vector(line.points[line.points.size() - 1]).is_equal(Vector3(40, 0, 40))


func test_a_corner_is_rounded_inside_the_corner() -> void:
	# REGRESSION guard on the design choice: a curve through the node would
	# bulge OUT of the corner onto the verge. Every point must stay on the
	# inside of the L (x <= 40 and z >= 0).
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	assert_int(line.points.size()).is_greater(3)
	for p: Vector3 in line.points:
		assert_bool(p.x <= 40.0 + 0.0001 and p.z >= -0.0001) \
			.override_failure_message("(%.2f, %.2f) left the corner" % [p.x, p.z]) \
			.is_true()


func test_a_single_node_corner_is_not_cut_deeper_than_max_deviation() -> void:
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	var mid := line.points[line.node_point[1]]
	assert_float(Vector2(mid.x - 40.0, mid.z).length()) \
		.is_less_equal(RoadCentreline.MAX_DEVIATION + 0.001)


func test_a_bend_is_a_circular_arc() -> void:
	# REGRESSION guard: a Bézier between the same tangent points is 41% tighter
	# at the apex of a right angle, and traffic slows for the tightest point.
	# On an arc every sample is the same distance from one centre.
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	var bend := line.points.slice(1, line.points.size() - 1)
	assert_int(bend.size()).is_greater(4)
	var a := Vector2(bend[0].x, bend[0].z)
	var b := Vector2(bend[bend.size() - 1].x, bend[bend.size() - 1].z)
	# The arc leaves the eastbound leg at a and joins the southbound one at b,
	# so its centre is level with b, straight south of a.
	var centre := Vector2(a.x, b.y)
	var radius := centre.distance_to(a)
	for p: Vector3 in bend:
		assert_float(Vector2(p.x, p.z).distance_to(centre)) \
			.is_equal_approx(radius, 0.001)


func test_the_curve_leaves_each_segment_without_a_kink() -> void:
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	var prev := Vector2.ZERO
	for i: int in range(1, line.points.size()):
		var d := Vector2(
			line.points[i].x - line.points[i - 1].x,
			line.points[i].z - line.points[i - 1].z).normalized()
		if i > 1:
			assert_float(rad_to_deg(absf(prev.angle_to(d)))) \
				.override_failure_message("kink of more than one sample step") \
				.is_less_equal(rad_to_deg(RoadCentreline.SAMPLE_TURN) * 2.0 + 0.01)
		prev = d


func test_a_pinned_node_keeps_its_corner() -> void:
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {2: true})
	assert_int(line.points.size()).is_equal(3)
	assert_vector(line.points[line.node_point[1]]).is_equal(Vector3(40, 0, 0))


func test_dense_nodes_become_one_smooth_curve() -> void:
	# A quarter circle drawn with a node every 10 degrees: the bends must meet
	# at the segment midpoints, leaving no straight run between them.
	var nodes := {}
	var ids: Array = []
	for k: int in range(10):
		var a := deg_to_rad(k * 10.0)
		nodes[k + 1] = _node(k + 1, cos(a) * 50.0, sin(a) * 50.0)
		ids.append(k + 1)
	var line := RoadCentreline.of_way(_way(ids), nodes, {})
	var longest := 0.0
	for i: int in range(1, line.points.size()):
		longest = maxf(longest, Vector2(
			line.points[i].x - line.points[i - 1].x,
			line.points[i].z - line.points[i - 1].z).length())
	# Raw segments are ~8.7 m; a straight run left between bends would be as
	# long as that.
	assert_float(longest).is_less(5.0)


func test_along_is_measured_on_the_rounded_line() -> void:
	var line := RoadCentreline.of_way(_way([1, 2, 3]), _corner(), {})
	var total := 0.0
	for i: int in range(1, line.points.size()):
		total += Vector2(
			line.points[i].x - line.points[i - 1].x,
			line.points[i].z - line.points[i - 1].z).length()
	assert_float(line.along[line.along.size() - 1]).is_equal_approx(total, 0.001)
	assert_float(total).is_less(80.0)


func test_missing_nodes_map_to_no_point() -> void:
	var line := RoadCentreline.of_way(_way([1, 99, 2, 3]), _corner(), {})
	assert_int(line.node_point[1]).is_equal(-1)
	assert_float(line.along_at_node(1)).is_equal(-1.0)
	assert_int(line.node_point[3]).is_equal(line.points.size() - 1)


func test_straight_road_is_unchanged() -> void:
	var nodes := {1: _node(1, 0, 0), 2: _node(2, 10, 0), 3: _node(3, 30, 0)}
	var line := RoadCentreline.of_way(_way([1, 2, 3]), nodes, {})
	assert_int(line.points.size()).is_equal(3)
	assert_int(line.node_point[1]).is_equal(1)
