class_name TrafficCar
extends RigidBody3D

## A single AI traffic vehicle. Owned and pooled by the TrafficManager.
##
## How it drives
## -------------
## The car follows a *route*: its lane on the current road, a rounded turn through
## the junction, and the lane of the next road (TrafficLane / TrafficRoute). It is
## a kinematic bicycle - throttle and brake change a scalar speed, steering turns
## the front wheels, and yaw follows from speed and wheel angle - so it can only
## move the way a car moves: forwards, along an arc, never sideways.
##
##   speed    the Intelligent Driver Model, capped for corners and held back by
##            whatever the manager reports ahead (a car, a crossing, the player).
##   steering pure pursuit toward a point on the lane ahead, rate-limited and
##            grip-limited.
##
## Level of detail
## ---------------
##   DETAILED (in view / near the player): a real physics body, so the player can
##     hit it. It drives itself by writing its velocity and heading every physics
##     step (_integrate_forces). If something hits it hard enough to disagree with
##     what it commanded, it gives up control, slides to a halt under physics, and
##     - once it is still - either pulls back into its lane or stays as a wreck.
##   CHEAP (out of view): frozen, and simply slid along the route by the same speed
##     model. No collisions, no steering - it only has to be somewhere plausible.
##
## The manager flips a car between modes (it owns the camera knowledge).

const TrafficLaneScript := preload("res://scripts/traffic/traffic_lane.gd")
const TrafficRouteScript := preload("res://scripts/traffic/traffic_route.gd")

## Half-length (m) of the stretch of road around a junction node that belongs to
## the junction: a car waits at its edge until it is granted.
const _JUNCTION_RADIUS := 8.0

## Emitted when something hits this car hard enough to take it out of control:
## `velocity_change` is how much (m/s) its velocity was changed by the impact.
signal impacted(velocity_change: float)

## Distance (m) before the end of its road at which a detailed car is handed to
## the next one, so it never crawls asymptotically toward an exact end and stalls.
const _END_TOLERANCE := 1.5
## Steepest grade (rise/run) the body will pitch to, so a mapping glitch can't
## tip a car onto its nose. tan(~40 deg).
const _MAX_GRADE := 0.84
## Fastest (m/s) a detailed car is pulled back to the ground. On the road the
## error is centimetres; this only matters after a knock has put it off the road.
const _MAX_HEIGHT_CORRECTION := 3.0
## How far (m) the underside is held above the ground surface. A hull edge sitting
## exactly on a terrain triangle edge gets a contact with a wall-like normal and
## stops dead; a few centimetres of air keeps it out of contact altogether.
const _GROUND_CLEARANCE := 0.03
## How fast the wheels can be turned (rad/s), and how quickly they follow the
## pursuit command. Together they take the twitch out of the steering.
const _STEER_RATE := 1.1
const _STEER_SMOOTHING := 9.0
## A commanded-vs-actual disagreement that means "something hit me".
const _CRASH_DELTA_V := 2.0
const _CRASH_DELTA_YAW := 0.2
## Share of the stopping distance looked ahead for corners, and its cap (m).
const _CORNER_LOOK_MIN := 12.0
const _CORNER_LOOK_MAX := 60.0
## Seconds a hit car slides before it may try to drive on, and the longest it waits.
const _CRASH_SETTLE_TIME := 1.2
const _CRASH_GIVE_UP_TIME := 6.0

## Cruise speed on the current road (m/s). Set by the manager from the speed limit.
var cruise_speed: float = 8.0
## Vehicle this car is (size, colour, dynamics). Set via apply_spec().
var spec: TrafficVehicleSpec = null
var body_length: float = 4.0
var body_width: float = 1.8
## Seconds spent at a standstill because it is giving way. The manager lets a car
## that has waited too long go, which unlocks four-way standoffs.
var yield_wait: float = 0.0
## Seconds this car has been (nearly) stationary on the road. A very long wait is
## a sign of gridlock, and the manager clears such cars once nobody can see them.
var stuck_time: float = 0.0
## Physics frame until which this car, having waited too long, may pull out
## regardless of who has priority. Held for a few seconds so it doesn't creep
## forward and re-stop the moment the standoff is broken.
var priority_until: int = 0
## Instance id of whatever is currently holding this car back (0 = nothing).
var blocker: int = 0
## On a roundabout: has priority over traffic entering it.
var on_roundabout: bool = false
## Elevation of the terrain surface at a world (x, z), as `func(x, z) -> float`
## (NAN where unknown). Set by the manager; without it the car rides the route's
## own heights.
var ground_sampler: Callable = Callable()
## Height of the bridge deck or ramp a car is on at a world (x, z), as
## `func(x, z, route_y) -> float` (NAN when on none). The terrain is below a deck,
## so without this a car on a bridge would be set on the ground under it.
var deck_sampler: Callable = Callable()
## Whether the junction ahead has granted this car entry (see TrafficJunctions).
## Always true when there is no junction to wait for.
var junction_granted: bool = true
## True when the route ends at a dead end and the car has stopped at the end of it.
var dead_end: bool = false
## The lane this car keeps to, counted from the kerb on its right (0 is the
## right-hand lane). The manager carries it across junctions; a road with fewer
## lanes clamps it.
var lane: int = 0

var _lane_offset: float = 0.0
## Where the current lane starts and ends, right of the centreline, when that is
## not `_lane_offset`: NAN keeps the road's own lane. See TrafficLane.sliding_offset_polyline.
var _lane_start: float = NAN
var _lane_end: float = NAN
var _path: PackedVector3Array = PackedVector3Array()
var _path_length: float = 0.0
var _way_id: int = -1
var _reversed: bool = false

var _cur_lane: PackedVector3Array = PackedVector3Array()
var _next_lane: PackedVector3Array = PackedVector3Array()
var _trim_in: float = 0.0
var _next_trim: float = 0.0
var _route: TrafficRoute = null
var _handoff_s: float = 0.0
## Progress along _route (m).
var _s: float = 0.0

var _detailed: bool = false
var _speed: float = 0.0
var _yaw: float = 0.0
var _pitch: float = 0.0
var _steer: float = 0.0
var _wheelbase: float = 2.6
var _ride_height: float = 0.5

var _gap: float = INF
var _lead_speed: float = 0.0
var _yielding: bool = false
var _braking: bool = false
var _long_accel: float = 0.0

var _cmd_vel: Vector3 = Vector3.ZERO
var _has_cmd: bool = false
var _crashed: bool = false
var _wrecked: bool = false
var _crash_time: float = 0.0
var _vis_pitch: float = 0.0
var _vis_roll: float = 0.0

var _exit_node: int = 0
## Junction just driven through, still held until the car is clear of it, and the
## progress on the new road at which that happens.
var _held_node: int = 0
var _hold_until: float = 0.0
var _zone_in: float = INF
var _zone_out: float = INF
var _entry_dir: Vector2 = Vector2.ZERO
var _turn_through: float = 0.0

var _tail_material: StandardMaterial3D = null

@onready var _visual: Node3D = $Visual
@onready var _mesh: MeshInstance3D = $Visual/Mesh
@onready var _hull_shape: CollisionShape3D = $Collision
@onready var _cabin_shape: CollisionShape3D = $CabinCollision


func _ready() -> void:
	# Roll stays locked so a clipped car can spin and slide but never rolls over;
	# pitch is ours (the road grade), yaw is ours (steering).
	axis_lock_angular_z = true
	freeze = true
	# Main runs PROCESS_MODE_ALWAYS so Escape works; traffic must opt back into
	# pausing or it would keep driving through the pause menu.
	process_mode = Node.PROCESS_MODE_PAUSABLE
	if spec == null:
		apply_spec(TrafficVehicleSpec.from_kind(TrafficVehicleSpec.Kind.HATCHBACK, RandomNumberGenerator.new()))


# ─── Vehicle ──────────────────────────────────────────────────────────────────

## Become this vehicle: model, paint, collision shape, mass and dynamics.
func apply_spec(s: TrafficVehicleSpec) -> void:
	spec = s
	body_length = s.length
	body_width = s.width
	_wheelbase = s.wheelbase
	mass = s.mass
	var profile := TrafficVehicleSpec.profile(s.kind)
	var hull_h: float = float(profile["belt"]) * s.variation
	_ride_height = hull_h * 0.5

	var hull := BoxShape3D.new()
	hull.size = Vector3(s.width * 0.97, hull_h, s.length * 0.98)
	_hull_shape.shape = hull
	_hull_shape.position = Vector3.ZERO

	var cabin_pts: Array = profile["cabin"]
	var u0: float = cabin_pts[0][0]
	var u1: float = cabin_pts[cabin_pts.size() - 1][0]
	var roof := 0.0
	for c: Array in cabin_pts:
		roof = maxf(roof, float(c[1]))
	var cabin_h := (roof - float(profile["belt"])) * s.variation * 0.92
	var cabin := BoxShape3D.new()
	cabin.size = Vector3(s.width * 0.82, cabin_h, (u1 - u0) * s.length * 0.9)
	_cabin_shape.shape = cabin
	_cabin_shape.position = Vector3(0.0, hull_h * 0.5 + cabin_h * 0.5, (-0.5 + (u0 + u1) * 0.5) * s.length)

	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, -hull_h * 0.3, 0.0)

	_mesh.mesh = TrafficVehicleMesh.mesh_for(s.kind)
	_mesh.position = Vector3(0.0, -_ride_height, 0.0)
	_mesh.scale = Vector3.ONE * s.variation
	_mesh.set_surface_override_material(TrafficVehicleMesh.SURF_PAINT, TrafficVehicleMesh.make_paint_material(s.color))
	_tail_material = TrafficVehicleMesh.make_tail_material()
	_mesh.set_surface_override_material(TrafficVehicleMesh.SURF_TAIL, _tail_material)
	_braking = false


# ─── Routing ──────────────────────────────────────────────────────────────────

## Assign a route and hard-place the car on it (a teleport). Used for fresh spawns
## and recycling. `path` is the road centreline in travel order and `lane_offset`
## how far to the driver's right of it the car drives. way_id / reversed identify
## the road for the manager; pass way_id = -1 for an anonymous route (a test).
func set_route(path: PackedVector3Array, start_distance: float, way_id: int = -1, reversed: bool = false, lane_offset: float = 0.0, lane_start: float = NAN) -> void:
	_set_road(path, way_id, reversed, lane_offset, lane_start)
	_trim_in = 0.0
	_next_lane = PackedVector3Array()
	_next_trim = 0.0
	_exit_node = 0
	_held_node = 0
	junction_granted = true
	dead_end = false
	yield_wait = 0.0
	_crashed = false
	_wrecked = false
	stuck_time = 0.0
	_steer = 0.0
	_has_cmd = false
	_rebuild_route()
	_s = clampf(start_distance, 0.0, _route.length if _route != null else 0.0)
	_speed = cruise_speed * 0.7 if _route != null else 0.0
	_gap = INF
	_set_parked(_route == null)
	_snap_to_path()


## An unrouted car is out of the game: invisible, non-solid and frozen, until it is
## given a route again.
func _set_parked(parked: bool) -> void:
	visible = not parked
	_hull_shape.disabled = parked
	_cabin_shape.disabled = parked
	if parked:
		set_detailed(false)


## Continue onto the next road at a junction. The car keeps its speed and, when
## detailed, its exact position and heading: the route it has been following
## already ran through the turn and ends where the new road's own line begins.
func continue_route(path: PackedVector3Array, start_distance: float, way_id: int, reversed: bool, lane_offset: float = 0.0, lane_start: float = NAN) -> void:
	var carry := _s - _handoff_s
	_held_node = _exit_node
	_set_road(path, way_id, reversed, lane_offset, lane_start)
	_trim_in = _next_trim
	# The new road starts `_trim_in` metres past the junction node.
	_hold_until = _JUNCTION_RADIUS - _trim_in + body_length * 0.5
	_next_lane = PackedVector3Array()
	_next_trim = 0.0
	_exit_node = 0
	junction_granted = true
	dead_end = false
	_rebuild_route()
	var route_len := _route.length if _route != null else 0.0
	_s = clampf(maxf(carry, start_distance), 0.0, route_len)
	if _detailed and _route != null:
		_s = _route.project(global_position, _s)


## Tell the car which road follows the current one, so it can round the junction
## and see the next corner coming. `path` is that road's centreline in travel
## order; pass an empty path for "no road follows" (a dead end). `junction_offset`
## is where, right of the centreline, both lanes cross the junction when that is not
## each road's own lane, and `next_end_offset` where the next road's lane ends.
func set_next_route(path: PackedVector3Array, lane_offset: float = 0.0, junction_node: int = 0, junction_offset: float = NAN, next_end_offset: float = NAN) -> void:
	var has_next := path.size() >= 2
	_lane_end = junction_offset if has_next else NAN
	if _path.size() >= 2:
		_cur_lane = _lane_of(_path, _lane_offset, _lane_start, _lane_end)
	_next_lane = _lane_of(path, lane_offset, junction_offset, next_end_offset) if has_next else PackedVector3Array()
	_exit_node = junction_node if has_next else 0
	var before := _s
	_rebuild_route()
	if _route != null:
		_s = minf(before, _route.length)
		if _detailed and _s >= _handoff_s - 8.0:
			_s = _route.project(global_position, _s)


func has_successor() -> bool:
	return _next_lane.size() >= 2


func _set_road(path: PackedVector3Array, way_id: int, reversed: bool, lane_offset: float, lane_start: float = NAN) -> void:
	_path = path
	_path_length = _polyline_length(path)
	_way_id = way_id
	_reversed = reversed
	_lane_offset = lane_offset
	_lane_start = lane_start
	_lane_end = NAN
	_cur_lane = _lane_of(path, lane_offset, lane_start) if path.size() >= 2 else PackedVector3Array()


static func _lane_of(path: PackedVector3Array, offset: float, start_offset: float = NAN, end_offset: float = NAN) -> PackedVector3Array:
	var from := offset if is_nan(start_offset) else start_offset
	var to := offset if is_nan(end_offset) else end_offset
	return TrafficLaneScript.smooth(TrafficLaneScript.sliding_offset_polyline(path, offset, from, to))


## Join [current lane] + [rounded turn] + [next lane] into the one smooth line the
## car steers along. Both roads are shortened by the same tangent length so the
## turn is a proper fillet; the car is handed to the next road when it reaches the
## end of the turn.
func _rebuild_route() -> void:
	if _cur_lane.size() < 2:
		_route = null
		_handoff_s = 0.0
		return
	var cur_len: float = TrafficLaneScript.xz_length(_cur_lane)
	var line: PackedVector3Array
	var handoff := INF
	if _next_lane.size() >= 2:
		var next_len: float = TrafficLaneScript.xz_length(_next_lane)
		var d_out: Vector3 = TrafficLaneScript.end_direction(_cur_lane)
		var d_in: Vector3 = TrafficLaneScript.start_direction(_next_lane)
		var t: float = TrafficLaneScript.fillet_trim(d_out, d_in)
		t = minf(t, (cur_len - _trim_in) * TrafficLaneScript.MAX_TRIM_SHARE)
		t = minf(t, next_len * TrafficLaneScript.MAX_TRIM_SHARE)
		t = maxf(t, 0.0)
		_next_trim = t
		var a: PackedVector3Array = TrafficLaneScript.trim(_cur_lane, _trim_in, t)
		var b: PackedVector3Array = TrafficLaneScript.trim(_next_lane, t, 0.0)
		var turn: PackedVector3Array = TrafficLaneScript.connector(
			a[a.size() - 1], TrafficLaneScript.end_direction(a), b[0], TrafficLaneScript.start_direction(b))
		line = a
		var chain := PackedVector3Array([a[a.size() - 1]])
		chain.append_array(turn)
		handoff = TrafficLaneScript.xz_length(a) + TrafficLaneScript.xz_length(chain)
		line.append_array(turn)
		for i: int in range(1, b.size()):
			line.append(b[i])
	else:
		_next_trim = 0.0
		line = TrafficLaneScript.trim(_cur_lane, _trim_in, 0.0)
	_route = TrafficRouteScript.from_polyline(line)
	if _route.is_empty():
		_route = null
		_handoff_s = 0.0
		return
	_handoff_s = minf(handoff, _route.length) if handoff < INF else _route.length
	_update_junction_zone(cur_len)


## Where along the route the junction ahead starts and ends, and which way the car
## enters and leaves it.
func _update_junction_zone(cur_len: float) -> void:
	if _exit_node == 0 or not has_successor() or _route == null:
		_zone_in = INF
		_zone_out = INF
		return
	var node_s := cur_len - _trim_in
	_zone_in = maxf(node_s - _JUNCTION_RADIUS, 0.0)
	_zone_out = minf(node_s + _JUNCTION_RADIUS, _route.length)
	var din := _route.dir_at(_zone_in)
	var dout := _route.dir_at(_zone_out)
	_entry_dir = Vector2(din.x, din.z).normalized() if Vector2(din.x, din.z).length_squared() > 0.0001 else Vector2.ZERO
	var fo := Vector2(dout.x, dout.z)
	_turn_through = absf(_entry_dir.angle_to(fo)) if _entry_dir != Vector2.ZERO and fo.length_squared() > 0.0001 else 0.0


# ─── State queries ────────────────────────────────────────────────────────────

func path_length() -> float:
	return _path_length


func distance_along() -> float:
	return _s


func current_way_id() -> int:
	return _way_id


func is_reversed() -> bool:
	return _reversed


## Metres run past the hand-off point, so the next road starts that far in and
## speed stays continuous across the seam.
func overshoot() -> float:
	return maxf(0.0, _s - _handoff_s)


## True once the car has reached (within a small tolerance of) the end of its
## road and should be handed on, or held at a dead end. Also true for an unrouted
## car so it is picked up at once.
func is_finished() -> bool:
	if _route == null:
		return true
	var slack := _END_TOLERANCE
	if not has_successor():
		# With nothing ahead the car stops short of the end, so "arrived" has to
		# count the room it leaves.
		slack += body_length * 0.5 + TrafficDriving.MIN_GAP
	return _s >= _handoff_s - slack


func is_detailed() -> bool:
	return _detailed


## Is the car on the road and drawn? (An unrouted car is parked out of sight.)
func is_on_road() -> bool:
	return _way_id != -1 and visible


func is_braking() -> bool:
	return _braking


## Where the body model is drawn, size jitter included, for recording a replay.
func model_transform() -> Transform3D:
	return _mesh.global_transform


func is_crashed() -> bool:
	return _crashed


## A hit car that could not recover onto the road. The manager removes it once it
## is out of sight.
func is_wrecked() -> bool:
	return _wrecked


func crash_age() -> float:
	return _crash_time if _crashed else 0.0


## Speed along its heading (m/s).
func current_speed() -> float:
	if _crashed:
		return Vector2(linear_velocity.x, linear_velocity.z).length()
	return _speed


func heading() -> Vector3:
	if _crashed:
		var f := -global_transform.basis.z
		f.y = 0.0
		return f.normalized() if f.length_squared() > 0.0001 else Vector3(0, 0, -1)
	return Vector3(-sin(_yaw), 0.0, -cos(_yaw))


## How far the car is from its lane line (m); 0 when unrouted.
func cross_track_error() -> float:
	if _route == null:
		return 0.0
	return absf(_route.lateral_offset(global_position, _route.project(global_position, _s)))


func route_curvature_here() -> float:
	return _route.curvature_at(_s) if _route != null else 0.0


## Where this car intends to be `dist` metres further along (world position).
func route_point_ahead(dist: float) -> Vector3:
	return _route.pos_at(_s + dist) if _route != null else global_position


# ─── Junctions ────────────────────────────────────────────────────────────────

## The junction the car has just driven through and is still clearing (0 = none).
## It must keep hold of it, or a crossing stream would be let onto its tail.
func holding_node() -> int:
	# Let go once clear - or on reaching the next stop line, since a car must never
	# sit holding one junction while it waits for the next.
	if _held_node != 0 and (_s >= _hold_until or (has_junction() and _s >= _zone_in - 4.5)):
		_held_node = 0
	return _held_node


## True while a junction lies ahead that this car must be granted entry to.
func has_junction() -> bool:
	return _exit_node != 0 and _zone_in < INF


## Metres from the car to the edge of the junction ahead (INF when none).
func junction_distance() -> float:
	return _zone_in - _s if has_junction() else INF


func junction_node() -> int:
	return _exit_node


## Identity of the stream this car arrives in: its road and direction of travel.
func entry_key() -> int:
	return _way_id ^ (1 if _reversed else 0)


func junction_entry_dir() -> Vector2:
	return _entry_dir


func junction_turn() -> float:
	return _turn_through


## The car has reached the junction's edge and is committed to it.
func in_junction() -> bool:
	return _s >= _zone_in - 1.0


# ─── Awareness (fed by the manager) ───────────────────────────────────────────

## The most restrictive thing ahead this frame: bumper-to-bumper gap and the
## speed it is doing along our heading.
func set_constraint(gap: float, lead_speed: float, yielding: bool, blocker_id: int = 0) -> void:
	_gap = gap
	_lead_speed = lead_speed
	_yielding = yielding
	blocker = blocker_id


## Snapshot of this car for TrafficAvoidance, with its intended path sampled every
## `step` metres out to `horizon`.
func avoidance_body(horizon: float, step: float) -> TrafficAvoidance.Body:
	var b := TrafficAvoidance.Body.new()
	b.id = get_instance_id()
	b.pos = global_position
	b.forward = heading()
	b.speed = current_speed()
	b.half_length = body_length * 0.5
	b.half_width = body_width * 0.5
	b.blocker = blocker
	b.controlled = true
	b.turn = _upcoming_turn()
	b.priority = 1 if on_roundabout else 0
	b.path_step = step
	var pts := PackedVector3Array()
	pts.append(global_position)
	if _route != null and not _crashed:
		var count := ceili(horizon / step)
		for k: int in range(1, count + 1):
			pts.append(_route.pos_at(_s + k * step))
	else:
		pts.append(global_position + b.forward * step)
	b.path = pts
	return b


## How far the route bends over the next stretch (rad), by comparing the heading
## here with the heading 14 m on.
func _upcoming_turn() -> float:
	if _route == null or _crashed:
		return 0.0
	var a := _route.dir_at(_s)
	var b := _route.dir_at(_s + 14.0)
	var fa := Vector2(a.x, a.z)
	var fb := Vector2(b.x, b.z)
	if fa.length_squared() < 0.0001 or fb.length_squared() < 0.0001:
		return 0.0
	return absf(fa.angle_to(fb))


# ─── Level of detail ──────────────────────────────────────────────────────────

func set_detailed(detailed: bool) -> void:
	if detailed == _detailed:
		return
	_detailed = detailed
	freeze = not detailed
	can_sleep = not detailed
	_crashed = false
	_has_cmd = false
	if detailed:
		sleeping = false
		_snap_to_path()
		var f := heading()
		linear_velocity = f * _speed
		angular_velocity = Vector3.ZERO
	else:
		if _route != null:
			_s = _route.project(global_position, _s, 10.0, 40.0)
		_snap_to_path()
		_vis_pitch = 0.0
		_vis_roll = 0.0
		if _visual != null:
			_visual.rotation = Vector3.ZERO


# ─── Driving ──────────────────────────────────────────────────────────────────

func _physics_process(delta: float) -> void:
	if _route == null or _detailed:
		return
	_speed = _next_speed(delta)
	_s = minf(_s + _speed * delta, _route.length)
	_snap_to_path()


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if not _detailed or _route == null:
		return
	var dt := state.step
	var xf := state.transform
	var vel := state.linear_velocity
	var flat_vel := Vector3(vel.x, 0.0, vel.z)

	if _crashed:
		_slide_after_hit(state, dt, flat_vel)
		return
	if _has_cmd and _was_hit(xf, flat_vel):
		var change := (flat_vel - _cmd_vel).length()
		_enter_crash()
		impacted.emit(change)
		_slide_after_hit(state, dt, flat_vel)
		return

	_s = _route.project(xf.origin, _s)
	_speed = _next_speed(dt)
	_steer_toward_lane(xf.origin, dt)
	var yaw_rate := TrafficDriving.yaw_rate(_speed, _wheelbase, _steer)
	_yaw += yaw_rate * dt

	var fwd := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
	var fit := _ground_fit(xf.origin, fwd)
	_pitch = atan(fit.y)
	var origin := xf.origin
	var limit := _MAX_HEIGHT_CORRECTION * dt
	origin.y += clampf(fit.x - origin.y, -limit, limit)
	var basis := Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch)
	state.transform = Transform3D(basis, origin)
	state.angular_velocity = Vector3.ZERO
	# Horizontal speed is what the route is measured in; the climb rate that goes
	# with it carries the body up the grade between height corrections.
	var cmd := fwd * _speed + Vector3.UP * (_speed * fit.y)
	state.linear_velocity = cmd
	_cmd_vel = Vector3(cmd.x, 0.0, cmd.z)
	_has_cmd = true
	_sway(dt, yaw_rate)


## Height of the ground at `point`, which lies `ahead` metres along the car's route
## from where it is. The terrain mesh the body actually rests on when the manager
## supplies it, or the deck of a bridge or ramp the route is on; else the route.
func _ground_height(point: Vector3, ahead: float) -> float:
	if ground_sampler.is_valid():
		var h: float = ground_sampler.call(point.x, point.z)
		if not is_nan(h):
			if deck_sampler.is_valid():
				var deck: float = deck_sampler.call(point.x, point.z, _route.pos_at(_s + ahead).y)
				if not is_nan(deck):
					return maxf(h, deck)
			return h
	return _route.pos_at(_s + ahead).y


## Where a car at `pos`, heading `fwd` (horizontal, unit), sits on the ground:
## x is the height of its origin, y the slope (rise over run) it is pitched to.
##
## Height and pitch come from the ground, not from physics and not from the route.
## A body that climbs a beat late drives its nose into the rising road, which reads
## as a hit and puts the car into its crash slide - on a hill it would crash at the
## foot, creep up and crash again, going nowhere. And the route is only the road's
## nodes joined by straight lines, which on a long straight run cuts through a rise
## or hangs over a dip by the better part of a metre; a car placed on it ends up
## inside the terrain.
##
## `clear_hull` also lifts the body until its whole footprint is above the ground.
## The pitch is only the slope between the wheels and the body cannot roll, so at
## the foot of a ramp, over a crest or across a camber an end or an edge of the hull
## would otherwise dig in.
func _ground_fit(pos: Vector3, fwd: Vector3, clear_hull: bool = true) -> Vector2:
	var half := _wheelbase * 0.5
	var front := _ground_height(pos + fwd * half, half)
	var rear := _ground_height(pos - fwd * half, -half)
	var slope := clampf((front - rear) / _wheelbase, -_MAX_GRADE, _MAX_GRADE)
	var rest := (front + rear) * 0.5
	if clear_hull:
		var side := fwd.cross(Vector3.UP) * (body_width * 0.5)
		var reach := body_length * 0.5
		rest = -INF
		for ds: float in [-reach, 0.0, reach]:
			var along := pos + fwd * ds
			var lift := -ds * slope
			rest = maxf(rest, _ground_height(along, ds) + lift)
			rest = maxf(rest, _ground_height(along + side, ds) + lift)
			rest = maxf(rest, _ground_height(along - side, ds) + lift)
	return Vector2(rest + _ride_height + _GROUND_CLEARANCE, slope)


## Pure pursuit: wheel angle toward a point on the lane ahead, then eased in.
func _steer_toward_lane(pos: Vector3, dt: float) -> void:
	var look := TrafficDriving.look_ahead(_speed)
	var target := _route.pos_at(_s + look)
	var to := target - pos
	to.y = 0.0
	if to.length_squared() < 0.01:
		return
	var fwd := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
	var right := fwd.cross(Vector3.UP)
	var alpha := atan2(-to.dot(right), to.dot(fwd))
	var limit := TrafficDriving.steer_limit(_speed, _wheelbase)
	var want := clampf(TrafficDriving.pursuit_steer(alpha, _wheelbase, look), -limit, limit)
	var eased := lerpf(_steer, want, 1.0 - exp(-_STEER_SMOOTHING * dt))
	_steer = move_toward(_steer, eased, _STEER_RATE * dt)


## One step of the longitudinal controller. Returns the new speed.
func _next_speed(dt: float) -> float:
	var gap := _gap
	var lead := _lead_speed
	# A route with nothing after it is a wall: stop short of its end.
	if not has_successor():
		var wall := _route.length - _s - body_length * 0.5
		if wall < gap:
			gap = maxf(wall, 0.0)
			lead = 0.0
	# Stop at the edge of a junction that has not admitted us - or one we could not
	# get out of, because the road beyond is backed up. Entering anyway would leave
	# the car sitting in the box and block everyone else.
	if has_junction() and _s < _zone_in - 1.0:
		var must_wait := not junction_granted
		if not must_wait and _lead_speed < 2.0:
			must_wait = _gap < (_zone_out - _s) + body_length + 3.0
		if must_wait:
			var line := _zone_in - _s - body_length * 0.5
			if line < gap:
				gap = maxf(line, 0.0)
				lead = 0.0
	var desired := minf(cruise_speed, _corner_cap())
	var accel := TrafficDriving.idm_accel(_speed, desired, spec.max_accel if spec != null else 2.0, gap, lead)
	var need := _corner_decel()
	if need > 0.0:
		accel = minf(accel, -need)
	accel = clampf(accel, -TrafficDriving.MAX_BRAKE, 4.0)
	_long_accel = accel
	var v := maxf(_speed + accel * dt, 0.0)
	# Never roll into something we are already touching.
	if gap < 0.3 and v > lead:
		v = minf(v, maxf(lead, 0.0))
	_set_brake_lights(accel < -0.9 or (v < 0.3 and gap < 6.0))
	_track_standstill(v, dt)
	stuck_time = stuck_time + dt if v < 0.3 else 0.0
	return v


## Fastest the bend under and just ahead of the car can be taken. Used as the
## desired speed, so the car settles on it smoothly rather than hunting around it.
func _corner_cap() -> float:
	var cap := INF
	var d := 0.0
	while d <= 6.0:
		cap = minf(cap, TrafficDriving.corner_speed(_route.curvature_at(_s + d)))
		d += 2.0
	return cap


## Strongest braking needed to take the bends in the next stretch of road at a
## comfortable lateral acceleration (0 when none is needed).
func _corner_decel() -> float:
	var v := _speed
	var look := clampf(v * v / (2.0 * TrafficDriving.COMFORT_BRAKE) + 8.0, _CORNER_LOOK_MIN, _CORNER_LOOK_MAX)
	var need := 0.0
	var step := 3.0
	var d := step
	while d <= look and _s + d <= _route.length:
		var limit := TrafficDriving.corner_speed(_route.curvature_at(_s + d))
		if limit < v:
			need = maxf(need, TrafficDriving.required_decel(v, limit, d))
		d += step
	return need


func _track_standstill(v: float, dt: float) -> void:
	if v < 0.4 and _yielding and _gap < 12.0:
		yield_wait += dt
	elif v > 1.5:
		yield_wait = 0.0


func _set_brake_lights(on: bool) -> void:
	if on == _braking or _tail_material == null:
		return
	_braking = on
	_tail_material.emission_energy_multiplier = TrafficVehicleMesh.TAIL_BRAKING if on else TrafficVehicleMesh.TAIL_IDLE


## Lean into corners and dive under braking - purely visual, on the model only.
func _sway(dt: float, yaw_rate: float) -> void:
	var lat := _speed * yaw_rate
	var k := 1.0 - exp(-6.0 * dt)
	_vis_pitch = lerpf(_vis_pitch, clampf(_long_accel * 0.012, -0.05, 0.035), k)
	_vis_roll = lerpf(_vis_roll, clampf(-lat * 0.010, -0.05, 0.05), k)
	_visual.rotation = Vector3(_vis_pitch, 0.0, _vis_roll)


# ─── Collisions ───────────────────────────────────────────────────────────────

## Did physics move us differently from what we commanded last step?
func _was_hit(xf: Transform3D, flat_vel: Vector3) -> bool:
	if (flat_vel - _cmd_vel).length() > _CRASH_DELTA_V:
		return true
	var f := -xf.basis.z
	var yaw_now := atan2(-f.x, -f.z)
	return absf(wrapf(yaw_now - _yaw, -PI, PI)) > _CRASH_DELTA_YAW


func _enter_crash() -> void:
	_crashed = true
	_wrecked = false
	_crash_time = 0.0
	_set_brake_lights(true)
	_vis_pitch = 0.0
	_vis_roll = 0.0
	_visual.rotation = Vector3.ZERO


## Hit: leave the body to physics (with a lot of drag so it comes to rest) and,
## when still, decide whether the car can drive on or is a wreck.
func _slide_after_hit(state: PhysicsDirectBodyState3D, dt: float, flat_vel: Vector3) -> void:
	_crash_time += dt
	var drag := exp(-1.6 * dt)
	var v := state.linear_velocity
	state.linear_velocity = Vector3(v.x * drag, v.y, v.z * drag)
	state.angular_velocity *= exp(-2.5 * dt)
	var settled := _crash_time > _CRASH_SETTLE_TIME and flat_vel.length() < 0.8
	if (settled or _crash_time > _CRASH_GIVE_UP_TIME) and not _wrecked:
		_try_resume(state)


func _try_resume(state: PhysicsDirectBodyState3D) -> void:
	var xf := state.transform
	var f := -xf.basis.z
	f.y = 0.0
	if f.length_squared() < 0.0001:
		_wrecked = true
		return
	f = f.normalized()
	var s := _route.project(xf.origin, _s, 8.0, 60.0)
	var tangent := _route.dir_at(s)
	tangent.y = 0.0
	var heading_error := absf(f.angle_to(tangent.normalized())) if tangent.length_squared() > 0.0001 else 0.0
	var off_lane := absf(_route.lateral_offset(xf.origin, s))
	if xf.basis.y.y > 0.8 and heading_error < 1.3 and off_lane < 4.5:
		_s = s
		_yaw = atan2(-f.x, -f.z)
		_speed = maxf(0.0, Vector3(state.linear_velocity.x, 0.0, state.linear_velocity.z).dot(f))
		_steer = 0.0
		_pitch = 0.0
		_has_cmd = false
		_crashed = false
	else:
		_wrecked = true


# ─── Pose ─────────────────────────────────────────────────────────────────────

## Place the body exactly on the route at the current progress, facing along it
## and pitched with the road grade - like a real car sitting on a hill.
func _snap_to_path() -> void:
	if _route == null:
		return
	var pos := _route.pos_at(_s)
	var dir := _route.dir_at(_s)
	var run := Vector2(dir.x, dir.z).length()
	if ground_sampler.is_valid() and run > 0.0001:
		var fit := _ground_fit(pos, Vector3(dir.x, 0.0, dir.z) / run, _detailed)
		pos.y = fit.x
		dir.y = fit.y * run
	else:
		pos.y += _ride_height
	global_position = pos
	var target: Variant = _slope_basis(dir)
	if target != null:
		global_transform.basis = target
		_yaw = atan2(-dir.x, -dir.z)
		_pitch = atan(clampf(dir.y / run, -_MAX_GRADE, _MAX_GRADE)) if run > 0.0001 else 0.0


## Orientation for travelling along `dir` on sloped ground: forward follows the
## full 3D direction (so the body pitches with the grade) while the right axis is
## kept horizontal so the car never rolls across the slope. Returns null for a
## degenerate direction so callers leave the current orientation alone.
func _slope_basis(dir: Vector3) -> Variant:
	var flat := Vector3(dir.x, 0.0, dir.z)
	if flat.length_squared() < 0.0001:
		return null
	flat = flat.normalized()
	var run := Vector2(dir.x, dir.z).length()
	var slope := 0.0
	if run > 0.0001:
		slope = clampf(dir.y / run, -_MAX_GRADE, _MAX_GRADE)
	var forward := (flat + Vector3.UP * slope).normalized()
	# forward x UP keeps the basis right-handed; UP x forward would be a
	# reflection, which the quaternion cast rejects.
	var right := forward.cross(Vector3.UP).normalized()
	var up := right.cross(forward).normalized()
	return Basis(right, up, -forward).orthonormalized()


## Arc-length distance (m from the road start) of the point on the road centreline
## nearest `world_pos`, in the XZ plane.
func _closest_distance(world_pos: Vector3) -> float:
	if _path.size() < 2:
		return 0.0
	var p := Vector2(world_pos.x, world_pos.z)
	var best_dist := 0.0
	var best_d2 := INF
	var travelled := 0.0
	for i: int in range(_path.size() - 1):
		var a := Vector2(_path[i].x, _path[i].z)
		var b := Vector2(_path[i + 1].x, _path[i + 1].z)
		var ab := b - a
		var seg_len := ab.length()
		if seg_len > 0.0001:
			var t := clampf((p - a).dot(ab) / (seg_len * seg_len), 0.0, 1.0)
			var d2 := p.distance_squared_to(a + ab * t)
			if d2 < best_d2:
				best_d2 = d2
				best_dist = travelled + t * seg_len
		travelled += seg_len
	return best_dist


static func _polyline_length(points: PackedVector3Array) -> float:
	return TrafficLaneScript.xz_length(points)
