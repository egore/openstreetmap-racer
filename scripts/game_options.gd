extends RefCounted

## The on/off options shared by the title screen's options panel and the pause
## menu, kept in `settings_path` next to the display units (see units.gd; each
## only touches its own keys).
##
## Both menus read and write the same values, and a drive starts from them, so
## a choice made on either side is what the next drive begins with.

const SOUND := "sound"
const MUSIC := "music"
const DAYTIME := "daytime"
const WET_ROADS := "wet_roads"
const MOTION_BLUR := "motion_blur"
const GRASS := "grass"
const DEBUG_LABELS := "debug_labels"
const FRAME_TRACER := "frame_tracer"

const DEFAULTS := {
	SOUND: true,
	MUSIC: true,
	DAYTIME: true,
	WET_ROADS: false,
	MOTION_BLUR: true,
	GRASS: true,
	DEBUG_LABELS: false,
	FRAME_TRACER: false,
}

## Where the options are stored. Tests point this at a scratch file so they
## neither read nor overwrite the player's choices.
static var settings_path: String = "user://settings.json"


## The stored value of an option, or its default when never chosen.
static func get_option(key: String) -> bool:
	var stored: Variant = _read_settings().get(key)
	return stored if stored is bool else bool(DEFAULTS[key])


## Remember an option. Unknown keys are ignored.
static func set_option(key: String, value: bool) -> void:
	if key not in DEFAULTS:
		return
	var settings := _read_settings()
	settings[key] = value
	var file := FileAccess.open(settings_path, FileAccess.WRITE)
	if file == null:
		push_warning("GameOptions: cannot write %s" % settings_path)
		return
	file.store_string(JSON.stringify(settings))
	file.close()
	if key == SOUND:
		apply_sound()


## Silence or restore every sound at once. All players are on the Master bus,
## so muting it also covers the engine, tyres, impacts and the music, and
## leaves their own mute and music logic untouched.
static func apply_sound() -> void:
	AudioServer.set_bus_mute(AudioServer.get_bus_index(&"Master"), not get_option(SOUND))


static func _read_settings() -> Dictionary:
	if not FileAccess.file_exists(settings_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(settings_path))
	return parsed if parsed is Dictionary else {}
