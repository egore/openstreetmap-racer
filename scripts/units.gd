extends RefCounted

## Display units: "metric" (km/h, km, m) or "us" (mph, mi, ft).
##
## Only what the player reads changes; physics and every internal value stay
## metric. The choice is persisted in `settings_path` and read lazily on first
## use, so callers can simply ask `is_us()` from anywhere.

const METRIC := "metric"
const US := "us"

const KMH_TO_MPH := 0.621371
const METRES_PER_MILE := 1609.344
const FEET_PER_METRE := 3.28084

## Where the choice is stored. Tests point this at a scratch file and call
## reset() so they neither read nor overwrite the player's setting.
static var settings_path: String = "user://settings.json"

static var _units: String = ""


## The active unit system, METRIC unless the player chose US.
static func units() -> String:
	if _units.is_empty():
		_units = METRIC
		var settings := _read_settings()
		if settings.get("units") in [METRIC, US]:
			_units = settings["units"]
	return _units


## Switch the unit system and remember it. Unknown values are ignored.
static func set_units(value: String) -> void:
	if value not in [METRIC, US]:
		return
	_units = value
	var settings := _read_settings()
	settings["units"] = value
	var file := FileAccess.open(settings_path, FileAccess.WRITE)
	if file == null:
		push_warning("Units: cannot write %s" % settings_path)
		return
	file.store_string(JSON.stringify(settings))


## Forget the cached choice so the next query reads `settings_path` again.
static func reset() -> void:
	_units = ""


static func is_us() -> bool:
	return units() == US


## A speed given in km/h, converted to the active unit.
static func speed_value(speed_kmh: float) -> float:
	return speed_kmh * KMH_TO_MPH if is_us() else speed_kmh


## Upper-case speed unit for gauges: "KM/H" or "MPH".
static func speed_unit() -> String:
	return "MPH" if is_us() else "KM/H"


## A speed given in km/h as "88 km/h" / "55 mph".
static func format_speed_kmh(speed_kmh: float) -> String:
	return "%d %s" % [roundi(speed_value(speed_kmh)), speed_unit().to_lower()]


## A trip or course distance with two decimals: "1.25 km" / "0.78 mi".
static func format_distance_m(meters: float) -> String:
	if is_us():
		return "%.2f mi" % (meters / METRES_PER_MILE)
	return "%.2f km" % (meters / 1000.0)


## A short map distance, rounded to whole units: "100 m" / "500 ft".
static func format_short_m(meters: float) -> String:
	if is_us():
		return "%d ft" % roundi(meters * FEET_PER_METRE)
	return "%d m" % roundi(meters)


static func _read_settings() -> Dictionary:
	if not FileAccess.file_exists(settings_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(settings_path))
	return parsed if parsed is Dictionary else {}
