class_name ReplayPlayer
extends Node

## Plays a ReplayData back in the world: the player's car is held as a puppet at
## the recorded pose and the recorded traffic is drawn around it, while the live
## traffic is taken out of the game. The chase camera, the instruments and the
## engine note follow the car as in a drive, so the cameras (T) all work.
##
## Playback is driven from the render loop and blends between the 30 Hz samples,
## so it is smooth at any frame rate. Space pauses, the arrows seek, 1 / 2 / 3
## pick the speed and Escape ends it, which is announced with `exited`; the
## owner frees the player. While it is in the tree the car and the live traffic
## belong to it, and they are handed back when it leaves.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")
const ReplayTrafficViewScript := preload("res://scripts/replay/replay_traffic_view.gd")
const ReplayHudScript := preload("res://scripts/replay/replay_hud.gd")

## The replay ended or the player asked to go back.
signal exited

const SPEEDS: Array[float] = [0.5, 1.0, 2.0]
## Seconds an arrow key seeks by.
const SEEK_STEP := 5.0

## What to play, the car to play it on and the live traffic to take away.
var data: ReplayDataScript
var car: CarController
var traffic: TrafficManager = null
## The bar's heading.
var title: String = "REPLAY"

## Seconds into the replay.
var time: float = 0.0
## Playback rate, one of SPEEDS.
var speed: float = 1.0
var paused: bool = false

var _view: ReplayTrafficViewScript
var _hud: ReplayHudScript
## The next pose jumps the camera onto the car rather than following it.
var _snap: bool = true
var _active: bool = false


func _ready() -> void:
	if data == null or data.is_empty() or car == null:
		push_warning("ReplayPlayer: nothing to play")
		exited.emit.call_deferred()
		return
	_active = true
	car.begin_replay()
	if traffic != null:
		traffic.set_suspended(true)
	_view = ReplayTrafficViewScript.new()
	_view.name = "ReplayTraffic"
	car.get_parent().add_child(_view)
	_hud = ReplayHudScript.new()
	_hud.name = "ReplayHud"
	add_child(_hud)
	_hud.set_title(title)
	_hud.pause_pressed.connect(toggle_pause)
	_hud.restart_pressed.connect(restart)
	_hud.speed_pressed.connect(cycle_speed)
	_hud.exit_pressed.connect(exited.emit)
	_hud.seek_requested.connect(seek)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_show(0.0)


func _exit_tree() -> void:
	if not _active:
		return
	_active = false
	if is_instance_valid(car):
		car.end_replay()
	if traffic != null and is_instance_valid(traffic):
		traffic.set_suspended(false)
	if is_instance_valid(_view):
		_view.queue_free()


func is_ended() -> bool:
	return data != null and time >= data.duration()


func _process(delta: float) -> void:
	if not _active:
		return
	if not paused and not is_ended():
		time = minf(time + delta * speed, data.duration())
	_show(delta)


func toggle_pause() -> void:
	if is_ended():
		restart()
	else:
		paused = not paused


func restart() -> void:
	seek(0.0)
	paused = false


func seek(to: float) -> void:
	time = clampf(to, 0.0, data.duration())
	_snap = true


func set_speed(rate: float) -> void:
	speed = rate


func cycle_speed() -> void:
	var at := SPEEDS.find(speed)
	speed = SPEEDS[(at + 1) % SPEEDS.size()]


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo or not _active:
		return
	match key.keycode:
		KEY_ESCAPE:
			exited.emit()
		KEY_SPACE, KEY_ENTER, KEY_KP_ENTER:
			toggle_pause()
		KEY_LEFT:
			seek(time - SEEK_STEP)
		KEY_RIGHT:
			seek(time + SEEK_STEP)
		KEY_1:
			set_speed(SPEEDS[0])
		KEY_2:
			set_speed(SPEEDS[1])
		KEY_3:
			set_speed(SPEEDS[2])
		_:
			return
	get_viewport().set_input_as_handled()


func _show(delta: float) -> void:
	var frame := data.frame_at(time)
	var p := frame.player
	var hubs: Array[Transform3D] = []
	for i: int in ReplayDataScript.WHEELS:
		hubs.append(Transform3D(Basis(p.hub_rotations[i]), p.hub_positions[i]))
	# A paused or finished replay is standing still, whatever the last step was.
	var moving := not paused and not is_ended()
	var velocity := p.velocity * speed if moving else Vector3.ZERO
	car.show_replay_pose(
		Transform3D(Basis(p.rotation), p.position), velocity, p.steering, hubs, delta, _snap)
	_snap = false
	_view.show_traffic(data, frame.traffic)
	_hud.set_state(time, data.duration(), paused, speed, is_ended())
