extends GdUnitTestSuite

## What a car decides is in its way, from plain snapshots.


func _body(id: int, pos: Vector3, forward: Vector3, speed: float = 8.0, step: float = 2.0, length: float = 30.0) -> TrafficAvoidance.Body:
	var b := TrafficAvoidance.Body.new()
	b.id = id
	b.pos = pos
	b.forward = forward
	b.speed = speed
	b.path_step = step
	b.controlled = true
	var pts := PackedVector3Array()
	for i in range(int(length / step) + 1):
		pts.append(pos + forward * i * step)
	b.path = pts
	return b


func _find(me: TrafficAvoidance.Body, others: Array[TrafficAvoidance.Body], ignore: bool = false) -> TrafficAvoidance.Constraint:
	return TrafficAvoidance.find_constraint(me, others, ignore)


func test_clear_road_gives_no_constraint() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0))
	assert_float(_find(me, [me]).gap).is_equal(INF)


func test_finds_the_car_ahead_with_its_speed() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 10.0)
	var ahead := _body(2, Vector3(20, 0, 0), Vector3(1, 0, 0), 4.0)
	var c := _find(me, [me, ahead])
	assert_float(c.gap).is_between(12.0, 16.0)
	assert_float(c.lead_speed).is_equal_approx(4.0, 0.01)
	assert_int(c.blocker_id).is_equal(2)


func test_ignores_cars_behind() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0))
	var behind := _body(2, Vector3(-10, 0, 0), Vector3(1, 0, 0), 20.0)
	assert_float(_find(me, [me, behind]).gap).is_equal(INF)


func test_ignores_a_car_in_the_neighbouring_lane() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0))
	var oncoming := _body(2, Vector3(30, 0, -2.6), Vector3(-1, 0, 0))
	assert_float(_find(me, [me, oncoming]).gap).is_equal(INF)


func test_a_stopped_car_across_the_path_blocks_whatever_its_heading() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 10.0)
	var across := _body(2, Vector3(18, 0, 0), Vector3(0, 0, 1), 0.0)
	var c := _find(me, [me, across])
	assert_float(c.gap).is_less(18.0)
	assert_float(c.lead_speed).is_equal(0.0)


func test_a_queued_car_round_a_bend_is_seen_along_the_path() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 8.0)
	var pts := PackedVector3Array()
	for i in range(15):
		pts.append(Vector3(minf(i * 2.0, 12.0), 0, maxf(i * 2.0 - 12.0, 0.0)))
	me.path = pts
	var round_the_corner := _body(2, Vector3(12, 0, 12), Vector3(0, 0, 1), 0.0)
	assert_float(_find(me, [me, round_the_corner]).gap).is_less(INF)


func test_player_pulling_out_from_the_right_is_given_way_to() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 9.0)
	var player := _body(2, Vector3(20, 0, 14), Vector3(0, 0, -1), 9.0, 2.0, 20.0)
	player.controlled = false
	var c := _find(me, [me, player])
	assert_float(c.gap).is_less(INF)
	assert_bool(c.yielding).is_true()


func test_player_coming_from_the_left_is_not_given_way_to_unless_it_cannot_stop() -> void:
	var me := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 9.0)
	var player := _body(2, Vector3(20, 0, -14), Vector3(0, 0, 1), 3.0, 2.0, 20.0)
	player.controlled = false
	assert_float(_find(me, [me, player]).gap).is_equal(INF)
	# Fast enough that it would reach the crossing just as I do, and too fast to stop.
	var fast := _body(2, Vector3(20, 0, -45), Vector3(0, 0, 1), 25.0, 2.0, 70.0)
	fast.controlled = false
	assert_float(_find(me, [me, fast]).gap).is_less(INF)


func test_roundabout_traffic_has_priority_over_entering_traffic() -> void:
	var entering := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 8.0)
	var circulating := _body(2, Vector3(20, 0, -14), Vector3(0, 0, 1), 8.0, 2.0, 20.0)
	circulating.controlled = false
	circulating.priority = 1
	assert_float(_find(entering, [entering, circulating]).gap).is_less(INF)
	var same_but_entering_has_priority := _find(circulating, [circulating, entering])
	assert_float(same_but_entering_has_priority.gap).is_equal(INF)


func test_two_cars_stopped_nose_to_nose_do_not_both_wait_for_ever() -> void:
	var a := _body(1, Vector3.ZERO, Vector3(1, 0, 0), 0.0)
	var b := _body(2, Vector3(7, 0, 0), Vector3(-1, 0, 0), 0.0)
	a.blocker = 2
	b.blocker = 1
	var a_waits := _find(a, [a, b]).gap < INF
	var b_waits := _find(b, [b, a]).gap < INF
	assert_bool(a_waits and b_waits).is_false()
