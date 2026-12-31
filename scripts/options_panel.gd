extends PanelContainer

## The title screen's options: the same settings as the pause menu, for setting
## up a drive before it starts. Saved through GameOptions, Units and
## VehicleCatalog, so the pause menu and the drive that follows agree.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const Units := preload("res://scripts/units.gd")
const GameOptions := preload("res://scripts/game_options.gd")
const FrameTracerScript := preload("res://scripts/frame_tracer.gd")

signal music_toggled(enabled: bool)

## [GameOptions key, text when on, text when off], in the order of the pause menu.
const OPTIONS := [
	[GameOptions.SOUND, "Sound", "Sound"],
	[GameOptions.MUSIC, "Background music", "Background music"],
	[GameOptions.DAYTIME, "Daytime", "Nighttime"],
	[GameOptions.WET_ROADS, "Wet roads", "Wet roads"],
	[GameOptions.MOTION_BLUR, "Motion blur", "Motion blur"],
	[GameOptions.GRASS, "Grass detail", "Grass detail"],
]
const DEVELOPER_OPTIONS := [
	[GameOptions.DEBUG_LABELS, "Map debug labels", "Map debug labels"],
	[GameOptions.FRAME_TRACER, "Frame tracer", "Frame tracer"],
]

var assists_toggle: CheckButton
var units_toggle: CheckButton
var back_button: Button
var _toggles: Dictionary = {}
var _texts: Dictionary = {}


func _init() -> void:
	name = "OptionsPanel"
	set_anchors_preset(Control.PRESET_CENTER_RIGHT)
	offset_left = -400
	offset_right = -48
	offset_top = -290
	offset_bottom = 290
	visible = false
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	add_child(box)
	box.add_child(InterfaceTheme.label("OPTIONS", 24, InterfaceTheme.PAPER, true))
	for option: Array in OPTIONS:
		box.add_child(_option_toggle(option))
	assists_toggle = _toggle("DrivingAssistsToggle", "Driving assists")
	assists_toggle.toggled.connect(_on_assists_toggled)
	box.add_child(assists_toggle)
	units_toggle = _toggle("UnitsToggle", "US units (mph)")
	units_toggle.toggled.connect(_on_units_toggled)
	box.add_child(units_toggle)
	box.add_child(InterfaceTheme.label("DEVELOPER TOOLS", 12, InterfaceTheme.MUTED))
	for option: Array in DEVELOPER_OPTIONS:
		box.add_child(_option_toggle(option))
	var gap := Control.new()
	gap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(gap)
	back_button = Button.new()
	back_button.name = "BackButton"
	back_button.text = "Back"
	back_button.pressed.connect(close)
	box.add_child(back_button)


func open() -> void:
	_load()
	visible = true
	back_button.grab_focus()


func close() -> void:
	visible = false


func toggle_for(key: String) -> CheckButton:
	return _toggles[key]


func _option_toggle(option: Array) -> CheckButton:
	var key: String = option[0]
	var toggle := _toggle(key, option[1])
	toggle.toggled.connect(_on_option_toggled.bind(key))
	_toggles[key] = toggle
	_texts[key] = [option[1], option[2]]
	return toggle


func _toggle(toggle_name: String, text: String) -> CheckButton:
	var toggle := CheckButton.new()
	toggle.name = toggle_name
	toggle.text = text
	toggle.custom_minimum_size = Vector2(0, 38)
	return toggle


## Show what is stored. Done on every opening so the panel never shows more
## than what a drive would start with.
func _load() -> void:
	for key: String in _toggles:
		_toggles[key].set_pressed_no_signal(GameOptions.get_option(key))
	_toggles[GameOptions.FRAME_TRACER].set_pressed_no_signal(
		GameOptions.get_option(GameOptions.FRAME_TRACER) or FrameTracerScript.is_enabled())
	for key: String in _toggles:
		_show_text(key)
	assists_toggle.set_pressed_no_signal(VehicleCatalog.driver_aids())
	units_toggle.set_pressed_no_signal(Units.is_us())


func _show_text(key: String) -> void:
	var toggle: CheckButton = _toggles[key]
	toggle.text = _texts[key][0 if toggle.button_pressed else 1]


func _on_option_toggled(enabled: bool, key: String) -> void:
	GameOptions.set_option(key, enabled)
	_show_text(key)
	match key:
		GameOptions.MUSIC:
			music_toggled.emit(enabled)
		GameOptions.FRAME_TRACER:
			FrameTracerScript.set_enabled(enabled)


func _on_assists_toggled(enabled: bool) -> void:
	VehicleCatalog.select(VehicleCatalog.selected_id(), enabled)


func _on_units_toggled(us: bool) -> void:
	Units.set_units(Units.US if us else Units.METRIC)
