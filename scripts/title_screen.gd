extends Control

## The front door: what the game is, and the way into a drive.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const SceneFlowScript := preload("res://scripts/scene_flow.gd")
const RunSessionScript := preload("res://scripts/run_session.gd")
const ProfileStoreScript := preload("res://scripts/profile_store.gd")
const CarSelectorScript := preload("res://scripts/car_selector.gd")
const OptionsPanelScript := preload("res://scripts/options_panel.gd")
const GameOptions := preload("res://scripts/game_options.gd")
const LocationStoreScript := preload("res://scripts/location_store.gd")

var kudos_attack_button: Button
var sprint_button: Button
var free_drive_button: Button
var quit_button: Button
var car_button: Button
var car_selector: PanelContainer
var map_button: Button
var map_panel: PanelContainer
var map_list: ItemList
var options_button: Button
var options_panel: PanelContainer
var best_label: Label
var sprint_best_label: Label

## Where records are read from. Tests point this at a scratch file before _ready.
var profile_path: String = ProfileStoreScript.DEFAULT_PATH


func _ready() -> void:
	theme = InterfaceTheme.create()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build_ui()
	_build_car_selector()
	_build_map_panel()
	_build_options_panel()
	_show_records()
	kudos_attack_button.pressed.connect(_start.bind(RunSessionScript.Mode.KUDOS_ATTACK))
	sprint_button.pressed.connect(_start.bind(RunSessionScript.Mode.SPRINT))
	free_drive_button.pressed.connect(_start.bind(RunSessionScript.Mode.FREE_DRIVE))
	quit_button.pressed.connect(_on_quit_pressed)
	car_button.pressed.connect(car_selector.open)
	map_button.pressed.connect(_open_map_panel)
	map_list.item_selected.connect(_on_map_selected)
	options_button.pressed.connect(_open_options_panel)
	options_panel.music_toggled.connect(_on_music_toggled)
	GameOptions.apply_sound()
	if not GameOptions.get_option(GameOptions.MUSIC):
		$Music.stop()
	kudos_attack_button.grab_focus.call_deferred()


func _start(mode: RunSessionScript.Mode) -> void:
	SceneFlowScript.start_drive(get_tree(), mode)


func _on_quit_pressed() -> void:
	get_tree().quit()


## The two panels share the right-hand side, so only one is open at a time.
func _open_map_panel() -> void:
	options_panel.close()
	map_panel.visible = true


func _open_options_panel() -> void:
	map_panel.visible = false
	options_panel.open()


func _on_music_toggled(enabled: bool) -> void:
	if enabled:
		$Music.play()
	else:
		$Music.stop()


func _on_map_selected(index: int) -> void:
	LocationStoreScript.select(LocationStoreScript.available()[index])
	map_panel.visible = false
	_show_map()
	_show_records()


func _show_map() -> void:
	map_button.text = "MAP: " + _map_name(LocationStoreScript.selected()).to_upper()


static func _map_name(location: String) -> String:
	return "Sample map" if location == LocationStoreScript.DEFAULT else location


## The records of the chosen map: they are kept per map and per mode.
func _show_records() -> void:
	var profile := ProfileStoreScript.new(profile_path)
	var location := LocationStoreScript.selected()
	var attack_key := RunSessionScript.record_key(RunSessionScript.Mode.KUDOS_ATTACK, "", location)
	var runs := profile.runs(attack_key)
	if runs == 0:
		best_label.text = "THREE MINUTES. SCORE AS MUCH STYLE AS YOU CAN."
	else:
		best_label.text = "PERSONAL BEST  %s     ·     %d %s" % [
			RunSessionScript.format_score(profile.best_score(attack_key)), runs, _runs_text(runs)]

	var is_sprint_here := func(key: String) -> bool: return RunSessionScript.is_sprint_key(key, location)
	var sprint_runs := profile.runs_where(is_sprint_here)
	if sprint_runs == 0:
		sprint_best_label.text = "A COURSE ACROSS TOWN. BEAT THE CLOCK."
	else:
		sprint_best_label.text = "BEST TIME  %s     ·     %d %s" % [
			RunSessionScript.format_race_time(profile.best_time_where(is_sprint_here)),
			sprint_runs, _runs_text(sprint_runs)]


static func _runs_text(count: int) -> String:
	return "RUN" if count == 1 else "RUNS"


func _build_ui() -> void:
	var backdrop := ColorRect.new()
	backdrop.color = InterfaceTheme.INK
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)

	var art := TextureRect.new()
	art.texture = preload("res://assets/ui/route-art.svg")
	art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	art.modulate = Color(1, 1, 1, 0.55)
	art.set_anchors_and_offsets_preset(Control.PRESET_RIGHT_WIDE)
	art.offset_left = -700
	art.offset_right = -24
	art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(art)

	var column := VBoxContainer.new()
	column.set_anchors_and_offsets_preset(Control.PRESET_LEFT_WIDE)
	column.offset_left = 72
	column.offset_right = 72 + 460
	column.offset_top = 16
	column.offset_bottom = -48
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_theme_constant_override("separation", 6)
	add_child(column)

	var mark := TextureRect.new()
	mark.texture = preload("res://assets/ui/racer-mark.svg")
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
	mark.custom_minimum_size = Vector2(36, 36)
	mark.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	column.add_child(mark)

	column.add_child(InterfaceTheme.label("REAL STREETS  /  YOUR RACING LINE", 13, InterfaceTheme.ACCENT))
	var title := InterfaceTheme.label("OPENSTREETMAP\nRACER", 54, InterfaceTheme.PAPER, true)
	title.add_theme_constant_override("line_spacing", -18)
	column.add_child(title)
	column.add_child(InterfaceTheme.label(
		"Drive a real city, built live from OpenStreetMap. Drift, thread the\n"
		+ "traffic and chase kudos through streets you might know.",
		16, InterfaceTheme.MUTED))

	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 6)
	column.add_child(gap)

	var menu := VBoxContainer.new()
	menu.name = "Menu"
	menu.custom_minimum_size = Vector2(360, 0)
	menu.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	menu.add_theme_constant_override("separation", 4)
	column.add_child(menu)

	kudos_attack_button = Button.new()
	kudos_attack_button.name = "KudosAttackButton"
	kudos_attack_button.text = "KUDOS ATTACK  →"
	InterfaceTheme.style_primary(kudos_attack_button)
	menu.add_child(kudos_attack_button)

	best_label = InterfaceTheme.label("", 12, InterfaceTheme.MUTED)
	best_label.name = "BestLabel"
	menu.add_child(best_label)

	sprint_button = _mode_button("CHECKPOINT SPRINT")
	sprint_button.name = "SprintButton"
	menu.add_child(sprint_button)

	sprint_best_label = InterfaceTheme.label("", 12, InterfaceTheme.MUTED)
	sprint_best_label.name = "SprintBestLabel"
	menu.add_child(sprint_best_label)

	free_drive_button = _mode_button("FREE DRIVE")
	free_drive_button.name = "FreeDriveButton"
	menu.add_child(free_drive_button)

	car_button = _mode_button("CHOOSE CAR")
	car_button.name = "CarButton"
	menu.add_child(car_button)

	map_button = _mode_button("")
	map_button.name = "MapButton"
	menu.add_child(map_button)

	options_button = _mode_button("OPTIONS")
	options_button.name = "OptionsButton"
	menu.add_child(options_button)

	quit_button = Button.new()
	quit_button.name = "QuitButton"
	quit_button.text = "Quit game"
	quit_button.custom_minimum_size = Vector2(0, 30)
	quit_button.add_theme_font_size_override("font_size", 13)
	menu.add_child(quit_button)

	var controls := InterfaceTheme.label(
		"WASD  DRIVE     SPACE  HANDBRAKE     R  RECOVER     T  CAMERA     N  DESTINATION     M  MAP     ESC  PAUSE / OPTIONS",
		12, InterfaceTheme.MUTED)
	controls.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	controls.offset_left = 72
	controls.offset_top = -40
	controls.offset_bottom = -22
	add_child(controls)

	# ODbL requires the attribution wherever the map data is shown.
	var credit := InterfaceTheme.label("Map data © OpenStreetMap contributors", 12, InterfaceTheme.MUTED)
	credit.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	credit.offset_left = -320
	credit.offset_right = -32
	credit.offset_top = -40
	credit.offset_bottom = -22
	credit.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(credit)


func _mode_button(text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(0, 34)
	button.add_theme_font_override("font", InterfaceTheme.DISPLAY)
	button.add_theme_font_size_override("font_size", 22)
	return button


## The car selector overlay. Added after the rest of the UI so it draws on top.
func _build_car_selector() -> void:
	car_selector = CarSelectorScript.new()
	car_selector.name = "CarSelector"
	add_child(car_selector)


## The options overlay, docked on the right like the map chooser. Added after
## the rest of the UI so it draws on top.
func _build_options_panel() -> void:
	options_panel = OptionsPanelScript.new()
	add_child(options_panel)


## The map chooser: the sample map plus every imported location. Docked on the
## right so the menu stays visible. Added after the rest of the UI so it draws
## on top.
func _build_map_panel() -> void:
	map_panel = PanelContainer.new()
	map_panel.name = "MapPanel"
	map_panel.set_anchors_preset(Control.PRESET_CENTER_RIGHT)
	map_panel.offset_left = -360
	map_panel.offset_right = -48
	map_panel.offset_top = -180
	map_panel.offset_bottom = 180
	map_panel.visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	map_panel.add_child(box)
	box.add_child(InterfaceTheme.label("CHOOSE MAP", 24, InterfaceTheme.PAPER, true))
	map_list = ItemList.new()
	map_list.name = "MapList"
	map_list.custom_minimum_size = Vector2(0, 200)
	map_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var locations := LocationStoreScript.available()
	for location: String in locations:
		map_list.add_item(_map_name(location))
	map_list.select(maxi(0, locations.find(LocationStoreScript.selected())))
	box.add_child(map_list)
	box.add_child(InterfaceTheme.label(
		"Import more with tools/import_location.py", 12, InterfaceTheme.MUTED))
	var back := Button.new()
	back.text = "Back"
	back.pressed.connect(func() -> void: map_panel.visible = false)
	box.add_child(back)
	add_child(map_panel)
	_show_map()
