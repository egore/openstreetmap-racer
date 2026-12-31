extends CanvasLayer

## The one menu for both pausing and tuning the game: every option lives here.
##
## Options shared with the title screen's options panel are loaded from, and
## saved to, GameOptions; main.gd applies them to the world.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const Units := preload("res://scripts/units.gd")
const GameOptions := preload("res://scripts/game_options.gd")

## Toggle node -> the GameOptions key it shows.
const OPTION_TOGGLES := {
	"SoundToggle": GameOptions.SOUND,
	"MusicToggle": GameOptions.MUSIC,
	"DayNightToggle": GameOptions.DAYTIME,
	"WetWeatherToggle": GameOptions.WET_ROADS,
	"SpeedBlurToggle": GameOptions.MOTION_BLUR,
	"GrassToggle": GameOptions.GRASS,
	"DebugLabelsToggle": GameOptions.DEBUG_LABELS,
	"FrameTracerToggle": GameOptions.FRAME_TRACER,
}

@onready var _units_toggle: CheckButton = $CenterContainer/Panel/Margin/Columns/Settings/UnitsToggle

func _ready() -> void:
	$CenterContainer.theme = InterfaceTheme.create()
	var resume: Button = $CenterContainer/Panel/Margin/Columns/Settings/ResumeButton
	InterfaceTheme.style_primary(resume, 24)
	_units_toggle.button_pressed = Units.is_us()
	_units_toggle.toggled.connect(_on_units_toggled)
	for node_name: String in OPTION_TOGGLES:
		var toggle: CheckButton = $CenterContainer/Panel/Margin/Columns/Settings.get_node(node_name)
		var key: String = OPTION_TOGGLES[node_name]
		toggle.button_pressed = GameOptions.get_option(key)
		toggle.toggled.connect(func(on: bool) -> void: GameOptions.set_option(key, on))
	visibility_changed.connect(_focus_resume)

func _on_units_toggled(us: bool) -> void:
	Units.set_units(Units.US if us else Units.METRIC)

func _focus_resume() -> void:
	if not visible:
		return
	# Layout can assign focus to the first toggle when the menu is first revealed.
	await get_tree().process_frame
	if visible:
		$CenterContainer/Panel/Margin/Columns/Settings/ResumeButton.grab_focus()
