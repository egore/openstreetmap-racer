extends RefCounted

## Which map the game drives: DEFAULT (the sample in data/map.osm) or a folder
## under res://locations/ written by tools/import_location.py: a map.osm, or a
## baked tiles/ cache (manifest.json) for areas too large to load whole. The choice is
## persisted in `settings_path` and read lazily on first use.

const DEFAULT := "default"
const DEFAULT_OSM_PATH := "res://data/map.osm"
const LOCATIONS_DIR := "res://locations"

## Where the choice is stored. Tests point this at a scratch file and call
## reset() so they neither read nor overwrite the player's choice.
static var settings_path: String = "user://location_selection.json"
## Folder the imported locations live in; tests point it at fixtures.
static var locations_dir: String = LOCATIONS_DIR

static var _selected: String = ""


## The chosen location, DEFAULT when none was chosen or it no longer exists.
static func selected() -> String:
	if _selected.is_empty():
		_selected = DEFAULT
		if FileAccess.file_exists(settings_path):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(settings_path))
			if parsed is Dictionary and (parsed as Dictionary).get("location") is String:
				_selected = parsed["location"]
		if _selected != DEFAULT and not _is_location(_selected):
			_selected = DEFAULT
	return _selected


## Choose `location` (DEFAULT or a name from available()) and remember it.
static func select(location: String) -> void:
	_selected = location
	var file := FileAccess.open(settings_path, FileAccess.WRITE)
	if file == null:
		push_warning("LocationStore: cannot write %s" % settings_path)
		return
	file.store_string(JSON.stringify({"location": location}))


## Forget the cached choice so the next query reads `settings_path` again.
static func reset() -> void:
	_selected = ""


## The .osm file of the chosen location. Its heightmap, when it has one, sits
## next to it (see OSMParser.dem_paths_for). A location baked into tiles has no
## such file, but the path still names the folder its tiles/ and heightmap are in.
static func osm_path() -> String:
	return _osm_path_of(selected())


## DEFAULT followed by every location folder that has a map.osm or baked tiles,
## sorted by name.
static func available() -> Array[String]:
	var names: Array[String] = [DEFAULT]
	var dir := DirAccess.open(locations_dir)
	if dir == null:
		return names
	var folders := dir.get_directories()
	folders.sort()
	for entry: String in folders:
		if _is_location(entry):
			names.append(entry)
	return names


static func _is_location(location: String) -> bool:
	return FileAccess.file_exists(_osm_path_of(location)) \
		or FileAccess.file_exists("%s/%s/tiles/manifest.json" % [locations_dir, location])


static func _osm_path_of(location: String) -> String:
	if location == DEFAULT:
		return DEFAULT_OSM_PATH
	return "%s/%s/map.osm" % [locations_dir, location]
