extends PanelContainer

## Car selector overlay for the title screen.
##
## Lists the cars of VehicleCatalog with a spec-sheet summary of each (from its
## spec JSON, when it has one) and a 3D preview: drag to orbit, mouse wheel to
## zoom, slow auto-rotation until the first drag. Entries whose model is missing
## still show their attributes but cannot be chosen.

const InterfaceTheme := preload("res://scripts/interface_theme.gd")
const Units := preload("res://scripts/units.gd")

const LB_TO_KG := 0.453592
## Spec-sheet lines of a spec's chassis section, in order: key -> label.
const CHASSIS_LINES := {
	"weight_distribution": "Weight distribution",
	"steering": "Steering",
	"brakes": "Brakes",
	"tires_base": "Tyres",
}
const IN_TO_M := 0.0254

## Point the preview camera orbits, roughly the middle of a car's body.
const PREVIEW_TARGET := Vector3(0.0, 0.6, 0.0)
const AUTO_ROTATE_SPEED := 0.5
const MIN_DISTANCE := 4.0
const MAX_DISTANCE := 14.0

var _catalog: Array[Dictionary] = []
var _index: int = 0
var _list: ItemList
var _attrs: Label
var _status: Label
var _select_button: Button
var _aids_toggle: CheckButton
var _pivot: Node3D
var _camera: Camera3D
var _model: Node3D
var _yaw: float = 0.6
var _pitch: float = 0.32
var _distance: float = 7.5
var _dragging: bool = false
var _auto_rotate: bool = true


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false
	_build_ui()
	_load_catalog()


func open() -> void:
	visible = true
	_aids_toggle.button_pressed = VehicleCatalog.driver_aids()
	_auto_rotate = true
	_show_entry(_index)


func _process(delta: float) -> void:
	if visible and _auto_rotate and not _dragging:
		_yaw += delta * AUTO_ROTATE_SPEED
		_update_camera()


func _load_catalog() -> void:
	_catalog = VehicleCatalog.entries()
	_list.clear()
	var selected := VehicleCatalog.selected_id()
	for i: int in _catalog.size():
		var entry := _catalog[i]
		_list.add_item(String(entry.get("display_name", entry.get("id", "?"))))
		if String(entry.get("id", "")) == selected:
			_index = i
	if not _catalog.is_empty():
		_list.select(_index)


func _show_entry(i: int) -> void:
	if _catalog.is_empty():
		_attrs.text = "No vehicles in " + VehicleCatalog.CATALOG_PATH
		_select_button.disabled = true
		return
	_index = clampi(i, 0, _catalog.size() - 1)
	var entry := _catalog[_index]
	_attrs.text = _format_attrs(entry, _read_json(String(entry.get("spec", ""))))
	_load_preview(entry)
	_select_button.disabled = _model == null
	_status.text = "" if _model != null else "Cannot load car: " + String(entry.get("model", ""))


func _read_json(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


## A readable spec-sheet summary, grouped like a magazine road test. Sections the
## spec does not have are left out.
func _format_attrs(entry: Dictionary, spec: Dictionary) -> String:
	var engine: Dictionary = spec.get("engine", {})
	var drive: Dictionary = spec.get("drivetrain", {})
	var chassis: Dictionary = spec.get("chassis", {})
	var lines: Array[String] = [String(entry.get("display_name", "")), ""]
	if not engine.is_empty():
		lines.append("ENGINE")
		lines.append("  %s %s" % [engine.get("code", ""), engine.get("type", "")])
		if engine.has("power_hp"):
			lines.append("  %s hp @ %s rpm · %s lb-ft @ %s rpm" % [
				_num(engine["power_hp"]), _num(engine.get("power_rpm", "?")),
				_num(engine.get("torque_lb_ft", "?")), _num(engine.get("torque_rpm", "?"))])
		if engine.has("redline_rpm"):
			lines.append("  Redline %s rpm" % _num(engine["redline_rpm"]))
		if engine.has("character"):
			lines.append("  %s" % engine["character"])
	if not drive.is_empty():
		lines.append("")
		lines.append("DRIVETRAIN")
		lines.append("  %s" % drive.get("gearbox", ""))
		lines.append("  %s" % drive.get("layout", ""))
	if not chassis.is_empty():
		lines.append("")
		lines.append("CHASSIS")
		if Units.is_us():
			lines.append("  %s lb · wheelbase %s in" % [
				_num(chassis.get("curb_weight_lb", "?")), _num(chassis.get("wheelbase_in", "?"))])
			lines.append("  %s L x %s W x %s H in" % [
				_num(chassis.get("length_in", "?")), _num(chassis.get("width_in", "?")),
				_num(chassis.get("height_in", "?"))])
		else:
			lines.append("  %d kg · wheelbase %.2f m" % [
				roundi(float(chassis.get("curb_weight_lb", 0.0)) * LB_TO_KG),
				float(chassis.get("wheelbase_in", 0.0)) * IN_TO_M])
			lines.append("  %.2f L x %.2f W x %.2f H m" % [
				float(chassis.get("length_in", 0.0)) * IN_TO_M,
				float(chassis.get("width_in", 0.0)) * IN_TO_M,
				float(chassis.get("height_in", 0.0)) * IN_TO_M])
		for key: String in CHASSIS_LINES:
			if chassis.has(key):
				lines.append("  %s: %s" % [CHASSIS_LINES[key], chassis[key]])
	if spec.is_empty():
		lines.append("Stock tune")
	return "\n".join(lines)


## A JSON number without a trailing ".0" when it is whole.
static func _num(v: Variant) -> String:
	if v is float and v == floorf(v):
		return str(int(v))
	return str(v)


## Use the same rig and fallback as the driving scene.
func _load_preview(entry: Dictionary) -> void:
	if _model != null:
		_model.queue_free()
	_model = VehicleCatalog.instantiate_model(entry)
	if _model == null:
		return
	_pivot.add_child(_model)
	if bool(entry.get("paint", false)):
		CarPaint.new().apply_to(_model, CarPaint.DEFAULT_PAINT_COLOR)
	_update_camera()


func _update_camera() -> void:
	if _camera == null:
		return
	var offset := Vector3(
		sin(_yaw) * cos(_pitch), sin(_pitch), cos(_yaw) * cos(_pitch)) * _distance
	_camera.position = PREVIEW_TARGET + offset
	_camera.look_at(PREVIEW_TARGET, Vector3.UP)


func _on_preview_input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button != null:
		if button.button_index == MOUSE_BUTTON_LEFT:
			_dragging = button.pressed
			if button.pressed:
				_auto_rotate = false
		elif button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_UP:
			_distance = clampf(_distance * 0.9, MIN_DISTANCE, MAX_DISTANCE)
			_update_camera()
		elif button.pressed and button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_distance = clampf(_distance * 1.1, MIN_DISTANCE, MAX_DISTANCE)
			_update_camera()
		return
	var motion := event as InputEventMouseMotion
	if motion != null and _dragging:
		_yaw -= motion.relative.x * 0.01
		_pitch = clampf(_pitch + motion.relative.y * 0.01, -0.1, 1.2)
		_update_camera()


func _on_select_pressed() -> void:
	VehicleCatalog.select(String(_catalog[_index].get("id", "")), _aids_toggle.button_pressed)
	visible = false


func _build_ui() -> void:
	var margin := MarginContainer.new()
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 32)
	add_child(margin)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 24)
	margin.add_child(columns)

	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(340, 0)
	left.add_theme_constant_override("separation", 10)
	columns.add_child(left)
	left.add_child(InterfaceTheme.label("CHOOSE YOUR CAR", 28, InterfaceTheme.PAPER, true))
	_list = ItemList.new()
	_list.custom_minimum_size = Vector2(0, 96)
	_list.item_selected.connect(_show_entry)
	left.add_child(_list)
	_attrs = InterfaceTheme.label("", 13, InterfaceTheme.MUTED)
	_attrs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_attrs.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_attrs.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(_attrs)
	_status = InterfaceTheme.label("", 13, InterfaceTheme.ACCENT)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(_status)
	# Real cars of the coupes' era had none of these; the player decides.
	_aids_toggle = CheckButton.new()
	_aids_toggle.name = "DriverAidsToggle"
	_aids_toggle.text = "Driving aids (traction control, ABS, stability)"
	_aids_toggle.button_pressed = VehicleCatalog.driver_aids()
	left.add_child(_aids_toggle)
	_select_button = Button.new()
	_select_button.name = "SelectButton"
	_select_button.text = "DRIVE THIS CAR"
	InterfaceTheme.style_primary(_select_button, 20)
	_select_button.pressed.connect(_on_select_pressed)
	left.add_child(_select_button)
	var back := Button.new()
	back.text = "Back"
	back.pressed.connect(func() -> void: visible = false)
	left.add_child(back)

	var viewport_container := SubViewportContainer.new()
	viewport_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	viewport_container.size_flags_vertical = Control.SIZE_EXPAND_FILL
	viewport_container.stretch = true
	viewport_container.gui_input.connect(_on_preview_input)
	columns.add_child(viewport_container)

	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	viewport.size = Vector2i(800, 600)
	viewport_container.add_child(viewport)

	var world := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = InterfaceTheme.INK
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.7, 0.75, 0.85)
	environment.ambient_light_energy = 0.8
	world.environment = environment
	viewport.add_child(world)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, -30, 0)
	viewport.add_child(sun)

	# A low turntable disc for the car to stand on.
	var ground := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 3.4
	disc.bottom_radius = 3.4
	disc.height = 0.08
	ground.mesh = disc
	ground.position.y = -0.04
	viewport.add_child(ground)

	_pivot = Node3D.new()
	viewport.add_child(_pivot)
	_camera = Camera3D.new()
	viewport.add_child(_camera)
	_update_camera()
