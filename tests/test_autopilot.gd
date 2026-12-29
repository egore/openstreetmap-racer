extends GdUnitTestSuite

## The test-drive autopilot: which way it steers (a sign mix-up drives every
## route into the scenery) and that it really brings the car to the end of a
## route with a bend, through the player's own input actions.

const AutopilotScript := preload("res://tools/autopilot.gd")
const CarFixture := preload("res://tests/fixtures/car_fixture.gd")


func after_test() -> void:
	for action: String in AutopilotScript.ACTIONS:
		Input.action_release(action)


func test_steers_towards_the_target() -> void:
	# Nose +Z: +X is the car's left.
	var xform := Transform3D.IDENTITY
	assert_float(AutopilotScript.steer_for(xform, Vector3(10, 0, 20))) \
		.override_failure_message("target on the left -> steer left").is_greater(0.0)
	assert_float(AutopilotScript.steer_for(xform, Vector3(-10, 0, 20))) \
		.override_failure_message("target on the right -> steer right").is_less(0.0)
	assert_float(AutopilotScript.steer_for(xform, Vector3(0, 0, 20))).is_equal(0.0)
	assert_float(AutopilotScript.steer_for(xform, Vector3(30, 0, 0))) \
		.override_failure_message("far off to the side -> full lock").is_equal(1.0)


func test_drives_a_route_with_a_bend_to_its_end() -> void:
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	shape.shape = box
	ground.add_child(shape)
	ground.position = Vector3(0, -0.5, 0)
	add_child(ground)
	auto_free(ground)
	var car: CarController = CarFixture.make_car()
	add_child(car)
	auto_free(car)
	car.teleport(Vector3(0, 0.6, 0), Vector3.BACK)
	for _i in 30:
		await get_tree().physics_frame

	# 60 m ahead, then a right-angle bend to the car's left and 60 m on.
	var route := PackedVector3Array()
	for i: int in range(0, 13):
		route.append(Vector3(0, 0, 5.0 * i))
	for i: int in range(1, 13):
		route.append(Vector3(5.0 * i, 0, 60))
	var pilot: Node = AutopilotScript.new()
	pilot.car = car
	pilot.points = route
	var result: Array[bool] = []
	pilot.finished.connect(func(reached_end: bool) -> void: result.append(reached_end))
	add_child(pilot)
	auto_free(pilot)

	for _i in 60 * 40:
		if not result.is_empty():
			break
		await get_tree().physics_frame
	assert_array(result).override_failure_message("the route was driven to its end") \
		.contains_exactly([true])
	assert_float(car.global_position.distance_to(Vector3(60, car.global_position.y, 60))) \
		.is_less(AutopilotScript.ARRIVAL_DISTANCE + 2.0)
	for action: String in AutopilotScript.ACTIONS:
		assert_bool(Input.is_action_pressed(action)) \
			.override_failure_message("%s is released at the end" % action).is_false()
