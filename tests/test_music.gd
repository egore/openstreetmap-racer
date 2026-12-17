extends GdUnitTestSuite

## The two music players are wired in the scenes, not in code, so inspect the
## scenes' stored state instead of instantiating the whole world (main.tscn
## builds streets in _ready).

const TITLE_SCENE := "res://scenes/title_screen.tscn"
const MAIN_SCENE := "res://scenes/main.tscn"


func _music_property(scene_path: String, property: String) -> Variant:
	var state := (load(scene_path) as PackedScene).get_state()
	for i: int in state.get_node_count():
		if state.get_node_name(i) != &"Music":
			continue
		for p: int in state.get_node_property_count(i):
			if state.get_node_property_name(i, p) == StringName(property):
				return state.get_node_property_value(i, p)
		return null
	fail("%s has no Music node" % scene_path)
	return null


func test_title_screen_music_loops_and_autoplays() -> void:
	var stream := _music_property(TITLE_SCENE, "stream") as AudioStreamMP3
	assert_object(stream).is_not_null()
	assert_bool(stream.loop).override_failure_message("menu music loops").is_true()
	assert_bool(_music_property(TITLE_SCENE, "autoplay") == true).is_true()


func test_in_game_music_loops_and_waits_for_the_world() -> void:
	var stream := _music_property(MAIN_SCENE, "stream") as AudioStreamMP3
	assert_object(stream).is_not_null()
	assert_bool(stream.loop).override_failure_message("in-game music loops").is_true()
	# main.gd starts it once the world is ready; autoplay would play over the
	# loading screen.
	assert_bool(_music_property(MAIN_SCENE, "autoplay") == true).is_false()


func test_music_sits_below_full_scale() -> void:
	assert_float(_music_property(TITLE_SCENE, "volume_db") as float).is_less(0.0)
	assert_float(_music_property(MAIN_SCENE, "volume_db") as float).is_less(0.0)
