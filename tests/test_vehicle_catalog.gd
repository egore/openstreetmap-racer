extends GdUnitTestSuite

## The car catalog and the player's choice: the shipped catalog must list a car
## whose model exists, the choice must survive a restart, and a car that opts in
## (the main scene's) must become the chosen car while test rigs do not.

const CarFixture := preload("res://tests/fixtures/car_fixture.gd")

const SCRATCH := "user://test_vehicle_selection.json"

var _saved_path: String


func before_test() -> void:
	_saved_path = VehicleCatalog.selection_path
	VehicleCatalog.selection_path = SCRATCH


func after_test() -> void:
	Input.action_release("steer_left")
	Input.action_release("move_forward")
	if FileAccess.file_exists(SCRATCH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SCRATCH))
	VehicleCatalog.selection_path = _saved_path


func test_shipped_catalog_lists_the_stock_car() -> void:
	var entries := VehicleCatalog.entries()
	assert_int(entries.size()).is_greater_equal(1)
	for entry: Dictionary in entries:
		assert_bool(ResourceLoader.exists(String(entry.get("model", "")))) \
			.override_failure_message("%s: model exists" % entry.get("id")).is_true()
	assert_str(String(VehicleCatalog.find("stock").get("model", ""))) \
		.is_equal("res://scenes/models/car.blend")
	assert_bool(VehicleCatalog.find("no_such_car").is_empty()).is_true()


func test_selection_round_trips() -> void:
	assert_str(VehicleCatalog.selected_id()).override_failure_message("nothing chosen yet") \
		.is_equal("")
	assert_bool(VehicleCatalog.selected_entry().is_empty()).is_true()
	VehicleCatalog.select("stock")
	assert_str(VehicleCatalog.selected_id()).is_equal("stock")
	assert_str(String(VehicleCatalog.selected_entry().get("id", ""))).is_equal("stock")


func test_opted_in_car_becomes_the_chosen_car() -> void:
	VehicleCatalog.select("stock")
	var car: CarController = CarFixture.make_car()
	car.use_selected_vehicle = true
	add_child(car)
	auto_free(car)
	await get_tree().process_frame
	assert_str(car.car_mesh.scene_file_path) \
		.override_failure_message("the stock model replaced the rig's placeholder") \
		.is_equal("res://scenes/models/car.blend")
	assert_vector(car.car_mesh.scale).is_equal_approx(Vector3.ONE * 0.6, Vector3.ONE * 0.001)
	assert_float(car.rear_left_wheel.position.z).is_equal_approx(-1.353, 0.001)
	assert_float(car.rear_right_wheel.position.x) \
		.override_failure_message("right wheels mirror the left ones") \
		.is_equal_approx(-0.802, 0.001)


func test_rigs_keep_their_own_car() -> void:
	VehicleCatalog.select("stock")
	var car: CarController = CarFixture.make_car()
	add_child(car)
	auto_free(car)
	await get_tree().process_frame
	assert_str(car.car_mesh.scene_file_path).is_equal("")


func test_selected_cars_keep_their_hubs_and_steer_under_physics() -> void:
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	ground.add_child(shape)
	add_child(auto_free(ground))
	var hubs: Dictionary[Node3D, Vector3] = {}
	var rims: Dictionary[Node3D, Basis] = {}
	for id: String in ["japanese_sports_car", "american_muscle_car"]:
		VehicleCatalog.select(id)
		var car: CarController = CarFixture.make_car()
		car.use_selected_vehicle = true
		car.position = Vector3(10 * rims.size(), 0.4, 0)
		add_child(auto_free(car))
		assert_str(car.car_mesh.scene_file_path).is_equal(VehicleCatalog.find(id)["model"])
		var rim := car.car_mesh.get_node("SteeringWheel") as Node3D
		rims[rim] = rim.basis
		for wheel: Node3D in [car.front_left_wheel_mesh, car.front_right_wheel_mesh,
				car.rear_left_wheel_mesh, car.rear_right_wheel_mesh]:
			hubs[wheel] = wheel.position

	# A wheel can look correct in _ready and revert to the stock mount when
	# VehicleBody3D computes the first suspension transform.
	Input.action_press("move_forward")
	for i: int in 48:
		await get_tree().physics_frame
	Input.action_press("steer_left", 0.4)
	for i: int in 12:
		await get_tree().physics_frame
	for wheel: Node3D in hubs:
		var hub := hubs[wheel]
		assert_float(wheel.position.x).is_equal_approx(hub.x, 0.001)
		assert_float(wheel.position.y).is_equal_approx(hub.y, 0.035)
		assert_float(wheel.position.z).is_equal_approx(hub.z, 0.001)
		assert_float(wheel.global_position.y).override_failure_message(
				"the tyre should meet the road at y = 0").is_equal_approx(hub.y, 0.01)
		# The axle yaws on the front wheels only; the rim spins around it.
		if hub.z > 0.0:
			assert_float(wheel.basis.x.z).is_less(-0.05)
		else:
			assert_float(absf(wheel.basis.x.z)).is_less(0.001)
	for rim: Node3D in rims:
		var rotation := rims[rim].inverse() * rim.basis
		assert_float(rotation.y.x).is_greater(0.5)
		assert_vector(rotation.z).is_equal_approx(Vector3.BACK, Vector3.ONE * 0.001)
	Input.action_release("steer_left")
	var last_up: Dictionary[Node3D, Vector3] = {}
	for wheel: Node3D in hubs:
		last_up[wheel] = wheel.basis.y
	for i: int in 12:
		await get_tree().physics_frame
	for wheel: Node3D in hubs:
		assert_float(last_up[wheel].dot(wheel.basis.y)).is_less(0.95)
	for rim: Node3D in rims:
		assert_bool(rim.basis.is_equal_approx(rims[rim])).is_true()
