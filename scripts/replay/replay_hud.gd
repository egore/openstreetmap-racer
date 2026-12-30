extends CanvasLayer

## The replay's controls: a bar across the top with play/pause, restart, a
## slider to scrub through the run, the clock, the playback speed and the way
## back. Display and input only; the replay player feeds it and acts on it.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const RunSessionScript := preload("res://scripts/run_session.gd")

signal pause_pressed
signal restart_pressed
signal speed_pressed
signal exit_pressed
## The slider was dragged to this many seconds in.
signal seek_requested(time: float)

var _pause_button: Button
var _restart_button: Button
var _speed_button: Button
var _exit_button: Button
var _slider: HSlider
var _clock: Label
var _title: Label


func _ready() -> void:
	layer = 10
	_build_ui()
	_pause_button.pressed.connect(pause_pressed.emit)
	_restart_button.pressed.connect(restart_pressed.emit)
	_speed_button.pressed.connect(speed_pressed.emit)
	_exit_button.pressed.connect(exit_pressed.emit)
	_slider.value_changed.connect(seek_requested.emit)


## Name what is being watched, e.g. "REPLAY  /  KUDOS ATTACK".
func set_title(text: String) -> void:
	_title.text = text


## Show where the replay is. `speed` is the playback rate; `ended` is true once
## it has run to its last frame, when the pause button restarts instead.
func set_state(time: float, duration: float, paused: bool, speed: float, ended: bool) -> void:
	_slider.max_value = maxf(duration, 0.001)
	_slider.set_value_no_signal(time)
	_clock.text = "%s / %s" % [
		RunSessionScript.format_race_time(time), RunSessionScript.format_race_time(duration)]
	_pause_button.text = "REPLAY" if ended else ("PLAY" if paused else "PAUSE")
	_speed_button.text = "%d×" % roundi(speed) if speed >= 1.0 else "%.1f×" % speed


func get_clock_text() -> String:
	return _clock.text


func get_pause_text() -> String:
	return _pause_button.text


func get_speed_text() -> String:
	return _speed_button.text


func _build_ui() -> void:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = InterfaceTheme.create()
	add_child(root)

	var panel := PanelContainer.new()
	panel.name = "Bar"
	var style := InterfaceTheme.panel(Color(0.067, 0.098, 0.11, 0.92), Color("344448"), 0)
	style.content_margin_left = 18
	style.content_margin_right = 18
	style.content_margin_top = 10
	style.content_margin_bottom = 8
	style.border_width_bottom = 3
	style.border_color = InterfaceTheme.ACCENT
	panel.add_theme_stylebox_override("panel", style)
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	# Narrow enough to clear the brand mark and run readout at the top left.
	panel.offset_left = -290
	panel.offset_right = 290
	panel.offset_top = 18
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	root.add_child(panel)

	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 4)
	panel.add_child(stack)

	var heading := HBoxContainer.new()
	stack.add_child(heading)
	_title = InterfaceTheme.label("REPLAY", 12, InterfaceTheme.ACCENT)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading.add_child(_title)
	_clock = InterfaceTheme.label("0:00.0 / 0:00.0", 20, InterfaceTheme.PAPER, true)
	_clock.name = "Clock"
	heading.add_child(_clock)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	stack.add_child(row)
	_pause_button = _button("PAUSE", "PauseButton", 84)
	row.add_child(_pause_button)
	_restart_button = _button("RESTART", "RestartButton", 84)
	row.add_child(_restart_button)
	_slider = HSlider.new()
	_slider.name = "Scrubber"
	_slider.step = 0.0
	_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slider.focus_mode = Control.FOCUS_NONE
	row.add_child(_slider)
	_speed_button = _button("1×", "SpeedButton", 52)
	row.add_child(_speed_button)
	_exit_button = _button("BACK", "ExitButton", 72)
	row.add_child(_exit_button)

	stack.add_child(InterfaceTheme.label(
		"SPACE  PAUSE     ←  →  SEEK 5 S     1  2  3  SPEED     T  CAMERA     ESC  BACK",
		11, InterfaceTheme.MUTED))


## A bar button. Keys are handled by the player, so a button must not take focus
## (or Space would press whichever one was clicked last).
func _button(text: String, node_name: String, width: float) -> Button:
	var button := Button.new()
	button.name = node_name
	button.text = text
	button.focus_mode = Control.FOCUS_NONE
	button.custom_minimum_size = Vector2(width, 32)
	button.add_theme_font_override("font", InterfaceTheme.DISPLAY)
	button.add_theme_font_size_override("font_size", 16)
	return button
