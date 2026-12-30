class_name VehicleCatalog
extends RefCounted

## The cars the player can choose from, and which one is chosen.
##
## res://data/vehicles/catalog.json lists one entry per car:
##
##   id               stable key, persisted as the player's choice
##   display_name     shown in the car selector
##   model            the car's scene (.glb/.blend); it must have the wheel nodes
##                    Wheel_Front_Left/Right and Wheel_Rear_Left/Right, nose +Z,
##                    ground at y = 0 (after model_scale/model_offset)
##   model_scale      optional uniform scale of the model (default 1)
##   model_offset     optional [x, y, z] position of the model (default origin)
##   wheel_positions  { "front": [x, y, z], "rear": [x, y, z] } of the left
##                    wheels; the right ones are mirrored
##   spec             optional VehicleSpec JSON for the car's tuning
##   paint            optional, true to repaint the model with CarPaint
##
## Adding a car is a model, an optional spec and a catalog entry; no code.

const CATALOG_PATH := "res://data/vehicles/catalog.json"
const WHEEL_NAMES := ["Wheel_Front_Right", "Wheel_Front_Left", "Wheel_Rear_Right", "Wheel_Rear_Left"]

## Local GLBs are imported by the editor and excluded from distribution.
static var override_dir: String = "res://scenes/models/overrides"

## Where the player's choice is stored. Tests point this at a scratch file.
static var selection_path: String = "user://vehicle_selection.json"


## Every catalog entry, in catalog order. Empty when the catalog is missing.
static func entries(path: String = CATALOG_PATH) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not FileAccess.file_exists(path):
		return out
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		push_warning("VehicleCatalog: %s is not a JSON object" % path)
		return out
	for entry: Variant in (parsed as Dictionary).get("vehicles", []):
		if entry is Dictionary:
			out.append(entry)
	return out


## The entry with this id, or {} when there is none.
static func find(id: String, path: String = CATALOG_PATH) -> Dictionary:
	for entry: Dictionary in entries(path):
		if String(entry.get("id", "")) == id:
			return entry
	return {}


## Id of the car the player chose, or "" for the scene's own car.
static func selected_id() -> String:
	return String(_read_selection().get("id", ""))


## Whether the player drives with the driver aids (traction control, ABS,
## stability control) on. On unless switched off in the car selector.
static func driver_aids() -> bool:
	return bool(_read_selection().get("driver_aids", true))


## The chosen car's entry, or {} for the scene's own car.
static func selected_entry(path: String = CATALOG_PATH) -> Dictionary:
	var id := selected_id()
	return {} if id.is_empty() else find(id, path)


## Resolve only the car being shown or driven. Keep the catalog and the saved
## choice independent of local files. Reuse the main scene's stock model when
## applicable, including when a local replacement fails validation.
static func instantiate_model(entry: Dictionary, existing: Node3D = null) -> Node3D:
	var id := String(entry.get("id", ""))
	var bundled := String(entry.get("model", ""))
	var model: Node3D
	if not override_dir.is_empty() and id.is_valid_filename():
		var path := override_dir.path_join(id + ".glb")
		model = _load_rig(path)
		if model == null and FileAccess.file_exists(path):
			push_warning("VehicleCatalog: invalid override %s; using %s" % [path, bundled])
	if model == null:
		if existing != null and existing.scene_file_path == bundled:
			return existing
		model = _load_rig(bundled)
	if model != null:
		model.scale = Vector3.ONE * float(entry.get("model_scale", 1.0))
		model.position = vec3(entry.get("model_offset", null))
	return model


static func _load_rig(path: String) -> Node3D:
	if path.is_empty() or not ResourceLoader.exists(path, "PackedScene"):
		return null
	var scene := load(path) as PackedScene
	if scene == null or not scene.can_instantiate():
		return null
	var model := scene.instantiate()
	if model == null:
		return null
	if not model is Node3D:
		model.free()
		return null
	for wheel_name: String in WHEEL_NAMES:
		if not model.get_node_or_null(wheel_name) is Node3D:
			model.free()
			return null
	return model as Node3D


## Remember `id` as the player's car, driven with or without the driver aids.
static func select(id: String, with_driver_aids: bool = true) -> void:
	var file := FileAccess.open(selection_path, FileAccess.WRITE)
	if file == null:
		push_warning("VehicleCatalog: cannot write %s" % selection_path)
		return
	file.store_string(JSON.stringify({"id": id, "driver_aids": with_driver_aids}))


static func _read_selection() -> Dictionary:
	if not FileAccess.file_exists(selection_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(selection_path))
	return parsed if parsed is Dictionary else {}


## Read an [x, y, z] array as a Vector3, or `fallback` when it is not one.
static func vec3(value: Variant, fallback: Vector3 = Vector3.ZERO) -> Vector3:
	if value is Array and (value as Array).size() == 3:
		return Vector3(float(value[0]), float(value[1]), float(value[2]))
	return fallback
