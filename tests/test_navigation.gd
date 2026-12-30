extends GdUnitTestSuite

## Turn-by-turn directions: which way a turn is announced (X east, Z south, so a
## mix-up mirrors every instruction), how sharp, onto which street, and the
## countdown to it.

const NavigationScript := preload("res://scripts/navigation.gd")
const Units := preload("res://scripts/units.gd")

var _saved_units_path: String


func before_test() -> void:
	_saved_units_path = Units.settings_path
	Units.settings_path = "user://test_navigation_units.json"
	Units.reset()


func after_test() -> void:
	if FileAccess.file_exists(Units.settings_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Units.settings_path))
	Units.settings_path = _saved_units_path
	Units.reset()


## A route driving north (-Z) for 300 m, then 300 m towards `turn_dir`, one
## point every 10 m.
func _l_route(turn_dir: Vector3) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for i: int in range(0, 31):
		pts.append(Vector3(0, 0, -10.0 * i))
	for i: int in range(1, 31):
		pts.append(Vector3(0, 0, -300.0) + turn_dir * 10.0 * i)
	return pts


func _names(count: int, first: String, second: String, switch_at: int) -> Array[String]:
	var names: Array[String] = []
	for i: int in count:
		names.append(first if i < switch_at else second)
	return names


func test_turning_east_from_north_is_a_right_turn() -> void:
	var turns := NavigationScript.plan_turns(_l_route(Vector3.RIGHT))
	assert_int(turns.size()).is_equal(1)
	assert_str(String(turns[0]["text"])).is_equal("turn right")
	assert_float(float(turns[0]["dist"])).is_between(270.0, 310.0)


func test_turning_west_from_north_is_a_left_turn() -> void:
	var turns := NavigationScript.plan_turns(_l_route(Vector3.LEFT))
	assert_str(String(turns[0]["text"])).is_equal("turn left")


func test_turns_are_graded_by_angle() -> void:
	var turn := NavigationScript.plan_turns(_l_route(Vector3(1, 0, -1).normalized()))
	assert_str(String(turn[0]["text"])).is_equal("turn right")
	var sharp := NavigationScript.plan_turns(_l_route(Vector3(1, 0, 1).normalized()))
	assert_str(String(sharp[0]["text"])).is_equal("turn sharp right")
	var u_turn := NavigationScript.plan_turns(_l_route(Vector3(0.05, 0, 1).normalized()))
	assert_str(String(u_turn[0]["text"])).is_equal("make a U-turn")
	var bear := NavigationScript.plan_turns(_l_route(Vector3(0.6, 0, -1).normalized()))
	assert_str(String(bear[0]["text"])).is_equal("bear right")


func test_a_straight_route_has_no_turns() -> void:
	var pts := PackedVector3Array()
	for i: int in 50:
		pts.append(Vector3(0, 0, -10.0 * i))
	assert_array(NavigationScript.plan_turns(pts)).is_empty()


func test_names_the_street_turned_onto() -> void:
	var route := _l_route(Vector3.RIGHT)
	var turns := NavigationScript.plan_turns(route, _names(route.size(), "Main St", "Elm St", 31))
	assert_str(String(turns[0]["text"])).is_equal("turn right onto Elm St")
	var same := NavigationScript.plan_turns(route, _names(route.size(), "Ring", "Ring", 31))
	assert_str(String(same[0]["text"])) \
		.override_failure_message("a bend in the same street names none") \
		.is_equal("turn right")


func test_counts_down_to_the_turn_and_arrives() -> void:
	var nav: CanvasLayer = auto_free(NavigationScript.new())
	add_child(nav)
	nav.set_route(_l_route(Vector3.RIGHT))
	assert_str(nav.instruction_at(Vector3(0, 0, -100))).is_equal("In 200 m, turn right")
	assert_str(nav.instruction_at(Vector3(100, 0, -300))).is_equal("Continue 200 m to destination")
	assert_bool(nav.arrived).is_false()
	assert_str(nav.instruction_at(Vector3(295, 0, -300))).is_equal("You have arrived")
	assert_bool(nav.arrived).is_true()


func test_distances_follow_the_units() -> void:
	assert_str(NavigationScript.format_distance(1234.0)).is_equal("1.2 km")
	Units.set_units(Units.US)
	assert_str(NavigationScript.format_distance(100.0)).is_equal("350 ft")
	assert_str(NavigationScript.format_distance(1609.344)).is_equal("1.0 mi")


func test_corners_a_block_apart_are_separate_turns() -> void:
	# Only the corners are mapped: a jog right and back left onto the same heading.
	var pts := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(0, 0, -200), Vector3(60, 0, -200), Vector3(60, 0, -400),
	])
	var turns := NavigationScript.plan_turns(pts)
	assert_int(turns.size()).is_equal(2)
	assert_str(String(turns[0]["text"])).is_equal("turn right")
	assert_str(String(turns[1]["text"])).is_equal("turn left")


func test_the_instruction_clears_the_run_clock() -> void:
	# In a sprint the directions share the top of the screen with the clock.
	var hud: CanvasLayer = auto_free(preload("res://scripts/run_hud.gd").new())
	add_child(hud)
	var nav: CanvasLayer = auto_free(NavigationScript.new())
	add_child(nav)
	nav.set_route(_l_route(Vector3.RIGHT))
	nav.update(Vector3(0, 0, -100))
	for _i in 3:
		await get_tree().process_frame
	var clock: Control = hud._clock_panel
	var line: Control = nav._label
	assert_float(line.get_global_rect().position.y) \
		.override_failure_message("the instruction starts below the clock panel") \
		.is_greater_equal(clock.get_global_rect().end.y)
	assert_float(line.get_global_rect().end.y) \
		.override_failure_message("and ends above the split times") \
		.is_less_equal(hud._split_label.get_global_rect().position.y)
