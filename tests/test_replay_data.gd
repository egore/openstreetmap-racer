extends GdUnitTestSuite

## ReplayData and ReplayStore: recording samples, reading them back blended,
## and saving them. The traffic part pins how a car that appears, vanishes or is
## recycled between two samples is drawn.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")
const ReplayStoreScript := preload("res://scripts/replay/replay_store.gd")
const DIRECTORY := "user://_test_replays"

var _saved_directory: String


func before_test() -> void:
	_saved_directory = ReplayStoreScript.directory
	ReplayStoreScript.directory = DIRECTORY
	_clear()


func after_test() -> void:
	_clear()
	ReplayStoreScript.directory = _saved_directory


func _clear() -> void:
	var dir := DirAccess.open(DIRECTORY)
	if dir == null:
		return
	for file: String in dir.get_files():
		dir.remove(file)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIRECTORY))


## A frame with the player at `x` metres east, facing east, and these cars.
func _frame(x: float, cars: Array[ReplayDataScript.TrafficState] = []) -> ReplayDataScript.Frame:
	var frame := ReplayDataScript.Frame.new()
	frame.player.position = Vector3(x, 1.0, 0.0)
	frame.player.rotation = Quaternion(Vector3.UP, PI * 0.5)
	frame.player.steering = 0.2
	for i: int in ReplayDataScript.WHEELS:
		frame.player.hub_positions[i] = Vector3(0.8 if i % 2 == 0 else -0.8, 0.3, 1.2 if i < 2 else -1.3)
		frame.player.hub_rotations[i] = Quaternion(Vector3.UP, 0.1 * i)
	frame.traffic = cars
	return frame


func _car(slot: int, appearance: int, position: Vector3, braking: bool = false) -> ReplayDataScript.TrafficState:
	var car := ReplayDataScript.TrafficState.new()
	car.slot = slot
	car.appearance = appearance
	car.position = position
	car.rotation = Quaternion(Vector3.UP, 1.0)
	car.braking = braking
	return car


func _data_with_looks() -> ReplayDataScript:
	var data := ReplayDataScript.new()
	data.appearance_index(1, Color(0.9, 0.1, 0.1), 1.0)
	data.appearance_index(5, Color(0.1, 0.1, 0.9), 1.03)
	return data


func test_an_empty_replay_has_no_frames() -> void:
	var data := ReplayDataScript.new()
	assert_bool(data.is_empty()).is_true()
	assert_float(data.duration()).is_equal(0.0)
	assert_object(data.frame_at(1.0)).is_null()


func test_duration_follows_the_sample_count() -> void:
	var data := ReplayDataScript.new()
	for i: int in 31:
		data.add_sample(_frame(float(i)))
	assert_int(data.sample_count()).is_equal(31)
	assert_float(data.duration()).is_equal_approx(31.0 / 30.0 - 1.0 / 30.0, 0.0001)


func test_a_sample_reads_back_as_recorded() -> void:
	var data := ReplayDataScript.new()
	data.add_sample(_frame(123.456))
	var back := data.sample(0)
	assert_vector(back.player.position).is_equal_approx(Vector3(123.456, 1.0, 0.0), Vector3.ONE * 0.0001)
	assert_float(back.player.rotation.angle_to(Quaternion(Vector3.UP, PI * 0.5))).is_less(0.001)
	assert_float(back.player.steering).is_equal_approx(0.2, 0.0001)
	assert_vector(back.player.hub_positions[1]).is_equal_approx(Vector3(-0.8, 0.3, 1.2), Vector3.ONE * 0.001)
	assert_float(back.player.hub_rotations[3].angle_to(Quaternion(Vector3.UP, 0.3))).is_less(0.001)


func test_frames_blend_between_samples() -> void:
	var data := ReplayDataScript.new()
	data.add_sample(_frame(0.0))
	data.add_sample(_frame(3.0))
	var half := data.frame_at(0.5 / ReplayDataScript.SAMPLE_RATE)
	assert_float(half.player.position.x).is_equal_approx(1.5, 0.001)
	# 3 m in a thirtieth of a second.
	assert_float(half.player.velocity.x).is_equal_approx(90.0, 0.01)


func test_time_past_the_end_holds_the_last_frame() -> void:
	var data := ReplayDataScript.new()
	data.add_sample(_frame(0.0))
	data.add_sample(_frame(3.0))
	var late := data.frame_at(99.0)
	assert_float(late.player.position.x).is_equal_approx(3.0, 0.001)
	assert_float(late.player.velocity.x).is_equal_approx(90.0, 0.01)
	assert_float(data.frame_at(-5.0).player.position.x).is_equal_approx(0.0, 0.001)


func test_traffic_is_recorded_relative_to_the_player_and_read_back_in_the_world() -> void:
	var data := _data_with_looks()
	var cars: Array[ReplayDataScript.TrafficState] = [_car(4, 1, Vector3(1050.25, 0.5, -33.1), true)]
	data.add_sample(_frame(1000.0, cars))
	var back := data.sample(0).traffic
	assert_int(back.size()).is_equal(1)
	assert_int(back[0].slot).is_equal(4)
	assert_int(back[0].appearance).is_equal(1)
	assert_bool(back[0].braking).is_true()
	assert_vector(back[0].position).is_equal_approx(Vector3(1050.25, 0.5, -33.1), Vector3.ONE * 0.01)


func test_traffic_out_of_range_is_not_kept() -> void:
	var data := _data_with_looks()
	var cars: Array[ReplayDataScript.TrafficState] = [
		_car(1, 0, Vector3(100.0, 0.0, 0.0)),
		_car(2, 0, Vector3(ReplayDataScript.TRAFFIC_RANGE + 50.0, 0.0, 0.0)),
		_car(3, 7, Vector3(100.0, 0.0, 0.0)),
	]
	data.add_sample(_frame(0.0, cars))
	var back := data.sample(0).traffic
	assert_int(back.size()).is_equal(1)
	assert_int(back[0].slot).is_equal(1)


func test_the_same_look_is_one_appearance() -> void:
	var data := ReplayDataScript.new()
	var first := data.appearance_index(2, Color(0.5, 0.5, 0.5), 1.0)
	assert_int(data.appearance_index(2, Color(0.5, 0.5, 0.5), 1.0)).is_equal(first)
	assert_int(data.appearance_index(3, Color(0.5, 0.5, 0.5), 1.0)).is_not_equal(first)
	assert_int(data.appearance_count()).is_equal(2)


func test_a_car_in_both_samples_glides() -> void:
	var data := _data_with_looks()
	data.add_sample(_frame(0.0, [_car(2, 0, Vector3(10.0, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	data.add_sample(_frame(0.0, [_car(2, 0, Vector3(11.0, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	var cars := data.frame_at(0.5 / ReplayDataScript.SAMPLE_RATE).traffic
	assert_int(cars.size()).is_equal(1)
	assert_float(cars[0].position.x).is_equal_approx(10.5, 0.01)


func test_a_car_that_appears_or_vanishes_pops_once_at_halfway() -> void:
	var data := _data_with_looks()
	data.add_sample(_frame(0.0, [_car(1, 0, Vector3(5, 0, 0))] as Array[ReplayDataScript.TrafficState]))
	data.add_sample(_frame(0.0, [_car(9, 0, Vector3(6, 0, 0))] as Array[ReplayDataScript.TrafficState]))
	var early := data.frame_at(0.25 / ReplayDataScript.SAMPLE_RATE).traffic
	var late := data.frame_at(0.75 / ReplayDataScript.SAMPLE_RATE).traffic
	assert_int(early.size()).is_equal(1)
	assert_int(early[0].slot).is_equal(1)
	assert_int(late.size()).is_equal(1)
	assert_int(late[0].slot).is_equal(9)


func test_a_recycled_car_is_not_blended_across_the_map() -> void:
	var data := _data_with_looks()
	data.add_sample(_frame(0.0, [_car(2, 0, Vector3(10.0, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	data.add_sample(_frame(0.0, [_car(2, 0, Vector3(200.0, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	var before := data.frame_at(0.4 / ReplayDataScript.SAMPLE_RATE).traffic
	var after := data.frame_at(0.6 / ReplayDataScript.SAMPLE_RATE).traffic
	assert_float(before[0].position.x).is_equal_approx(10.0, 0.01)
	assert_float(after[0].position.x).is_equal_approx(200.0, 0.01)


func test_a_slot_that_changes_look_is_not_blended() -> void:
	var data := _data_with_looks()
	data.add_sample(_frame(0.0, [_car(2, 0, Vector3(10.0, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	data.add_sample(_frame(0.0, [_car(2, 1, Vector3(10.5, 0.0, 0.0))] as Array[ReplayDataScript.TrafficState]))
	assert_int(data.frame_at(0.4 / ReplayDataScript.SAMPLE_RATE).traffic[0].appearance).is_equal(0)
	assert_int(data.frame_at(0.6 / ReplayDataScript.SAMPLE_RATE).traffic[0].appearance).is_equal(1)


func test_a_replay_survives_serialisation() -> void:
	var data := _data_with_looks()
	data.meta = {"location": "somewhere", "result": "12,345"}
	for i: int in 40:
		var cars: Array[ReplayDataScript.TrafficState] = [
			_car(1, 0, Vector3(20.0 + i, 0.0, 5.0)), _car(3, 1, Vector3(-30.0, 0.0, 2.0 * i), i % 2 == 0)]
		data.add_sample(_frame(float(i) * 1.5, cars))
	data.seal()

	var back := ReplayDataScript.from_bytes(data.to_bytes())
	assert_object(back).is_not_null()
	assert_int(back.sample_count()).is_equal(40)
	assert_str(back.meta["location"]).is_equal("somewhere")
	assert_int(back.appearance_count()).is_equal(2)
	assert_int(back.appearance_kind(1)).is_equal(5)
	assert_float(back.appearance_scale(1)).is_equal_approx(1.03, 0.0001)
	assert_str(back.appearance_color(0).to_html()).is_equal(Color(0.9, 0.1, 0.1).to_html())
	for i: int in [0, 17, 39]:
		var a := data.sample(i)
		var b := back.sample(i)
		assert_vector(b.player.position).is_equal(a.player.position)
		assert_int(b.traffic.size()).is_equal(2)
		assert_vector(b.traffic[1].position).is_equal(a.traffic[1].position)
		assert_bool(b.traffic[1].braking).is_equal(a.traffic[1].braking)


func test_an_empty_replay_serialises() -> void:
	var back := ReplayDataScript.from_bytes(ReplayDataScript.new().to_bytes())
	assert_object(back).is_not_null()
	assert_bool(back.is_empty()).is_true()


func test_unreadable_blobs_are_refused() -> void:
	var data := ReplayDataScript.new()
	data.add_sample(_frame(0.0))
	var good := data.to_bytes()
	assert_object(ReplayDataScript.from_bytes(PackedByteArray())).is_null()
	assert_object(ReplayDataScript.from_bytes("not a replay at all".to_utf8_buffer())).is_null()
	assert_object(ReplayDataScript.from_bytes(good.slice(0, good.size() - 5))).is_null()
	var wrong_magic := good.duplicate()
	wrong_magic[0] = 0x58
	assert_object(ReplayDataScript.from_bytes(wrong_magic)).is_null()


## What a replay costs: about a megabyte for a three-minute run in busy traffic.
func test_a_busy_three_minute_run_stays_small() -> void:
	var data := ReplayDataScript.new()
	data.appearance_index(1, Color.WHITE, 1.0)
	var samples := int(180.0 * ReplayDataScript.SAMPLE_RATE)
	for i: int in samples:
		var cars: Array[ReplayDataScript.TrafficState] = []
		for slot: int in 30:
			cars.append(_car(slot, 0, Vector3(i * 0.5 + slot * 7.0, 0.0, slot * 3.0 - 40.0)))
		data.add_sample(_frame(i * 0.5, cars))
	data.seal()
	var raw_kb := data.byte_size() / 1024.0
	var packed_kb := data.to_bytes().size() / 1024.0
	print("replay of 30 cars for 3 minutes: %d KiB raw, %d KiB compressed" % [raw_kb, packed_kb])
	assert_float(raw_kb).is_less(20000.0)
	assert_float(packed_kb).is_less(raw_kb)


# ─── ReplayStore ─────────────────────────────────────────────────────────────

func test_a_saved_replay_loads_again() -> void:
	var data := ReplayDataScript.new()
	data.add_sample(_frame(7.0))
	data.add_sample(_frame(8.0))
	assert_bool(ReplayStoreScript.exists("kudos_attack")).is_false()
	assert_int(ReplayStoreScript.save("kudos_attack", data)).is_equal(OK)
	assert_bool(ReplayStoreScript.exists("kudos_attack")).is_true()
	var back := ReplayStoreScript.load_replay("kudos_attack")
	assert_int(back.sample_count()).is_equal(2)
	assert_float(back.sample(1).player.position.x).is_equal_approx(8.0, 0.001)


func test_replays_of_different_records_do_not_collide() -> void:
	var one := ReplayDataScript.new()
	one.add_sample(_frame(1.0))
	var other := ReplayDataScript.new()
	other.add_sample(_frame(2.0))
	ReplayStoreScript.save("kudos_attack", one)
	ReplayStoreScript.save("kudos_attack@Some City/Ä", other)
	assert_float(ReplayStoreScript.load_replay("kudos_attack").sample(0).player.position.x) \
		.is_equal_approx(1.0, 0.001)
	assert_float(ReplayStoreScript.load_replay("kudos_attack@Some City/Ä").sample(0).player.position.x) \
		.is_equal_approx(2.0, 0.001)


func test_a_missing_or_damaged_file_is_no_replay() -> void:
	assert_object(ReplayStoreScript.load_replay("nothing")).is_null()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIRECTORY))
	var file := FileAccess.open(ReplayStoreScript.path_for("broken"), FileAccess.WRITE)
	file.store_string("garbage")
	file.close()
	assert_object(ReplayStoreScript.load_replay("broken")).is_null()
