extends GdUnitTestSuite

## VehicleSpec: real-world car data mapped onto the controller's tuning fields.
## Pins the unit conversions and that anything a spec leaves out is left alone,
## so a sparse spec never resets the stock tune to zero.

const VehicleSpecScript := preload("res://scripts/vehicle_spec.gd")

const SCRATCH := "user://test_vehicle_spec.json"


func after_test() -> void:
	if FileAccess.file_exists(SCRATCH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SCRATCH))


func _full_spec() -> Dictionary:
	return {
		"display_name": "Test Coupe",
		"chassis": {"curb_weight_lb": 2360},
		"engine": {"power_hp": 101},
		"drivetrain": {"gear_ratios": [3.674, 2.217, 1.432, 1.0, 0.825]},
		"tuning": {
			"top_speed_mph": 120, "brake_force": 50, "wheel_grip": 1.6,
			"driver_aids": false, "paint_color": "#ebebe6",
		},
	}


func test_maps_real_world_units() -> void:
	var spec := VehicleSpecScript.from_dict(_full_spec())
	assert_str(spec.display_name).is_equal("Test Coupe")
	assert_float(spec.values["mass"]).override_failure_message("2360 lb is ~1070 kg") \
		.is_equal_approx(1070.5, 0.5)
	assert_float(spec.values["max_speed"]).override_failure_message("120 mph is ~53.6 m/s") \
		.is_equal_approx(53.64, 0.01)
	assert_float(spec.values["engine_scale"]) \
		.override_failure_message("101 hp scales the stock 160 hp force") \
		.is_equal_approx(101.0 / 160.0, 0.001)
	assert_float(spec.values["brake_force"]).is_equal_approx(50.0, 0.001)
	assert_float(spec.values["wheel_grip"]).is_equal_approx(1.6, 0.001)
	assert_int(spec.gear_ratios.size()).is_equal(5)
	assert_bool(spec.driver_aids).is_false()
	assert_object(spec.paint_color).is_equal(Color.html("#ebebe6"))


func test_engine_scale_is_clamped() -> void:
	var weak := VehicleSpecScript.from_dict({"engine": {"power_hp": 40}})
	var strong := VehicleSpecScript.from_dict({"engine": {"power_hp": 500}})
	assert_float(weak.values["engine_scale"]).is_equal(VehicleSpecScript.MIN_ENGINE_SCALE)
	assert_float(strong.values["engine_scale"]).is_equal(VehicleSpecScript.MAX_ENGINE_SCALE)


func test_missing_entries_keep_the_stock_tune() -> void:
	var spec := VehicleSpecScript.from_dict({"display_name": "Bare"})
	assert_bool(spec.values.is_empty()) \
		.override_failure_message("nothing defined -> nothing overridden").is_true()
	assert_bool(spec.gear_ratios.is_empty()).is_true()
	assert_bool(spec.driver_aids).is_true()
	assert_that(spec.paint_color).is_null()


func test_load_file() -> void:
	assert_object(VehicleSpecScript.load_file("")).is_null()
	assert_object(VehicleSpecScript.load_file("user://does_not_exist.json")).is_null()
	var file := FileAccess.open(SCRATCH, FileAccess.WRITE)
	file.store_string(JSON.stringify(_full_spec()))
	file.close()
	var spec := VehicleSpecScript.load_file(SCRATCH)
	assert_object(spec).is_not_null()
	assert_int(spec.gear_ratios.size()).is_equal(5)


func test_every_shipped_car_has_a_complete_tune() -> void:
	for entry: Dictionary in VehicleCatalog.entries():
		var path := String(entry.get("spec", ""))
		if path.is_empty():
			continue
		var spec := VehicleSpecScript.load_file(path)
		assert_object(spec).override_failure_message("%s loads" % path).is_not_null()
		for field: String in ["mass", "max_speed", "engine_scale", "brake_force", "wheel_grip"]:
			assert_bool(spec.values.has(field)) \
				.override_failure_message("%s defines %s" % [path, field]).is_true()
		assert_int(spec.gear_ratios.size()).is_greater_equal(4)


func test_the_spec_sheet_lists_the_chassis_facts() -> void:
	var selector: PanelContainer = auto_free(preload("res://scripts/car_selector.gd").new())
	add_child(selector)
	var sheet: String = selector._format_attrs(
		{"display_name": "Test Coupe"},
		{"chassis": {"steering": "Rack and pinion", "tires_base": "195/60 R15"}})
	assert_str(sheet).contains("Steering: Rack and pinion")
	assert_str(sheet).contains("Tyres: 195/60 R15")
