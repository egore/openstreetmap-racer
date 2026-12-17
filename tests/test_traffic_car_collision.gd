extends GdUnitTestSuite

## What happens when something hits a driving AI car. The car commands its own
## velocity every physics step, so a hit has to be noticed and handed to physics
## (otherwise the car would shrug off the impact), and afterwards the car either
## rejoins its lane or is flagged a wreck for the manager to clear.

const TrafficCarScene := preload("res://scenes/traffic_car.tscn")


func _floor() -> void:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(800, 2, 800)
	shape.shape = box
	shape.position = Vector3(0, -1, 0)
	body.add_child(shape)
	add_child(body)
	auto_free(body)


func _driving_car(speed: float = 8.0) -> TrafficCar:
	var car: TrafficCar = TrafficCarScene.instantiate()
	add_child(car)
	auto_free(car)
	car.cruise_speed = speed
	car.set_route(PackedVector3Array([Vector3(0, 0, 0), Vector3(400, 0, 0)]), 100.0)
	car.set_detailed(true)
	return car


func _ram(car: TrafficCar, from_side: bool, speed: float) -> RigidBody3D:
	var rammer := RigidBody3D.new()
	rammer.mass = 1200.0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.8, 1.0, 4.0)
	shape.shape = box
	rammer.add_child(shape)
	add_child(rammer)
	auto_free(rammer)
	# Aim at where the car will be when the rammer arrives (it keeps driving).
	var lead := car.current_speed() * (9.0 / speed)
	if from_side:
		rammer.global_position = car.global_position + Vector3(lead, 0.5 - car.global_position.y, 9)
		rammer.linear_velocity = Vector3(0, 0, -speed)
	else:
		rammer.global_position = car.global_position + Vector3(-9 + lead, 0.5 - car.global_position.y, 0)
		rammer.rotation.y = -PI / 2.0
		rammer.linear_velocity = Vector3(speed, 0, 0)
	return rammer


func test_undisturbed_car_drives_and_is_never_flagged_crashed() -> void:
	_floor()
	var car := _driving_car()
	var start := car.global_position.x
	for i in range(180):
		await get_tree().physics_frame
	assert_bool(car.is_crashed()).is_false()
	assert_float(car.global_position.x).is_greater(start + 8.0)
	assert_float(car.cross_track_error()).is_less(0.3)


func test_a_hit_hands_the_car_to_physics() -> void:
	_floor()
	var car := _driving_car()
	for i in range(30):
		await get_tree().physics_frame
	_ram(car, true, 14.0)
	var crashed := false
	for i in range(120):
		await get_tree().physics_frame
		crashed = crashed or car.is_crashed()
	assert_bool(crashed).override_failure_message("a 14 m/s side impact should register as a crash").is_true()


func test_a_hit_car_comes_to_rest_and_never_explodes() -> void:
	_floor()
	var car := _driving_car()
	for i in range(30):
		await get_tree().physics_frame
	_ram(car, true, 20.0)
	for i in range(360):
		await get_tree().physics_frame
	assert_bool(is_finite(car.global_position.x) and is_finite(car.global_position.z)).is_true()
	assert_float(absf(car.global_position.y)).is_less(5.0)
	assert_float(car.current_speed()).is_less(12.0)


func test_a_car_clipped_from_behind_either_drives_on_or_is_a_wreck() -> void:
	_floor()
	var car := _driving_car(5.0)
	for i in range(30):
		await get_tree().physics_frame
	_ram(car, false, 9.0)
	for i in range(480):
		await get_tree().physics_frame
	var resolved := (not car.is_crashed()) or car.is_wrecked()
	assert_bool(resolved).override_failure_message("a hit car must resolve to driving or wrecked, not limbo").is_true()


func test_a_hard_hit_is_reported_with_its_size() -> void:
	_floor()
	var car := _driving_car()
	for i in range(30):
		await get_tree().physics_frame
	var reported: Array[float] = []
	car.impacted.connect(func(change: float) -> void: reported.append(change))
	_ram(car, true, 20.0)
	for i in range(120):
		await get_tree().physics_frame
	assert_int(reported.size()).is_equal(1)
	assert_float(reported[0]).is_greater(2.0)


func test_an_undisturbed_car_reports_no_impact() -> void:
	_floor()
	var car := _driving_car()
	var reported: Array[float] = []
	car.impacted.connect(func(change: float) -> void: reported.append(change))
	for i in range(180):
		await get_tree().physics_frame
	assert_int(reported.size()).is_equal(0)
