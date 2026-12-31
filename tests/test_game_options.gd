extends GdUnitTestSuite

## The options both menus share: defaults when nothing was chosen, a choice
## that survives a restart, and no clobbering of the display units stored in
## the same file.

const GameOptions := preload("res://scripts/game_options.gd")
const Units := preload("res://scripts/units.gd")
const OptionsPanelScript := preload("res://scripts/options_panel.gd")
const PauseMenuScene := preload("res://scenes/main.tscn")

const SCRATCH := "user://test_game_options_settings.json"

var _saved_options_path: String
var _saved_units_path: String


func before_test() -> void:
	_saved_options_path = GameOptions.settings_path
	_saved_units_path = Units.settings_path
	GameOptions.settings_path = SCRATCH
	Units.settings_path = SCRATCH
	_remove_scratch()
	Units.reset()


func after_test() -> void:
	_remove_scratch()
	GameOptions.settings_path = _saved_options_path
	Units.settings_path = _saved_units_path
	Units.reset()


func _remove_scratch() -> void:
	if FileAccess.file_exists(SCRATCH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SCRATCH))


func test_defaults_without_a_settings_file() -> void:
	assert_bool(GameOptions.get_option(GameOptions.SOUND)).override_failure_message("sound is on by default").is_true()
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).override_failure_message("music is on by default").is_true()
	assert_bool(GameOptions.get_option(GameOptions.DAYTIME)).is_true()
	assert_bool(GameOptions.get_option(GameOptions.WET_ROADS)).is_false()
	assert_bool(GameOptions.get_option(GameOptions.MOTION_BLUR)).is_true()
	assert_bool(GameOptions.get_option(GameOptions.GRASS)).is_true()
	assert_bool(GameOptions.get_option(GameOptions.DEBUG_LABELS)).is_false()
	assert_bool(GameOptions.get_option(GameOptions.FRAME_TRACER)).is_false()


func test_a_choice_is_remembered_and_keeps_the_units() -> void:
	Units.set_units(Units.US)
	GameOptions.set_option(GameOptions.MUSIC, false)
	GameOptions.set_option(GameOptions.WET_ROADS, true)
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).is_false()
	assert_bool(GameOptions.get_option(GameOptions.WET_ROADS)).is_true()
	Units.reset()
	assert_bool(Units.is_us()).override_failure_message("units survive an option write").is_true()
	GameOptions.set_option(GameOptions.GRASS, false)
	Units.set_units(Units.METRIC)
	assert_bool(GameOptions.get_option(GameOptions.GRASS)).override_failure_message("options survive a units write").is_false()
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).is_false()


func test_sound_option_mutes_the_master_bus() -> void:
	var master := AudioServer.get_bus_index(&"Master")
	GameOptions.set_option(GameOptions.SOUND, false)
	assert_bool(AudioServer.is_bus_mute(master)).override_failure_message("sound off mutes everything").is_true()
	GameOptions.set_option(GameOptions.SOUND, true)
	assert_bool(AudioServer.is_bus_mute(master)).is_false()


func test_unknown_keys_and_junk_are_ignored() -> void:
	GameOptions.set_option("nonsense", true)
	assert_bool(FileAccess.file_exists(SCRATCH)).is_false()
	var file := FileAccess.open(SCRATCH, FileAccess.WRITE)
	file.store_string("{\"music\": \"maybe\"}")
	file.close()
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).is_true()


func test_options_panel_shows_and_saves_the_options() -> void:
	GameOptions.set_option(GameOptions.MUSIC, false)
	var panel: PanelContainer = auto_free(OptionsPanelScript.new())
	add_child(panel)
	var heard: Array[bool] = []
	panel.music_toggled.connect(func(on: bool) -> void: heard.append(on))
	assert_bool(panel.visible).is_false()
	panel.open()
	assert_bool(panel.visible).is_true()
	var music: CheckButton = panel.toggle_for(GameOptions.MUSIC)
	assert_bool(music.button_pressed).is_false()
	assert_bool(panel.toggle_for(GameOptions.GRASS).button_pressed).is_true()

	music.button_pressed = true
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).is_true()
	assert_array(heard).is_equal([true])

	var day: CheckButton = panel.toggle_for(GameOptions.DAYTIME)
	assert_str(day.text).is_equal("Daytime")
	day.button_pressed = false
	assert_bool(GameOptions.get_option(GameOptions.DAYTIME)).is_false()
	assert_str(day.text).is_equal("Nighttime")

	panel.units_toggle.button_pressed = true
	assert_bool(Units.is_us()).is_true()
	panel.back_button.pressed.emit()
	assert_bool(panel.visible).is_false()


func test_pause_menu_loads_and_saves_the_music_option() -> void:
	GameOptions.set_option(GameOptions.MUSIC, false)
	var scene := PauseMenuScene.instantiate()
	scene.get_node("Car")._engine_sound.free()
	var menu: CanvasLayer = scene.get_node("PauseMenu")
	scene.remove_child(menu)
	scene.free()
	add_child(menu)
	auto_free(menu)
	var toggle: CheckButton = menu.get_node("CenterContainer/Panel/Margin/Columns/Settings/MusicToggle")
	assert_bool(toggle.button_pressed).is_false()
	toggle.button_pressed = true
	assert_bool(GameOptions.get_option(GameOptions.MUSIC)).is_true()
