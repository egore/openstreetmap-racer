extends GdUnitTestSuite

## Cars must only ever appear or be recycled where the player can't see them.

const TrafficManagerScript := preload("res://scripts/traffic/traffic_manager.gd")

var _mgr: TrafficManager
var _cam: Camera3D


func before_test() -> void:
	_cam = Camera3D.new()
	_cam.fov = 70.0
	add_child(_cam)
	auto_free(_cam)
	_cam.global_position = Vector3(0, 3, 0)
	_cam.look_at(Vector3(0, 3, -10))
	_cam.current = true
	_mgr = TrafficManagerScript.new()
	add_child(_mgr)
	auto_free(_mgr)


func test_a_spot_straight_ahead_in_the_street_is_seen() -> void:
	assert_bool(_mgr._in_view(Vector3(0, 0, -80), false)).is_true()


func test_a_spot_behind_the_camera_is_not_seen() -> void:
	assert_bool(_mgr._in_view(Vector3(0, 0, 80), false)).is_false()


func test_a_spot_far_off_to_the_side_is_not_seen() -> void:
	assert_bool(_mgr._in_view(Vector3(120, 0, -20), false)).is_false()


func test_close_spots_count_as_seen_even_behind_the_camera() -> void:
	# The player could turn round in a heartbeat.
	assert_bool(_mgr._in_view(Vector3(0, 0, 15), false)).is_true()


func test_far_spots_ahead_are_fair_game() -> void:
	assert_bool(_mgr._in_view(Vector3(0, 0, -(_mgr.spawn_far_distance + 30.0)), false)).is_false()


func test_no_camera_means_nothing_is_in_view() -> void:
	_cam.current = false
	_cam.queue_free()
	await get_tree().process_frame
	assert_bool(_mgr._in_view(Vector3(0, 0, -50), false)).is_false()


func test_a_spawn_spot_is_refused_on_top_of_another_car() -> void:
	var car: TrafficCar = preload("res://scenes/traffic_car.tscn").instantiate()
	_mgr.add_child(car)
	_mgr._cars.append(car)
	var path := PackedVector3Array([Vector3(0, 0, 100), Vector3(200, 0, 100)])
	car.set_route(path, 50.0, 5)
	assert_bool(_mgr._spot_is_free(Vector3(50, 0, 100), Vector3(1000, 0, 1000))).is_false()
	assert_bool(_mgr._spot_is_free(Vector3(120, 0, 100), Vector3(1000, 0, 1000))).is_true()


func test_a_unrouted_car_is_hidden_and_not_solid() -> void:
	var car: TrafficCar = preload("res://scenes/traffic_car.tscn").instantiate()
	_mgr.add_child(car)
	car.set_route(PackedVector3Array([Vector3(0, 0, 100), Vector3(200, 0, 100)]), 10.0, 5)
	assert_bool(car.visible).is_true()
	car.set_route(PackedVector3Array(), 0.0, -1)
	assert_bool(car.visible).is_false()
	assert_bool(car.get_node("Collision").disabled).is_true()


func _routed_car(x: float) -> TrafficCar:
	var car: TrafficCar = preload("res://scenes/traffic_car.tscn").instantiate()
	_mgr.add_child(car)
	_mgr._cars.append(car)
	car.set_route(PackedVector3Array([Vector3(0, 0, 100), Vector3(400, 0, 100)]), x, 5)
	return car


func test_putting_the_player_down_clears_cars_from_that_spot() -> void:
	var near := _routed_car(100.0)
	var far := _routed_car(300.0)
	_mgr.make_room_at(Vector3(100, 0, 100))
	assert_int(near.current_way_id()).is_equal(-1)
	assert_bool(near.visible).is_false()
	assert_int(far.current_way_id()).is_equal(5)


func test_a_cars_that_is_in_view_is_never_recyclable() -> void:
	var car := _routed_car(60.0)
	car.global_position = Vector3(0, 0, -60)
	car.dead_end = true
	assert_bool(_mgr._is_recyclable(car, Vector3(0, 0, 0))).is_false()
	car.global_position = Vector3(0, 0, 90)
	assert_bool(_mgr._is_recyclable(car, Vector3(0, 0, 0))).is_true()
