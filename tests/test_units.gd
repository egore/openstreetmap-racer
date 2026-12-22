extends GdUnitTestSuite

## Display units: metric unless the player chose US, conversions only touch what
## is shown, and the choice survives a restart (a fresh read of the settings
## file) without clobbering other settings stored next to it.

const Units := preload("res://scripts/units.gd")

const SCRATCH := "user://test_units_settings.json"

var _saved_path: String


func before_test() -> void:
	_saved_path = Units.settings_path
	Units.settings_path = SCRATCH
	_remove_scratch()
	Units.reset()


func after_test() -> void:
	_remove_scratch()
	Units.settings_path = _saved_path
	Units.reset()


func _remove_scratch() -> void:
	if FileAccess.file_exists(SCRATCH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SCRATCH))


func test_defaults_to_metric() -> void:
	assert_str(Units.units()).override_failure_message("no settings file -> metric") \
		.is_equal(Units.METRIC)
	assert_str(Units.speed_unit()).is_equal("KM/H")
	assert_float(Units.speed_value(100.0)).is_equal_approx(100.0, 0.001)
	assert_str(Units.format_speed_kmh(88.4)).is_equal("88 km/h")
	assert_str(Units.format_distance_m(1250.0)).is_equal("1.25 km")
	assert_str(Units.format_short_m(100.0)).is_equal("100 m")


func test_us_units_convert_for_display() -> void:
	Units.set_units(Units.US)
	assert_str(Units.speed_unit()).is_equal("MPH")
	assert_float(Units.speed_value(100.0)) \
		.override_failure_message("100 km/h is ~62 mph").is_equal_approx(62.14, 0.01)
	assert_str(Units.format_speed_kmh(100.0)).is_equal("62 mph")
	assert_str(Units.format_distance_m(1609.344)).is_equal("1.00 mi")
	assert_str(Units.format_short_m(152.4)).is_equal("500 ft")


func test_choice_survives_a_restart() -> void:
	Units.set_units(Units.US)
	Units.reset()
	assert_bool(Units.is_us()).override_failure_message("US is read back from disk").is_true()


func test_unknown_units_are_ignored() -> void:
	Units.set_units("imperial")
	assert_str(Units.units()).is_equal(Units.METRIC)
	assert_bool(FileAccess.file_exists(SCRATCH)) \
		.override_failure_message("an unknown value is not persisted").is_false()


func test_other_settings_are_kept() -> void:
	var file := FileAccess.open(SCRATCH, FileAccess.WRITE)
	file.store_string(JSON.stringify({"volume": 0.5}))
	file.close()
	Units.set_units(Units.US)
	var stored: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(SCRATCH))
	assert_float(float(stored.get("volume", 0.0))).is_equal_approx(0.5, 0.001)
	assert_str(String(stored.get("units", ""))).is_equal(Units.US)
