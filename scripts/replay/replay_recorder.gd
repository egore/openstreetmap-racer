class_name ReplayRecorder
extends Node

## Records a run into a ReplayData: the player's car and the traffic around it,
## SAMPLE_RATE times a second of game time.
##
## It watches rather than drives. Each sample reads the car's pose and wheels and
## every traffic car that is on the road and drawn, so recording costs a few
## dozen small reads per sample and changes nothing about the game. It samples
## in the physics step and, like the world it records, stops while the game is
## paused, so the replay has no gap where the pause menu was.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")
const TrafficManagerScript := preload("res://scripts/traffic/traffic_manager.gd")

## The car to record.
var car: CarController
## The traffic to record around it; null records the player alone.
var traffic: TrafficManagerScript = null

## The replay being recorded, or the finished one after stop().
var data: ReplayDataScript = null

var _recording: bool = false
var _since_sample: float = 0.0


func _ready() -> void:
	# The run controller above is PROCESS_MODE_ALWAYS; recording must pause with
	# the world.
	process_mode = Node.PROCESS_MODE_PAUSABLE


func is_recording() -> bool:
	return _recording


## Begin a new recording with the first sample taken now. `meta` is kept with it.
func start(meta: Dictionary = {}) -> void:
	data = ReplayDataScript.new()
	data.meta = meta
	_recording = true
	_since_sample = 0.0
	_sample()


## End the recording with a last sample, so it runs to the moment the run ended,
## and return it. Null when nothing was being recorded.
func stop() -> ReplayDataScript:
	if not _recording:
		return null
	_sample()
	_recording = false
	data.seal()
	return data


## Throw the recording away.
func discard() -> void:
	_recording = false
	data = null


func _physics_process(delta: float) -> void:
	if not _recording:
		return
	_since_sample += delta
	var interval := 1.0 / ReplayDataScript.SAMPLE_RATE
	# Half a physics step of slack, so a 60 Hz tick lands on every second sample
	# whatever the float error.
	if _since_sample >= interval - delta * 0.5:
		_since_sample = maxf(_since_sample - interval, 0.0)
		_sample()


func _sample() -> void:
	if car == null or data == null:
		return
	var frame := ReplayDataScript.Frame.new()
	var p := frame.player
	p.position = car.global_position
	p.rotation = car.global_basis.orthonormalized().get_rotation_quaternion()
	p.steering = car.steering_angle()
	var hubs := car.wheel_hubs()
	for i: int in mini(hubs.size(), ReplayDataScript.WHEELS):
		p.hub_positions[i] = hubs[i].origin
		p.hub_rotations[i] = hubs[i].basis.orthonormalized().get_rotation_quaternion()
	if traffic != null:
		_sample_traffic(frame)
	data.add_sample(frame)


func _sample_traffic(frame: ReplayDataScript.Frame) -> void:
	var cars := traffic.cars()
	for slot: int in cars.size():
		var vehicle: TrafficCar = cars[slot]
		if not is_instance_valid(vehicle) or not vehicle.is_on_road() or vehicle.spec == null:
			continue
		var model := vehicle.model_transform()
		if model.origin.distance_to(car.global_position) > ReplayDataScript.TRAFFIC_RANGE:
			continue
		var state := ReplayDataScript.TrafficState.new()
		state.slot = slot
		state.appearance = data.appearance_index(vehicle.spec.kind, vehicle.spec.color, vehicle.spec.variation)
		state.position = model.origin
		state.rotation = model.basis.orthonormalized().get_rotation_quaternion()
		state.braking = vehicle.is_braking()
		frame.traffic.append(state)
