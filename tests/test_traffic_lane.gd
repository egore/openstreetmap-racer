extends GdUnitTestSuite

## Lane geometry and the resampled route a car steers along.


func test_offset_goes_to_the_drivers_right() -> void:
	var east := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0)])
	var lane := TrafficLane.offset_polyline(east, 2.0)
	# Travelling +X, the driver's right is +Z.
	assert_float(lane[0].z).is_equal_approx(2.0, 0.001)
	assert_float(lane[1].z).is_equal_approx(2.0, 0.001)


func test_offset_keeps_height() -> void:
	var climb := PackedVector3Array([Vector3(0, 0, 0), Vector3(50, 9, 0), Vector3(100, 20, 0)])
	var lane := TrafficLane.offset_polyline(climb, 1.5)
	assert_float(lane[1].y).is_equal_approx(9.0, 0.001)


func test_offset_round_a_bend_stays_parallel() -> void:
	var bend := PackedVector3Array([Vector3(0, 0, 0), Vector3(50, 0, 0), Vector3(50, 0, 50)])
	var lane := TrafficLane.offset_polyline(bend, 2.0)
	# The mitred corner sits 2 m inside/outside both legs: (48, 2) for a right turn.
	assert_float(lane[1].x).is_equal_approx(48.0, 0.01)
	assert_float(lane[1].z).is_equal_approx(2.0, 0.01)


func test_smoothing_keeps_end_points_and_cuts_corners() -> void:
	var bend := PackedVector3Array([Vector3(0, 0, 0), Vector3(50, 0, 0), Vector3(50, 0, 50)])
	var smooth := TrafficLane.smooth(bend)
	assert_vector(smooth[0]).is_equal(bend[0])
	assert_vector(smooth[smooth.size() - 1]).is_equal(bend[2])
	for p: Vector3 in smooth:
		assert_bool(p.distance_to(Vector3(50, 0, 0)) > 0.5).is_true()


func test_resample_gives_even_steps_and_keeps_ends() -> void:
	var line := PackedVector3Array([Vector3(0, 0, 0), Vector3(10.3, 0, 0), Vector3(10.3, 0, 7.1)])
	var pts := TrafficLane.resample(line, 1.0)
	assert_vector(pts[0]).is_equal(line[0])
	assert_vector(pts[pts.size() - 1]).is_equal_approx(line[2], Vector3(0.001, 0.001, 0.001))
	var step := TrafficLane.xz_length(pts) / (pts.size() - 1)
	assert_float(step).is_between(0.9, 1.0)


func test_trim_shortens_from_both_ends() -> void:
	var line := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0)])
	var t := TrafficLane.trim(line, 10.0, 20.0)
	assert_float(TrafficLane.xz_length(t)).is_equal_approx(70.0, 0.01)
	assert_float(t[0].x).is_equal_approx(10.0, 0.01)


func test_fillet_trim_grows_with_the_turn() -> void:
	var east := Vector3(1, 0, 0)
	var straight := TrafficLane.fillet_trim(east, east)
	var quarter := TrafficLane.fillet_trim(east, Vector3(0, 0, 1))
	var sharp := TrafficLane.fillet_trim(east, Vector3(-0.5, 0, 0.86))
	assert_float(straight).is_equal(0.0)
	assert_float(quarter).is_equal_approx(TrafficLane.JUNCTION_RADIUS, 0.01)
	assert_float(sharp).is_greater(quarter)


func test_connector_is_smooth_between_headings() -> void:
	var c := TrafficLane.connector(Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(7, 0, 7), Vector3(0, 0, 1))
	assert_vector(c[c.size() - 1]).is_equal(Vector3(7, 0, 7))
	# Leaves heading east and arrives heading south: x advances first, z later.
	assert_float(c[0].x).is_greater(c[0].z)
	assert_float(c[c.size() - 1].z - c[c.size() - 2].z).is_greater(c[c.size() - 1].x - c[c.size() - 2].x)


func test_route_curvature_is_zero_on_straights_and_matches_a_circle() -> void:
	var straight := TrafficRoute.from_polyline(PackedVector3Array([Vector3(0, 0, 0), Vector3(60, 0, 0)]))
	assert_float(straight.curvature_at(30.0)).is_less(0.0005)
	var arc := PackedVector3Array()
	for i in range(0, 91, 5):
		var a := deg_to_rad(i)
		arc.append(Vector3(sin(a) * 40.0, 0, 40.0 - cos(a) * 40.0))
	var route := TrafficRoute.from_polyline(arc)
	assert_float(route.curvature_at(route.length * 0.5)).is_equal_approx(1.0 / 40.0, 0.006)


func test_route_projection_ignores_a_later_pass_of_the_same_road() -> void:
	# A loop that comes back alongside its own start: progress must not jump to it.
	var loop := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0), Vector3(100, 0, 3), Vector3(0, 0, 3)])
	var route := TrafficRoute.from_polyline(loop)
	var s := route.project(Vector3(20, 0, 0.5), 18.0)
	assert_float(s).is_equal_approx(20.0, 1.0)


func test_route_lateral_offset_is_signed_to_the_right() -> void:
	var route := TrafficRoute.from_polyline(PackedVector3Array([Vector3(0, 0, 0), Vector3(60, 0, 0)]))
	assert_float(route.lateral_offset(Vector3(30, 0, 1.5), 30.0)).is_equal_approx(1.5, 0.01)
	assert_float(route.lateral_offset(Vector3(30, 0, -1.5), 30.0)).is_equal_approx(-1.5, 0.01)


func test_sliding_lane_starts_and_ends_where_asked_and_settles_between() -> void:
	var east := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0)])
	var lane := TrafficLane.sliding_offset_polyline(east, 0.0, 1.75, 1.75)
	assert_float(lane[0].z).is_equal_approx(1.75, 0.001)
	assert_float(lane[lane.size() - 1].z).is_equal_approx(1.75, 0.001)
	assert_float(TrafficLane.point_at(lane, 50.0).z).is_equal_approx(0.0, 0.001)
	assert_float(TrafficLane.xz_length(lane)).is_equal_approx(100.0, 0.5)


func test_sliding_lane_moves_monotonically_over_the_slide() -> void:
	var east := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 0, 0)])
	var lane := TrafficLane.sliding_offset_polyline(east, 0.0, 2.0, 0.0)
	var previous := INF
	for p: Vector3 in lane:
		if p.x > TrafficLane.LANE_SLIDE:
			break
		assert_float(p.z).is_less_equal(previous + 0.0001)
		previous = p.z


func test_sliding_lane_with_nothing_to_slide_is_the_plain_offset() -> void:
	var bend := PackedVector3Array([Vector3(0, 0, 0), Vector3(50, 0, 0), Vector3(50, 0, 50)])
	assert_array(TrafficLane.sliding_offset_polyline(bend, 2.0, 2.0, 2.0)).is_equal(TrafficLane.offset_polyline(bend, 2.0))


func test_sliding_lane_on_a_short_road_leaves_room_for_both_slides() -> void:
	var short := PackedVector3Array([Vector3(0, 0, 0), Vector3(10, 0, 0)])
	var lane := TrafficLane.sliding_offset_polyline(short, 0.0, 1.5, 1.5)
	assert_float(lane[0].z).is_equal_approx(1.5, 0.001)
	assert_float(TrafficLane.point_at(lane, 5.0).z).is_equal_approx(0.0, 0.1)
	assert_float(lane[lane.size() - 1].z).is_equal_approx(1.5, 0.001)


func test_sliding_lane_keeps_height() -> void:
	var climb := PackedVector3Array([Vector3(0, 0, 0), Vector3(100, 20, 0)])
	var lane := TrafficLane.sliding_offset_polyline(climb, 0.0, 1.5, 1.5)
	assert_float(TrafficLane.point_at(lane, 50.0).y).is_equal_approx(10.0, 0.05)
	assert_float(lane[lane.size() - 1].y).is_equal_approx(20.0, 0.001)
