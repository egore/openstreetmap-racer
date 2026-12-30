extends CanvasLayer

## The one menu for both pausing and tuning the game: every option lives here.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const Units := preload("res://scripts/units.gd")

@onready var _units_toggle: CheckButton = $CenterContainer/Panel/Margin/Columns/Settings/UnitsToggle

func _ready() -> void:
	$CenterContainer.theme = InterfaceTheme.create()
	var resume: Button = $CenterContainer/Panel/Margin/Columns/Settings/ResumeButton
	InterfaceTheme.style_primary(resume, 24)
	_units_toggle.button_pressed = Units.is_us()
	_units_toggle.toggled.connect(_on_units_toggled)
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
