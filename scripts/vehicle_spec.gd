class_name VehicleSpec
extends RefCounted

## Real-world data for one car (see data/vehicles/), mapped onto the arcade
## tuning fields of CarController.
##
## The spec file is a JSON object of loosely grouped facts:
##
##   chassis.curb_weight_lb     -> mass
##   engine.power_hp            -> engine force (relative to the stock ~160 hp)
##   drivetrain.gear_ratios     -> gear bands (Transmission.set_gear_ratios)
##   tuning.top_speed_mph       -> max_speed
##   tuning.brake_force, max_steer_angle, steering_rate,
##     steering_return_rate, wheel_grip, handbrake_rear_friction
##                              -> the controller field of the same name
##   tuning.driver_aids         -> false switches TC, ABS and stability off
##   tuning.paint_color         -> body colour ("#rrggbb")
##
## Every entry is optional: whatever a spec leaves out keeps the controller's
## own value. The mapping aims at the car's character (light or heavy, modest or
## strong, narrow or wide tyres), not at a physics simulation of it.

const LB_TO_KG := 0.453592
const MPH_TO_MS := 0.44704

## Engine power of the stock tune, which engine_force_value is balanced for.
const STOCK_POWER_HP := 160.0
## Engine force is held within this share of the stock force, so a weak engine
## still pulls away and a strong one does not wheelspin in every gear.
const MIN_ENGINE_SCALE := 0.45
const MAX_ENGINE_SCALE := 1.0

const _TUNING_FIELDS := [
	"brake_force", "max_steer_angle", "steering_rate", "steering_return_rate",
	"wheel_grip", "handbrake_rear_friction",
]

## The spec's display name, or "" when it has none.
var display_name: String = ""
## Controller field name -> value, only for what the spec defines. Keys are
## mass, max_speed, engine_scale and the _TUNING_FIELDS.
var values: Dictionary = {}
## Gear ratios, 1st gear first; empty keeps the default gearbox.
var gear_ratios := PackedFloat32Array()
## False when the spec says the car has no driver aids; true otherwise.
var driver_aids: bool = true
## Body colour, or null to keep the controller's paint.
var paint_color: Variant = null


## Read a spec file. Returns null when the path is empty, missing or not a JSON
## object.
static func load_file(path: String) -> VehicleSpec:
	if path.is_empty() or not FileAccess.file_exists(path):
		return null
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		push_warning("VehicleSpec: %s is not a JSON object" % path)
		return null
	return from_dict(parsed)


static func from_dict(spec: Dictionary) -> VehicleSpec:
	var out := VehicleSpec.new()
	out.display_name = String(spec.get("display_name", ""))
	var chassis: Dictionary = spec.get("chassis", {})
	var engine: Dictionary = spec.get("engine", {})
	var drivetrain: Dictionary = spec.get("drivetrain", {})
	var tuning: Dictionary = spec.get("tuning", {})

	var curb_lb := float(chassis.get("curb_weight_lb", 0.0))
	if curb_lb > 0.0:
		out.values["mass"] = curb_lb * LB_TO_KG
	var top_mph := float(tuning.get("top_speed_mph", 0.0))
	if top_mph > 0.0:
		out.values["max_speed"] = top_mph * MPH_TO_MS
	var hp := float(engine.get("power_hp", 0.0))
	if hp > 0.0:
		out.values["engine_scale"] = clampf(hp / STOCK_POWER_HP, MIN_ENGINE_SCALE, MAX_ENGINE_SCALE)
	for field: String in _TUNING_FIELDS:
		if tuning.has(field):
			out.values[field] = float(tuning[field])

	for ratio: Variant in drivetrain.get("gear_ratios", []):
		out.gear_ratios.append(float(ratio))
	out.driver_aids = bool(tuning.get("driver_aids", true))
	var paint := String(tuning.get("paint_color", ""))
	if Color.html_is_valid(paint):
		out.paint_color = Color.html(paint)
	return out
