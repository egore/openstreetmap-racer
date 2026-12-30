extends GdUnitTestSuite

## Recording a drive and playing it back on the real car: the recorder reads the
## car and the traffic, and the player holds the car as a puppet, draws the
## recorded traffic and hands everything back afterwards.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")
const ReplayRecorderScript := preload("res://scripts/replay/replay_recorder.gd")
const ReplayPlayerScript := preload("res://scripts/replay/replay_player.gd")
const TrafficManagerScript := preload("res://scripts/traffic/traffic_manager.gd")
const TrafficRoadNetwork := preload("res://scripts/traffic/traffic_road_network.gd")
const CarFixture := preload("res://tests/fixtures/car_fixture.gd")


func after_test() -> void:
	Input.action_release("move_forward")
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)


func _ground() -> void:
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(600, 1, 600)
	shape.shape = box
	ground.add_child(shape)
	ground.position = Vector3(0, -0.5, 0)
	add_child(ground)
	auto_free(ground)


func _car() -> CarController:
	var car := CarFixture.make_car()
	add_child(car)
	auto_free(car)
	car.teleport(Vector3(0, 0.6, 0), Vector3.BACK)
	return car


func _manager() -> TrafficManager:
	var mgr: TrafficManager = TrafficManagerScript.new()
	add_child(mgr)
	auto_free(mgr)
	return mgr


func _road() -> TrafficRoadNetwork.Road:
	var road := TrafficRoadNetwork.Road.new()
	road.width = 6.0
	road.segment_id = 1
	road.points = PackedVector3Array([Vector3(-100, 0, 20), Vector3(100, 0, 20)])
	road.length = 200.0
	return road


## A drive along +X at 30 m/s for two seconds, with one car ahead.
func _drive_data() -> ReplayDataScript:
	var data := ReplayDataScript.new()
	data.appearance_index(1, Color(0.9, 0.1, 0.1), 1.0)
	for i: int in 61:
		var frame := ReplayDataScript.Frame.new()
		frame.player.position = Vector3(float(i), 0.6, 0.0)
		frame.player.rotation = Quaternion(Vector3.UP, PI * 0.5)
		frame.player.steering = 0.1
		for w: int in ReplayDataScript.WHEELS:
			frame.player.hub_positions[w] = Vector3(0.8 if w % 2 == 0 else -0.8, -0.2, 1.2 if w < 2 else -1.3)
		var car := ReplayDataScript.TrafficState.new()
		car.slot = 3
		car.appearance = 0
		car.position = Vector3(float(i) + 40.0, 0.2, 5.0)
		car.rotation = Quaternion(Vector3.UP, PI * 0.5)
		frame.traffic.append(car)
		data.add_sample(frame)
	data.seal()
	return data


func _player(car: CarController, data: ReplayDataScript, traffic: TrafficManager = null) -> ReplayPlayerScript:
	var player: ReplayPlayerScript = ReplayPlayerScript.new()
	player.car = car
	player.data = data
	player.traffic = traffic
	add_child(player)
	auto_free(player)
	return player


# ─── Recorder ────────────────────────────────────────────────────────────────

func test_the_recorder_samples_at_the_replay_rate() -> void:
	_ground()
	var car := _car()
	var recorder: ReplayRecorderScript = ReplayRecorderScript.new()
	recorder.car = car
	add_child(recorder)
	auto_free(recorder)
	recorder.start({"mode": "test"})
	for _i in 60:
		await get_tree().physics_frame
	var data := recorder.stop()
	# One second at 30 Hz, plus the samples taken at the start and at the stop.
	assert_int(data.sample_count()).is_between(30, 34)
	assert_str(data.meta["mode"]).is_equal("test")
	assert_bool(recorder.is_recording()).is_false()


func test_the_recorder_reads_the_pose_and_wheels_of_the_car() -> void:
	var car := _car()
	car.teleport(Vector3(12, 3, -4), Vector3.RIGHT)
	var recorder: ReplayRecorderScript = ReplayRecorderScript.new()
	recorder.car = car
	add_child(recorder)
	auto_free(recorder)
	recorder.start()
	var data := recorder.stop()
	var sample := data.sample(0)
	assert_vector(sample.player.position).is_equal_approx(Vector3(12, 3, -4), Vector3.ONE * 0.001)
	# The wheels sit where the fixture put them, relative to the body.
	assert_vector(sample.player.hub_positions[0]).is_equal_approx(Vector3(0.83, 0.321, 1.234), Vector3.ONE * 0.01)
	assert_vector(sample.player.hub_positions[3]).is_equal_approx(Vector3(-0.83, 0.321, -1.353), Vector3.ONE * 0.01)


func test_the_recorder_takes_traffic_that_is_on_the_road_and_drawn() -> void:
	var car := _car()
	car.teleport(Vector3(0, 0, 0), Vector3.RIGHT)
	var mgr := _manager()
	var on_road := mgr._spawn_car()
	mgr._assign_to_road(on_road, _road(), 100.0, false, false)
	var far := mgr._spawn_car()
	mgr._assign_to_road(far, _road(), 190.0, false, false)
	far.global_position = Vector3(5000, 0, 0)
	var parked := mgr._spawn_car()
	var recorder: ReplayRecorderScript = ReplayRecorderScript.new()
	recorder.car = car
	recorder.traffic = mgr
	add_child(recorder)
	auto_free(recorder)

	recorder.start()
	on_road.set_route(PackedVector3Array(), 0.0, -1)
	var data := recorder.stop()

	# The car that was taken off the road before the stop is gone from the last
	# sample; the far one and the never-routed one were never in.
	assert_int(data.sample_count()).is_equal(2)
	assert_int(data.sample(0).traffic.size()).is_equal(1)
	assert_int(data.sample(0).traffic[0].slot).is_equal(0)
	assert_int(data.sample(1).traffic.size()).is_equal(0)
	assert_bool(parked.is_on_road()).is_false()
	assert_int(data.appearance_count()).is_equal(1)


# ─── Player ──────────────────────────────────────────────────────────────────

func test_the_player_holds_the_car_at_the_recorded_pose() -> void:
	_ground()
	var car := _car()
	var player := _player(car, _drive_data())
	assert_bool(car.is_replaying()).is_true()

	player.seek(1.0)
	player._process(0.0)

	assert_vector(car.global_position).is_equal_approx(Vector3(30.0, 0.6, 0.0), Vector3.ONE * 0.01)
	# A metre per sample at 30 samples a second: the instruments are told 30 m/s.
	assert_float(car.observed_velocity().x).is_equal_approx(30.0, 0.5)
	# The wheel meshes follow the recorded hubs.
	var front_left := car.front_left_wheel_mesh.global_position
	assert_vector(front_left).is_equal_approx(car.global_transform * Vector3(0.8, -0.2, 1.2), Vector3.ONE * 0.01)


func test_the_car_stays_where_it_is_put_with_nothing_holding_it() -> void:
	_ground()
	var car := _car()
	car.teleport(Vector3(0, 10, 0), Vector3.BACK)
	_player(car, _drive_data())
	var before := car.global_position
	for _i in 20:
		await get_tree().physics_frame
	# No gravity and no ground to land on: the puppet does not fall by itself.
	assert_float(car.global_position.y).is_equal_approx(before.y, 0.01)


func test_playback_advances_with_time_and_speed() -> void:
	var car := _car()
	var player := _player(car, _drive_data())
	player._process(0.5)
	assert_float(player.time).is_equal_approx(0.5, 0.0001)
	player.set_speed(2.0)
	player._process(0.25)
	assert_float(player.time).is_equal_approx(1.0, 0.0001)
	player.toggle_pause()
	player._process(1.0)
	assert_float(player.time).is_equal_approx(1.0, 0.0001)
	assert_float(car.observed_velocity().length()).is_equal(0.0)


func test_playback_stops_at_the_end_and_restarts() -> void:
	var car := _car()
	var player := _player(car, _drive_data())
	player._process(10.0)
	assert_bool(player.is_ended()).is_true()
	assert_float(car.global_position.x).is_equal_approx(60.0, 0.01)
	player.toggle_pause()
	assert_float(player.time).is_equal(0.0)
	assert_bool(player.paused).is_false()
	assert_bool(player.is_ended()).is_false()


func test_the_keys_pause_seek_and_pick_the_speed() -> void:
	var car := _car()
	var player := _player(car, _drive_data())
	player.seek(1.0)
	player._unhandled_key_input(_key(KEY_RIGHT))
	assert_float(player.time).is_equal_approx(2.0, 0.0001)
	player._unhandled_key_input(_key(KEY_LEFT))
	player._unhandled_key_input(_key(KEY_LEFT))
	assert_float(player.time).is_equal(0.0)
	player._unhandled_key_input(_key(KEY_3))
	assert_float(player.speed).is_equal(2.0)
	player._unhandled_key_input(_key(KEY_1))
	assert_float(player.speed).is_equal(0.5)
	player._unhandled_key_input(_key(KEY_SPACE))
	assert_bool(player.paused).is_true()


func test_escape_ends_the_replay() -> void:
	var car := _car()
	var player := _player(car, _drive_data())
	var exits: Array[bool] = []
	player.exited.connect(func() -> void: exits.append(true))
	player._unhandled_key_input(_key(KEY_ESCAPE))
	assert_int(exits.size()).is_equal(1)


func test_the_recorded_traffic_is_drawn_and_the_live_traffic_stands_aside() -> void:
	var car := _car()
	var mgr := _manager()
	var live := mgr._spawn_car()
	mgr._assign_to_road(live, _road(), 100.0, false, false)
	var player := _player(car, _drive_data(), mgr)
	player.seek(0.5)
	player._process(0.0)

	assert_bool(mgr.visible).is_false()
	assert_int(mgr.process_mode).is_equal(Node.PROCESS_MODE_DISABLED)
	assert_int(live.process_mode).is_equal(Node.PROCESS_MODE_DISABLED)
	assert_int(player._view.visible_count()).is_equal(1)
	var drawn: MeshInstance3D = player._view.get_child(0)
	assert_vector(drawn.global_position).is_equal_approx(Vector3(15.0 + 40.0, 0.2, 5.0), Vector3.ONE * 0.05)

	remove_child(player)
	assert_bool(mgr.visible).is_true()
	assert_int(mgr.process_mode).is_equal(Node.PROCESS_MODE_PAUSABLE)
	assert_int(live.process_mode).is_equal(Node.PROCESS_MODE_PAUSABLE)
	assert_bool(car.is_replaying()).is_false()
	player.free()


func test_brake_lights_follow_the_recording() -> void:
	var car := _car()
	var data := _drive_data()
	var player := _player(car, data)
	player._process(0.0)
	var slot: ReplayTrafficView.Slot = player._view._slots[3]
	assert_float(slot.tail.emission_energy_multiplier).is_equal(TrafficVehicleMesh.TAIL_IDLE)
	var braking := ReplayDataScript.new()
	braking.appearance_index(1, Color.RED, 1.0)
	var frame := ReplayDataScript.Frame.new()
	var lit := ReplayDataScript.TrafficState.new()
	lit.slot = 3
	lit.braking = true
	frame.traffic.append(lit)
	braking.add_sample(frame)
	player._view.show_traffic(braking, braking.frame_at(0.0).traffic)
	assert_float(slot.tail.emission_energy_multiplier).is_equal(TrafficVehicleMesh.TAIL_BRAKING)


## Playing a replay must not leave the car unable to drive: the physics body is
## made inert, not frozen, because a body frozen on the ground reports NaN wheel
## rpm that turns the whole car NaN on release.
func test_the_car_drives_normally_after_a_replay() -> void:
	_ground()
	var car := _car()
	for _i in 30:
		await get_tree().physics_frame
	assert_bool(car.front_left_wheel.is_in_contact()).is_true()
	var player := _player(car, _drive_data())
	for _i in 20:
		player._process(0.05)
		await get_tree().physics_frame
	remove_child(player)

	assert_bool(car.freeze).is_false()
	car.teleport(Vector3(0, 0.6, 0), Vector3.BACK)
	Input.action_press("move_forward")
	for _i in 90:
		await get_tree().physics_frame
	Input.action_release("move_forward")

	assert_bool(car.global_transform.origin.is_finite()).is_true()
	assert_bool(car.front_left_wheel.is_in_contact()).is_true()
	assert_float(car.global_position.z).is_greater(1.0)
	player.free()


func test_the_bar_shows_the_clock_and_the_controls_act() -> void:
	var car := _car()
	var player := _player(car, _drive_data())
	player._process(1.0)
	assert_str(player._hud.get_clock_text()).is_equal("0:01.0 / 0:02.0")
	assert_str(player._hud.get_pause_text()).is_equal("PAUSE")
	player._hud._pause_button.pressed.emit()
	assert_bool(player.paused).is_true()
	player._process(0.0)
	assert_str(player._hud.get_pause_text()).is_equal("PLAY")
	player._hud._speed_button.pressed.emit()
	assert_float(player.speed).is_equal(2.0)
	player._process(0.0)
	assert_str(player._hud.get_speed_text()).is_equal("2×")
	player._hud._slider.value_changed.emit(1.5)
	assert_float(player.time).is_equal_approx(1.5, 0.0001)
	player._hud._restart_button.pressed.emit()
	assert_float(player.time).is_equal(0.0)
	assert_bool(player.paused).is_false()
	player._process(10.0)
	assert_str(player._hud.get_pause_text()).is_equal("REPLAY")


func test_an_empty_replay_is_refused() -> void:
	var car := _car()
	var player: ReplayPlayerScript = ReplayPlayerScript.new()
	player.car = car
	player.data = ReplayDataScript.new()
	var exits: Array[bool] = []
	player.exited.connect(func() -> void: exits.append(true))
	add_child(player)
	await get_tree().process_frame
	assert_int(exits.size()).is_equal(1)
	assert_bool(car.is_replaying()).is_false()
	player.free()


func _key(code: Key) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	return event
