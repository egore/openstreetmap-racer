extends GdUnitTestSuite

## The map chooser's model: which maps can be driven, which one is chosen, and
## where its heightmap comes from. Pins that a vanished location falls back to
## the sample map (instead of a world with nothing to load) and that an imported
## location brings its own DEM while any other .osm keeps the default one.

const LocationStoreScript := preload("res://scripts/location_store.gd")

const ROOT := "user://test_locations"
const SETTINGS := "user://test_location_selection.json"

var _saved_settings: String
var _saved_dir: String


func before_test() -> void:
	_saved_settings = LocationStoreScript.settings_path
	_saved_dir = LocationStoreScript.locations_dir
	LocationStoreScript.settings_path = SETTINGS
	LocationStoreScript.locations_dir = ROOT
	LocationStoreScript.reset()
	for location: String in ["zeeland", "bonn"]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("%s/%s" % [ROOT, location]))
		_write("%s/%s/map.osm" % [ROOT, location], "<osm version=\"0.6\"/>")
	# An area too large to load whole is baked into tiles instead of a map.osm.
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "/eifel/tiles"))
	_write(ROOT + "/eifel/tiles/manifest.json", "{}")
	# A folder without a map is not a location (e.g. an interrupted import).
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ROOT + "/empty"))


func after_test() -> void:
	_remove_tree(ProjectSettings.globalize_path(ROOT))
	if FileAccess.file_exists(SETTINGS):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SETTINGS))
	LocationStoreScript.settings_path = _saved_settings
	LocationStoreScript.locations_dir = _saved_dir
	LocationStoreScript.reset()


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file: String in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file))
	for sub: String in dir.get_directories():
		_remove_tree(path.path_join(sub))
	DirAccess.remove_absolute(path)


func test_lists_the_sample_and_every_imported_location() -> void:
	var names := LocationStoreScript.available()
	assert_array(names).contains_exactly([LocationStoreScript.DEFAULT, "bonn", "eifel", "zeeland"])


func test_defaults_to_the_sample_map() -> void:
	assert_str(LocationStoreScript.selected()).is_equal(LocationStoreScript.DEFAULT)
	assert_str(LocationStoreScript.osm_path()).is_equal("res://data/map.osm")


func test_choice_survives_a_restart() -> void:
	LocationStoreScript.select("zeeland")
	LocationStoreScript.reset()
	assert_str(LocationStoreScript.selected()).is_equal("zeeland")
	assert_str(LocationStoreScript.osm_path()).is_equal(ROOT + "/zeeland/map.osm")


func test_a_removed_location_falls_back_to_the_sample() -> void:
	LocationStoreScript.select("atlantis")
	LocationStoreScript.reset()
	assert_str(LocationStoreScript.selected()) \
		.override_failure_message("a location without map.osm is not driven") \
		.is_equal(LocationStoreScript.DEFAULT)


func test_a_location_baked_into_tiles_can_be_chosen() -> void:
	LocationStoreScript.select("eifel")
	LocationStoreScript.reset()
	assert_str(LocationStoreScript.selected()) \
		.override_failure_message("a tiles/ cache is a location without a map.osm") \
		.is_equal("eifel")
	# The tile manager finds tiles/ and the heightmap from this path's folder.
	assert_str(LocationStoreScript.osm_path().get_base_dir()).is_equal(ROOT + "/eifel")


func test_an_osm_file_uses_the_heightmap_next_to_it() -> void:
	var osm := ROOT + "/zeeland/map.osm"
	assert_array(Array(OSMParser.dem_paths_for(osm))) \
		.override_failure_message("no DEM next to it -> the default one") \
		.contains_exactly([HeightProvider.DEFAULT_HEIGHTMAP_PATH, HeightProvider.DEFAULT_META_PATH])
	_write(ROOT + "/zeeland/map.dem.json", "{}")
	Image.create(2, 2, false, Image.FORMAT_L8).save_png(ROOT + "/zeeland/map.dem.png")
	assert_array(Array(OSMParser.dem_paths_for(osm))) \
		.contains_exactly([ROOT + "/zeeland/map.dem.png", ROOT + "/zeeland/map.dem.json"])
