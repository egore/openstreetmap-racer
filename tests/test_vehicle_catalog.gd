extends GdUnitTestSuite

## The car catalog and the player's choice: the shipped catalog must list a car
## whose model exists, the choice must survive a restart, and a car that opts in
## (the main scene's) must become the chosen car while test rigs do not.

const CarFixture := preload("res://tests/fixtures/car_fixture.gd")

const SCRATCH := "user://test_vehicle_selection.json"

var _saved_path: String
var _saved_override_dir: String


func before_test() -> void:
	_saved_path = VehicleCatalog.selection_path
	VehicleCatalog.selection_path = SCRATCH
	_saved_override_dir = VehicleCatalog.override_dir
	VehicleCatalog.override_dir = "user://test_vehicle_overrides"


func after_test() -> void:
	Input.action_release("steer_left")
	Input.action_release("move_forward")
	if FileAccess.file_exists(SCRATCH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SCRATCH))
	VehicleCatalog.selection_path = _saved_path
	VehicleCatalog.override_dir = _saved_override_dir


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


## Stand in for an imported GLB in Godot's resource cache without depending
## on a developer's private models or writing into the project.
func _local_rig(id: String, missing_wheel: bool = false) -> PackedScene:
	var root := Node3D.new()
	for axle: String in ["Front", "Rear"]:
		for side: String in ["Left", "Right"]:
			if missing_wheel and axle == "Rear" and side == "Right":
				continue
			var wheel := Node3D.new()
			wheel.name = "Wheel_%s_%s" % [axle, side]
			wheel.position = Vector3(0.8 if side == "Left" else -0.8, 0.315,
					1.25 if axle == "Front" else -1.15)
			root.add_child(wheel)
			wheel.owner = root
	var scene := PackedScene.new()
	scene.pack(root)
	root.free()
	scene.take_over_path(VehicleCatalog.override_dir.path_join(id + ".glb"))
	return scene


func test_local_model_follows_the_saved_id_and_its_hubs() -> void:
	var id := "japanese_sports_car"
	var local := _local_rig(id)
	VehicleCatalog.select(id)
	var entry := VehicleCatalog.selected_entry()
	var preview := VehicleCatalog.instantiate_model(entry)
	auto_free(preview)
	assert_str(preview.scene_file_path).is_equal(local.resource_path)
	var car: CarController = CarFixture.make_car()
	car.use_selected_vehicle = true
	add_child(auto_free(car))
	assert_str(car.car_mesh.scene_file_path).is_equal(local.resource_path)
	assert_str(car.vehicle_spec_path).is_equal(entry["spec"])
	assert_float(car.front_left_wheel_mesh.position.x).is_equal_approx(0.8, 0.001)
	assert_vector(car.front_left_wheel.position).is_equal_approx(
			Vector3(0.8, 0.38, 1.25), Vector3.ONE * 0.001)
	assert_vector(car.rear_right_wheel.position).is_equal_approx(
			Vector3(-0.8, 0.38, -1.15), Vector3.ONE * 0.001)
	assert_str(entry["model"]).is_equal("res://scenes/models/japanese_sports_car.blend")


func test_incomplete_override_falls_back_to_the_selected_car() -> void:
	var id := "american_muscle_car"
	var local := _local_rig(id, true)
	assert_bool(ResourceLoader.exists(local.resource_path)).is_true()
	var model := VehicleCatalog.instantiate_model(VehicleCatalog.find(id))
	auto_free(model)
	assert_str(model.scene_file_path).is_equal("res://scenes/models/american_muscle_car.blend")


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


func test_driver_aids_are_on_unless_switched_off() -> void:
	assert_bool(VehicleCatalog.driver_aids()).override_failure_message("no choice yet -> on") \
		.is_true()
	VehicleCatalog.select("japanese_sports_car", false)
	assert_str(VehicleCatalog.selected_id()).is_equal("japanese_sports_car")
	assert_bool(VehicleCatalog.driver_aids()).is_false()
	VehicleCatalog.select("japanese_sports_car")
	assert_bool(VehicleCatalog.driver_aids()).is_true()


func test_the_chosen_car_drives_with_the_chosen_aids() -> void:
	for with_aids: bool in [false, true]:
		VehicleCatalog.select("stock", with_aids)
		var car: CarController = CarFixture.make_car()
		car.use_selected_vehicle = true
		add_child(auto_free(car))
		assert_bool(car.are_driving_assists_enabled()) \
			.override_failure_message("aids %s as chosen" % ("on" if with_aids else "off")) \
			.is_equal(with_aids)


func test_the_selector_stores_the_aids_choice() -> void:
	VehicleCatalog.select("stock")
	var selector: PanelContainer = auto_free(preload("res://scripts/car_selector.gd").new())
	add_child(selector)
	selector.open()
	assert_bool(selector._aids_toggle.button_pressed).is_true()
	selector._aids_toggle.button_pressed = false
	selector._select_button.pressed.emit()
	assert_bool(VehicleCatalog.driver_aids()) \
		.override_failure_message("DRIVE THIS CAR keeps the switch's state").is_false()
	selector.open()
	assert_bool(selector._aids_toggle.button_pressed) \
		.override_failure_message("reopening shows the stored choice").is_false()
