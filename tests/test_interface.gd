extends GdUnitTestSuite

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const Units := preload("res://scripts/units.gd")
const MainScene := preload("res://scenes/main.tscn")
const SETTINGS := "CenterContainer/Panel/Margin/Columns/Settings/"

func _make_menu() -> CanvasLayer:
	var scene := MainScene.instantiate()
	# The car parents its engine in _ready, which this UI-only fixture never runs.
	scene.get_node("Car")._engine_sound.free()
	var menu: CanvasLayer = scene.get_node("PauseMenu")
	scene.remove_child(menu)
	scene.free()
	add_child(menu)
	auto_free(menu)
	return menu

func test_menu_keeps_all_game_controls() -> void:
	var menu := _make_menu()
	for name in ["SoundToggle", "MusicToggle", "DayNightToggle", "WetWeatherToggle", "SpeedBlurToggle", "GrassToggle", "DrivingAssistsToggle", "UnitsToggle", "DebugLabelsToggle", "FrameTracerToggle"]:
		assert_object(menu.get_node(SETTINGS + name)).is_instanceof(CheckButton)
	for name in ["ResumeButton", "ExitRow/MainMenuButton", "ExitRow/QuitButton", "DumpFrameTimesButton"]:
		assert_object(menu.get_node(SETTINGS + name)).is_instanceof(Button)

func test_opening_menu_focuses_resume() -> void:
	var menu := _make_menu()
	menu.visible = true
	await get_tree().process_frame
	var resume: Button = menu.get_node(SETTINGS + "ResumeButton")
	assert_bool(resume.has_focus()).is_true()

func test_menu_fits_default_viewport_height() -> void:
	var menu := _make_menu()
	menu.visible = true
	await get_tree().process_frame
	var panel: Control = menu.get_node("CenterContainer/Panel")
	assert_float(panel.get_combined_minimum_size().y).is_less_equal(664.0)
	assert_float(panel.get_combined_minimum_size().x).is_less_equal(900.0)

func test_theme_bundles_fonts_and_switch_icons() -> void:
	var theme := InterfaceTheme.create()
	assert_object(theme.default_font).is_not_null()
	assert_bool(theme.has_icon("checked", "CheckButton")).is_true()
	assert_bool(theme.has_icon("unchecked", "CheckButton")).is_true()
	assert_bool(theme.has_stylebox("focus", "Button")).is_true()

func test_units_toggle_switches_the_display_units() -> void:
	var saved_path := Units.settings_path
	Units.settings_path = "user://_test_pause_units.json"
	Units.set_units(Units.METRIC)
	var menu := _make_menu()
	var toggle: CheckButton = menu.get_node(SETTINGS + "UnitsToggle")
	assert_bool(toggle.button_pressed).is_false()
	toggle.button_pressed = true
	assert_bool(Units.is_us()).override_failure_message("the toggle switches to US").is_true()
	toggle.button_pressed = false
	assert_bool(Units.is_us()).is_false()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Units.settings_path))
	Units.settings_path = saved_path
	Units.reset()

func test_toggles_keep_their_outline_under_the_cursor() -> void:
	var theme := InterfaceTheme.create()
	for type in ["Button", "CheckButton"]:
		var style := theme.get_stylebox("hover_pressed", type) as StyleBoxFlat
		assert_object(style).is_not_null()
		assert_int(style.border_width_left).is_greater(0)
		assert_object(style.border_color).is_equal(InterfaceTheme.ACCENT)
