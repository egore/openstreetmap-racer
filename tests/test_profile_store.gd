extends GdUnitTestSuite

## ProfileStore: saved best scores and lifetime stats.

const ProfileStoreScript := preload("res://scripts/profile_store.gd")
const PATH := "user://_test_profile.cfg"


func before_test() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))


func after() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))


func test_a_fresh_profile_is_empty() -> void:
	var p := ProfileStoreScript.new(PATH)
	assert_int(p.best_score("kudos_attack")).is_equal(0)
	assert_int(p.runs("kudos_attack")).is_equal(0)
	assert_float(p.total_distance_m()).is_equal(0.0)


func test_only_a_higher_score_is_a_new_best() -> void:
	var p := ProfileStoreScript.new(PATH)
	assert_bool(p.submit_score("kudos_attack", 500)).is_true()
	assert_bool(p.submit_score("kudos_attack", 300)).is_false()
	assert_bool(p.submit_score("kudos_attack", 500)).is_false()
	assert_bool(p.submit_score("kudos_attack", 501)).is_true()
	assert_int(p.best_score("kudos_attack")).is_equal(501)
	assert_int(p.runs("kudos_attack")).is_equal(4)


func test_a_scoreless_first_run_is_not_a_best() -> void:
	var p := ProfileStoreScript.new(PATH)
	assert_bool(p.submit_score("kudos_attack", 0)).is_false()


func test_records_survive_a_save_and_reload() -> void:
	var p := ProfileStoreScript.new(PATH)
	p.submit_score("kudos_attack", 1234)
	p.add_distance(1500.0)
	p.add_distance(250.0)
	assert_int(p.save()).is_equal(OK)

	var reloaded := ProfileStoreScript.new(PATH)
	assert_int(reloaded.best_score("kudos_attack")).is_equal(1234)
	assert_int(reloaded.runs("kudos_attack")).is_equal(1)
	assert_float(reloaded.total_distance_m()).is_equal_approx(1750.0, 0.001)


func test_only_a_faster_time_is_a_new_best() -> void:
	var p := ProfileStoreScript.new(PATH)
	assert_float(p.best_time("sprint_a")).is_equal(0.0)
	assert_bool(p.submit_time("sprint_a", 75.5)).is_true()
	assert_bool(p.submit_time("sprint_a", 80.0)).is_false()
	assert_bool(p.submit_time("sprint_a", 70.2)).is_true()
	assert_float(p.best_time("sprint_a")).is_equal_approx(70.2, 0.0001)
	assert_float(p.best_time("sprint_b")).is_equal(0.0)
	assert_int(p.runs("sprint_a")).is_equal(3)


func test_the_best_time_can_be_found_across_courses() -> void:
	var p := ProfileStoreScript.new(PATH)
	p.submit_time("sprint_1_2@Paris", 90.0)
	p.submit_time("sprint_3_4@Paris", 75.0)
	p.submit_time("sprint_3_4@Paris", 80.0)
	p.submit_time("sprint_5_6@Rome", 60.0)
	p.submit_score("kudos_attack@Paris", 999)
	var paris := func(key: String) -> bool: return key.ends_with("@Paris") and key.begins_with("sprint_")
	assert_float(p.best_time_where(paris)).is_equal_approx(75.0, 0.0001)
	assert_int(p.runs_where(paris)).is_equal(3)
	var nowhere := func(_key: String) -> bool: return false
	assert_float(p.best_time_where(nowhere)).is_equal(0.0)
	assert_int(p.runs_where(nowhere)).is_equal(0)


func test_an_old_time_record_can_be_adopted_under_a_new_key() -> void:
	var p := ProfileStoreScript.new(PATH)
	p.submit_time("sprint_1_2", 75.0)
	p.submit_time("sprint_1_2", 70.0)
	p.adopt_time_record("sprint_1_2", "sprint_1_2@Paris")
	assert_float(p.best_time("sprint_1_2@Paris")).is_equal_approx(70.0, 0.0001)
	assert_int(p.runs("sprint_1_2@Paris")).is_equal(2)
	assert_float(p.best_time("sprint_1_2")).is_equal(0.0)
	assert_int(p.runs("sprint_1_2")).is_equal(0)


func test_adopting_never_overwrites_a_record_or_invents_one() -> void:
	var p := ProfileStoreScript.new(PATH)
	p.submit_time("sprint_1_2", 70.0)
	p.submit_time("sprint_1_2@Paris", 99.0)
	p.adopt_time_record("sprint_1_2", "sprint_1_2@Paris")
	assert_float(p.best_time("sprint_1_2@Paris")).is_equal_approx(99.0, 0.0001)
	assert_float(p.best_time("sprint_1_2")).is_equal_approx(70.0, 0.0001)
	p.adopt_time_record("sprint_9_9", "sprint_9_9@Paris")
	assert_float(p.best_time("sprint_9_9@Paris")).is_equal(0.0)
	p.adopt_time_record("sprint_1_2", "sprint_1_2")
	assert_float(p.best_time("sprint_1_2")).is_equal_approx(70.0, 0.0001)
