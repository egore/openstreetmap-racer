extends SceneTree

## Retakes docs/screenshot.png, the shot at the top of the README: a Checkpoint
## Sprint at speed, just after a gate, with the whole HUD up.
##
##   godot --path . --resolution 1280x720 -s tools/readme_screenshot.gd
##
## Needs a real window and GPU (not --headless). Options after `--`:
##   --output PATH   write somewhere else instead of docs/screenshot.png
##   --gate N        take the shot just after passing gate N (default 5)
##   --speed KMH     how fast the car goes down the course (default 120)

const OUTPUT := "res://docs/screenshot.png"
const RunSessionScript := preload("res://scripts/run_session.gd")
## Long enough to read the split banner, short enough that it hasn't faded.
const AFTER_GATE_S := 0.4
## Full steering lock per radian the car points away from its aim point.
const STEER_GAIN := 2.5
## Minimum distance (m) down the course to the point the car steers at.
const STEER_AHEAD := 8.0
## Speed (m/s) for a right-angle bend.
const CORNER_SPEED := 9.0
## How fast (m/s) the car moves across between lane offsets.
const LANE_CHANGE_RATE := 1.5
## Footprint of the player's car (m), and the gap kept to traffic around it.
const PLAYER_LENGTH := 4.4
const PLAYER_WIDTH := 1.9
const CLEARANCE := 0.4

var _main: Node
var _out := ""
var _gate := 5
var _speed := 120.0 / 3.6
var _driving := false
var _segment := 0
## Current distance (m) right of the course's centreline.
var _lane := 0.0


func _initialize() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("readme_screenshot.gd needs a window: run it without --headless.")
		quit(1)
		return
	_watchdog()
	_out = ProjectSettings.globalize_path(OUTPUT)
	var args := OS.get_cmdline_user_args()
	for i: int in args.size() - 1:
		match args[i]:
			"--output":
				_out = args[i + 1]
			"--gate":
				_gate = args[i + 1].to_int()
			"--speed":
				_speed = args[i + 1].to_float() / 3.6
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	_main.game_mode = RunSessionScript.Mode.SPRINT
	root.add_child(_main)
	_main.world_ready.connect(_run.call_deferred)


func _run() -> void:
	var run: Node = _main.get_node("RunController")
	while run.session.state != RunSessionScript.State.RUNNING:
		await process_frame
	if run.route == null:
		push_error("readme_screenshot.gd: no sprint course from the spawn")
		quit(1)
		return
	if _gate >= run._checkpoints.gate_count():
		push_error("readme_screenshot.gd: the course has only %d gates" % (run._checkpoints.gate_count() - 1))
		quit(1)
		return
	_driving = true
	while run._checkpoints.next_index < _gate:
		await process_frame
	await create_timer(AFTER_GATE_S).timeout
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var err := image.save_png(_out)
	if err != OK:
		push_error("readme_screenshot.gd: cannot write %s (error %d)" % [_out, err])
		quit(1)
		return
	print("saved %s (%dx%d)" % [_out, image.get_width(), image.get_height()])
	quit()


## Drives the car down the course with the same inputs a player uses, so the
## physics, suspension and HUD all behave as in play: steer at a point ahead on
## the course, and brake for bends seen further ahead.
func _physics_process(delta: float) -> bool:
	if not _driving:
		return false
	var car: CarController = _main.car
	var pts: PackedVector3Array = _main.get_node("RunController").route.points
	var pos := car.global_position
	# The course can repeat a point where roads join; a zero-length step would
	# never count as passed.
	while _segment < pts.size() - 2:
		var step := _flat(pts[_segment + 1] - pts[_segment])
		if step.length_squared() > 0.0001 and _flat(pos - pts[_segment + 1]).dot(step) <= 0.0:
			break
		_segment += 1
	var speed := car.linear_velocity.dot(car.global_basis.z)
	var heading := _flat(car.global_basis.z).normalized()
	# Keep right like the traffic does, so oncoming cars pass rather than collide.
	# Eased, so the jump in width at a junction doesn't jerk the wheel.
	var road: TrafficRoadNetwork.Road = _main.traffic_manager.road_under(pos, heading)
	var lane := 0.0 if road == null or road.one_way else road.width * 0.25
	_lane = move_toward(_lane, lane, LANE_CHANGE_RATE * delta)
	var look := maxf(STEER_AHEAD, speed * 0.5)
	var on_course := _point_ahead(pts, pos, look)
	var along := _flat(_point_ahead(pts, pos, look + 1.0) - on_course).normalized()
	var aim := _flat(on_course + along.cross(Vector3.UP) * _lane - pos).normalized()
	var steer := clampf(heading.signed_angle_to(aim, Vector3.UP) * STEER_GAIN, -1.0, 1.0)
	_press("steer_left", steer)
	_press("steer_right", -steer)

	var bend := 0.0
	for ahead: float in [20.0, 35.0, 50.0, 70.0]:
		var far := _flat(_point_ahead(pts, pos, ahead) - pos).normalized()
		bend = maxf(bend, absf(heading.angle_to(far)))
	var limit := lerpf(_speed, CORNER_SPEED, clampf(bend / deg_to_rad(45.0), 0.0, 1.0))
	_press("move_forward", 1.0 if speed < limit else 0.0)
	_press("move_backward", 1.0 if speed > limit + 3.0 else 0.0)

	_clear_collisions(car)
	return false


## Takes off the road any traffic car that would hit the player within the next
## couple of seconds, and leaves the rest to fill the street.
func _clear_collisions(car: CarController) -> void:
	var traffic: TrafficManager = _main.traffic_manager
	var heading := _flat(car.global_basis.z).normalized()
	var side := heading.cross(Vector3.UP)
	var velocity := _flat(car.linear_velocity)
	for other: TrafficCar in traffic._cars:
		if other.current_way_id() == -1:
			continue
		var other_velocity := other.heading() * other.current_speed()
		var reach_ahead := (other.body_length + PLAYER_LENGTH) * 0.5 + CLEARANCE
		var reach_side := (other.body_width + PLAYER_WIDTH) * 0.5 + CLEARANCE
		for t: float in [0.0, 0.5, 1.0, 1.5, 2.0]:
			var gap := _flat(other.global_position + other_velocity * t
				- car.global_position - velocity * t)
			if absf(gap.dot(heading)) < reach_ahead and absf(gap.dot(side)) < reach_side:
				traffic._unroute(other)
				break


func _press(action: StringName, strength: float) -> void:
	if strength > 0.0:
		Input.action_press(action, strength)
	else:
		Input.action_release(action)


## The point `ahead` metres down the course from the car's projection onto it.
func _point_ahead(pts: PackedVector3Array, pos: Vector3, ahead: float) -> Vector3:
	var a := pts[_segment]
	var seg := _flat(pts[_segment + 1] - a)
	var t := clampf(_flat(pos - a).dot(seg) / maxf(seg.length_squared(), 0.001), 0.0, 1.0)
	var left := ahead + seg.length() * t
	for i: int in range(_segment, pts.size() - 1):
		var step := _flat(pts[i + 1] - pts[i])
		if left <= step.length():
			return pts[i] + step.normalized() * left
		left -= step.length()
	return pts[pts.size() - 1]


func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)


## Gives up after a wall-clock limit, so a run that stalls ends with a message
## instead of sitting there. A script that fails to compile never gets this far:
## it prints a SCRIPT ERROR and idles, so stop it with Ctrl-C.
func _watchdog() -> void:
	await create_timer(180.0, true, false, true).timeout
	push_error("readme_screenshot.gd: gave up after 180 s of wall-clock time")
	quit(2)
