extends Node

## Drives the car along a route through the player's own input actions, for
## scripted test drives: checking a bridge, a skyway or the directions on a real
## map without a human at the wheel. Because it presses move_forward/steer_left/
## ... like a player, the car's physics, assists and steering feel are exactly
## what a human gets.
##
## Steering is pure pursuit: aim at the route point LOOKAHEAD metres ahead of
## the car's position along the route. Speed is held at cruise_speed on
## straights and slowed for bends ahead. Any key or button a human presses hands
## the car back (the autopilot stops and releases every action it held).
##
## Usage from a tool script, e.g. after main.plan_destination():
##   var pilot := preload("res://tools/autopilot.gd").new()
##   pilot.car = main.car
##   pilot.points = route.points
##   main.add_child(pilot)
##   await pilot.finished

## Emitted once when the car reaches the end of the route or a human takes over.
signal finished(reached_end: bool)

const ACTIONS := ["move_forward", "move_backward", "steer_left", "steer_right", "handbrake"]

## Distance (m) along the route to the point the car steers at.
const LOOKAHEAD := 12.0
## Steering strength per radian of heading error; full lock beyond ~0.6 rad.
const STEER_GAIN := 1.6
## Heading errors below this (rad) are driven straight.
const STEER_DEADZONE := 0.02
## Bends ahead sharper than this (rad over BEND_LOOKAHEAD) slow the car to
## bend_speed.
const BEND_ANGLE := 0.35
const BEND_LOOKAHEAD := 35.0
## The route is done within this distance (m) of its last point.
const ARRIVAL_DISTANCE := 6.0

var car: VehicleBody3D
## The route to follow, in world space.
var points := PackedVector3Array()
## Target speeds (m/s).
var cruise_speed: float = 12.0
var bend_speed: float = 6.0
var enabled: bool = true

var _along := PackedFloat32Array()
## Index of the route segment the car was last projected onto; only moves on.
var _segment: int = 0


func _ready() -> void:
	_along.clear()
	var total := 0.0
	for i: int in points.size():
		if i > 0:
			total += _flat(points[i] - points[i - 1]).length()
		_along.append(total)


func _input(event: InputEvent) -> void:
	if not enabled:
		return
	var human := (event is InputEventKey or event is InputEventJoypadButton
		or event is InputEventMouseButton) and event.is_pressed() and not event.is_echo()
	if human:
		_stop(false)


func _exit_tree() -> void:
	_release_all()


func _physics_process(_delta: float) -> void:
	if not enabled or car == null or points.size() < 2:
		return
	var here := _progress(car.global_position)
	var total := _along[_along.size() - 1]
	if total - here < ARRIVAL_DISTANCE:
		_stop(true)
		return
	var target := _point_at(here + LOOKAHEAD)
	var steer := steer_for(car.global_transform, target)
	Input.action_release("steer_left")
	Input.action_release("steer_right")
	if steer > 0.0:
		Input.action_press("steer_left", steer)
	elif steer < 0.0:
		Input.action_press("steer_right", -steer)

	var want := bend_speed if _bend_ahead(here) > BEND_ANGLE else cruise_speed
	var speed := car.linear_velocity.dot(car.global_transform.basis.z)
	Input.action_release("move_forward")
	Input.action_release("move_backward")
	if speed < want:
		Input.action_press("move_forward", clampf((want - speed) / 4.0, 0.3, 1.0))
	elif speed > want + 3.0:
		Input.action_press("move_backward", clampf((speed - want) / 6.0, 0.2, 0.8))


## Steering input (-1..1, positive = steer_left) that turns a car with transform
## `car_xform` towards `target`. The car's nose is +Z and its left +X, so a
## target on the +X side of its heading is a left turn.
static func steer_for(car_xform: Transform3D, target: Vector3) -> float:
	var forward := _flat(car_xform.basis.z).normalized()
	var to_target := _flat(target - car_xform.origin)
	if forward == Vector3.ZERO or to_target.length() < 0.01:
		return 0.0
	var error := forward.signed_angle_to(to_target.normalized(), Vector3.UP)
	if absf(error) < STEER_DEADZONE:
		return 0.0
	return clampf(error * STEER_GAIN, -1.0, 1.0)


## Distance along the route of the car's position: the nearest point on the
## segments from the last one it was on, so a route that loops back near itself
## is not skipped ahead.
func _progress(pos: Vector3) -> float:
	var best_d := INF
	var best_along := _along[_segment]
	var last := mini(points.size() - 1, _segment + 8)
	for i: int in range(_segment, last):
		var a := _flat(points[i])
		var ab := _flat(points[i + 1]) - a
		var len2 := ab.length_squared()
		var t := 0.0 if len2 < 0.0001 else clampf((_flat(pos) - a).dot(ab) / len2, 0.0, 1.0)
		var d := (_flat(pos) - (a + ab * t)).length()
		if d < best_d:
			best_d = d
			best_along = _along[i] + t * sqrt(len2)
			_segment = i
	return best_along


## How much the route turns (rad) between here and BEND_LOOKAHEAD ahead.
func _bend_ahead(here: float) -> float:
	var a := _flat(_point_at(here + 2.0) - _point_at(here))
	var b := _flat(_point_at(here + BEND_LOOKAHEAD) - _point_at(here + BEND_LOOKAHEAD - 2.0))
	if a.length() < 0.01 or b.length() < 0.01:
		return 0.0
	return a.angle_to(b)


func _point_at(d: float) -> Vector3:
	if d <= 0.0:
		return points[0]
	for i: int in range(1, points.size()):
		if _along[i] >= d:
			var span := _along[i] - _along[i - 1]
			return points[i] if span <= 0.0 else points[i - 1].lerp(points[i], (d - _along[i - 1]) / span)
	return points[points.size() - 1]


func _stop(reached_end: bool) -> void:
	enabled = false
	_release_all()
	finished.emit(reached_end)


func _release_all() -> void:
	for action: String in ACTIONS:
		Input.action_release(action)


static func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)
