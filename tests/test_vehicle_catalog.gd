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
