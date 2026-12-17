extends GdUnitTestSuite

## Junction admission: one stream at a time, first come first served.


func _req(j: TrafficJunctions, car: int, key: int, dir: Vector2, turn: float = 0.0, frame: int = 0) -> TrafficJunctions.Request:
	return j.request(car, 7, key, dir, turn, frame)


func test_first_car_is_granted_a_free_junction() -> void:
	var j := TrafficJunctions.new()
	var r := _req(j, 1, 10, Vector2(1, 0))
	j.update(0)
	assert_bool(r.granted).is_true()


func test_crossing_stream_waits_for_the_one_inside() -> void:
	var j := TrafficJunctions.new()
	var a := _req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var b := _req(j, 2, 20, Vector2(0, 1), 0.0, 1)
	j.update(2)
	assert_bool(a.granted).is_true()
	assert_bool(b.granted).is_false()


func test_waiting_car_goes_when_the_holder_leaves() -> void:
	var j := TrafficJunctions.new()
	_req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var b := _req(j, 2, 20, Vector2(0, 1), 0.0, 1)
	j.update(2)
	j.release(1)
	j.update(3)
	assert_bool(b.granted).is_true()


func test_cars_of_the_same_road_share_a_grant() -> void:
	var j := TrafficJunctions.new()
	var a := _req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var b := _req(j, 2, 10, Vector2(1, 0), 0.0, 1)
	j.update(2)
	assert_bool(a.granted and b.granted).is_true()


func test_opposing_straight_streams_pass_together_but_a_turn_does_not() -> void:
	var j := TrafficJunctions.new()
	var east := _req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var west := _req(j, 2, 20, Vector2(-1, 0), 0.0, 1)
	var left_turner := _req(j, 3, 30, Vector2(-1, 0), 1.5, 2)
	j.update(3)
	assert_bool(east.granted and west.granted).is_true()
	assert_bool(left_turner.granted).is_false()


func test_queue_is_first_come_first_served() -> void:
	var j := TrafficJunctions.new()
	_req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var cross := _req(j, 2, 20, Vector2(0, 1), 0.0, 1)
	var late_same_road := _req(j, 3, 10, Vector2(1, 0), 0.0, 2)
	j.update(3)
	# The late car is compatible with the holder, but must not overtake the one
	# that has been waiting longer.
	assert_bool(cross.granted).is_false()
	assert_bool(late_same_road.granted).is_false()


func test_a_car_already_inside_is_always_admitted() -> void:
	var j := TrafficJunctions.new()
	_req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var b := _req(j, 2, 20, Vector2(0, 1), 0.0, 1)
	b.inside = true
	j.update(2)
	assert_bool(b.granted).is_true()


func test_nobody_waits_for_ever() -> void:
	var j := TrafficJunctions.new()
	_req(j, 1, 10, Vector2(1, 0), 0.0, 0)
	var b := _req(j, 2, 20, Vector2(0, 1), 0.0, 1)
	j.update(TrafficJunctions.MAX_WAIT_FRAMES + 10)
	assert_bool(b.granted).is_true()


func test_requesting_again_is_idempotent_and_a_new_junction_replaces_the_old() -> void:
	var j := TrafficJunctions.new()
	var a := _req(j, 1, 10, Vector2(1, 0))
	assert_object(_req(j, 1, 10, Vector2(1, 0))).is_same(a)
	j.request(1, 8, 10, Vector2(1, 0), 0.0, 5)
	assert_int(j.request_count()).is_equal(1)
	assert_int(j.request_of(1).node).is_equal(8)
