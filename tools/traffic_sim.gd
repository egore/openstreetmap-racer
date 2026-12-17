extends SceneTree

## Headless traffic soak test: drops a TrafficManager into a synthetic town (curvy
## main street, cross streets, a roundabout and a dead end), drives a dummy player
## + chase camera through it, and reports how the AI cars actually behave.
##
##   godot --headless --path . --fixed-fps 60 -s tools/traffic_sim.gd -- --seconds 90 --seed 7
##
## The numbers it prints are the acceptance criteria for "AI cars drive like cars":
##   * cross-track error  - how far a car strays from its lane line
##   * side slip          - sideways velocity in the car's own frame (wobble/drift)
##   * yaw twitch         - frames rotating hard on a dead-straight road
##   * overlaps           - distinct car/car pairs whose footprints interpenetrated
##   * visible pops       - cars that appear / vanish / teleport inside the camera view
##   * stalled share      - how much of the time moving-capable cars sit at a standstill

const PLAYER_SPEED := 11.0
const POP_JUMP := 4.0

var _args := {}
var _manager: TrafficManager
var _player: Node3D
var _camera: Camera3D
var _sim: Node
var _seconds := 90.0
var _t := 0.0

var _prev_pos := {}
var _prev_yaw := {}
var _prev_yaw_rate := {}
var _known := {}
var _overlap_pairs := {}
var _active_overlaps := {}

var _frames_detailed := 0
var _xte_sum_sq := 0.0
var _xte_max := 0.0
var _slip_sum := 0.0
var _slip_max := 0.0
var _jerk_sum := 0.0
var _jerk_max := 0.0
var _twitch_frames := 0
var _straight_frames := 0
var _pops_appear := 0
var _pops_vanish := 0
var _pops_jump := 0
var _car_frames := 0
var _stalled_frames := 0
var _speed_sum := 0.0
var _max_cars := 0
var _crash_states := 0
var _stall_reasons := {}
var _overlap_log: Array[String] = []
var _stall_run := {}
var _stall_longest: Array[String] = []
var _last_way := {}
var _way_changed_at := {}
var _was_detailed := {}
var _pop_log: Array[String] = []
var _twitch_log: Array[String] = []


func _initialize() -> void:
	_watchdog()
	var user := OS.get_cmdline_user_args()
	for i: int in range(user.size()):
		if user[i].begins_with("--") and i + 1 < user.size():
			_args[user[i].trim_prefix("--")] = user[i + 1]
	_seconds = float(_args.get("seconds", 90.0))
	seed(int(_args.get("seed", 7)))
	_build.call_deferred()


func _build() -> void:
	FrameTracer.set_enabled(true)
	FrameTracer.set_threshold_ms(1000.0)
	root.size = Vector2i(1280, 720)
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2000, 2, 2000)
	shape.shape = box
	shape.position = Vector3(0, -1, 0)
	floor_body.add_child(shape)
	root.add_child(floor_body)

	_player = Node3D.new()
	root.add_child(_player)
	_player.global_position = Vector3(-250, 0, 6)

	_camera = Camera3D.new()
	_camera.fov = 70.0
	_camera.far = 2000.0
	root.add_child(_camera)
	_camera.current = true

	var net := TrafficRoadNetwork.new()
	net.build(_make_town())

	_manager = TrafficManager.new()
	root.add_child(_manager)
	_manager._car = _player
	_manager._network = net
	_manager._network_built = true
	_manager._network_center = _player.global_position
	_manager._use_threads = false
	_manager._rng.seed = int(_args.get("seed", 7))
	_manager._refresh_population()

	_sim = Node.new()
	_sim.set_script(load("res://tools/traffic_sim_node.gd"))
	_sim.set("sim", self)
	root.add_child(_sim)


## Called every physics frame by the harness node, after the manager has run.
func step(delta: float) -> void:
	_t += delta
	_player.global_position += Vector3(PLAYER_SPEED * delta, 0, 0)
	var px := _player.global_position.x
	_player.global_position.z = 12.0 * sin(px / 90.0) + 6.0
	_camera.global_position = _player.global_position + Vector3(-9, 4.5, 0)
	_camera.look_at(_player.global_position + Vector3(12, 1, 0), Vector3.UP)

	var cars := _cars()
	_max_cars = maxi(_max_cars, cars.size())
	var live := {}
	for c: TrafficCar in cars:
		var id := c.get_instance_id()
		live[id] = true
		_observe_car(c, id, delta)
	for id: int in _prev_pos.keys():
		if not live.has(id):
			_prev_pos.erase(id)
	_check_overlaps(cars)

	if absf(_t - float(_args.get("dump", -1))) < delta * 0.5:
		_dump_queues()
	if _t >= _seconds:
		_report()
		quit(0)


func _cars() -> Array[TrafficCar]:
	return _manager._cars


func _visible(p: Vector3) -> bool:
	return _camera.is_position_in_frustum(p) and p.distance_to(_camera.global_position) < 260.0


func _observe_car(c: TrafficCar, id: int, delta: float) -> void:
	var pos := c.global_position
	var fwd := -c.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	if not _known.has(id):
		_known[id] = true
		if _t > 1.0 and _visible(pos):
			_pops_appear += 1
			_pop_log.append("t=%.1f NEW car at %.0f m from camera" % [_t, pos.distance_to(_camera.global_position)])
	elif _prev_pos.has(id):
		var prev: Vector3 = _prev_pos[id]
		if prev.distance_to(pos) > POP_JUMP and c.current_way_id() != -1:
			if _visible(prev) and not _visible(pos):
				_pops_vanish += 1
			elif _visible(pos) and not _visible(prev):
				_pops_appear += 1
				_pop_log.append("t=%.1f MOVED %.1f m into view, %.0f m from camera, detailed=%s" % [_t, prev.distance_to(pos), pos.distance_to(_camera.global_position), c.is_detailed()])
			elif _visible(pos) and _visible(prev):
				_pops_jump += 1
	_prev_pos[id] = pos
	if int(_last_way.get(id, -2)) != c.current_way_id():
		_last_way[id] = c.current_way_id()
		_way_changed_at[id] = _t
	var was_detailed := bool(_was_detailed.get(id, false))
	_was_detailed[id] = c.is_detailed()

	_car_frames += 1
	var vel := c.linear_velocity
	var speed := c.current_speed()
	_speed_sum += speed
	if c.current_way_id() != -1 and speed < 0.4 and not c.dead_end:
		_stalled_frames += 1
		var reason := "free"
		if c.dead_end:
			reason = "dead_end"
		elif c.is_crashed():
			reason = "crashed"
		elif c._gap < INF and c._yielding:
			reason = "yielding"
		elif c._gap < INF:
			reason = "following"
		_stall_reasons[reason] = int(_stall_reasons.get(reason, 0)) + 1
		var run: float = float(_stall_run.get(id, 0.0)) + delta
		_stall_run[id] = run
		if reason != "dead_end" and is_equal_approx(fmod(run, 10.0), fmod(run, 10.0)) and run > 10.0 and run - delta <= 10.0:
			var other: TrafficCar = instance_from_id(c.blocker) as TrafficCar
			var desc := "blocker=player/none"
			if other != null:
				desc = "blocker at (%.0f,%.0f) h=(%.2f,%.2f) v=%.1f yielding=%s its blocker=%s wait=%.1f" % [other.global_position.x, other.global_position.z, other.heading().x, other.heading().z, other.current_speed(), other._yielding, str(other.blocker == c.get_instance_id()) + " (mutual)" if other.blocker == c.get_instance_id() else str(other.blocker != 0), other.yield_wait]
			_stall_longest.append("t=%.0f %s at (%.0f,%.0f) h=(%.2f,%.2f) gap %.1f wait %.1f prio=%s | %s | dbg cruise=%.1f accel=%.2f granted=%s hasj=%s zin=%.1f s=%.1f turn=%.2f cap=%.1f need=%.2f idm=%.2f succ=%s speed=%.2f gap=%.1f lead=%.1f" % [_t, reason, pos.x, pos.z, c.heading().x, c.heading().z, c._gap, c.yield_wait, str(Engine.get_physics_frames() < c.priority_until), desc, c.cruise_speed, c._long_accel, c.junction_granted, c.has_junction(), c._zone_in, c._s, c._turn_through, c._corner_cap(), c._corner_decel(), TrafficDriving.idm_accel(c._speed, c.cruise_speed, 2.0, c._gap, c._lead_speed), c.has_successor(), c._speed, c._gap, c._lead_speed])
	else:
		_stall_run[id] = 0.0

	if not c.is_detailed() or c.current_way_id() == -1:
		return
	_was_detailed[id] = true
	if c.has_method("is_crashed") and c.is_crashed():
		_crash_states += 1
		return
	_frames_detailed += 1
	var xte := c.cross_track_error()
	_xte_sum_sq += xte * xte
	_xte_max = maxf(_xte_max, xte)

	var right := fwd.cross(Vector3.UP)
	var slip := absf(vel.dot(right))
	_slip_sum += slip
	_slip_max = maxf(_slip_max, slip)

	var yaw := atan2(-fwd.x, -fwd.z)
	if _prev_yaw.has(id):
		var rate := wrapf(yaw - float(_prev_yaw[id]), -PI, PI) / delta
		if _prev_yaw_rate.has(id):
			var jerk := absf(rate - float(_prev_yaw_rate[id])) / delta
			_jerk_sum += jerk
			_jerk_max = maxf(_jerk_max, jerk)
		_prev_yaw_rate[id] = rate
		var mid_road: bool = c._s > 6.0 and c._s < c._handoff_s - 14.0
		if c.route_curvature_here() < 0.002 and speed > 2.0 and mid_road and _t - float(_way_changed_at.get(id, -9.0)) > 1.5 and was_detailed:
			_straight_frames += 1
			if absf(rate) > 0.25:
				_twitch_frames += 1
				if _twitch_log.size() < 12:
					_twitch_log.append("t=%.1f rate %.2f speed %.1f steer %.2f kappa %.4f s=%.1f/%.1f" % [_t, rate, speed, c._steer, c.route_curvature_here(), c._s, c._handoff_s])
	_prev_yaw[id] = yaw


func _check_overlaps(cars: Array[TrafficCar]) -> void:
	var now := {}
	for i: int in range(cars.size()):
		for j: int in range(i + 1, cars.size()):
			var a := cars[i]
			var b := cars[j]
			if a.current_way_id() == -1 or b.current_way_id() == -1:
				continue
			if a.global_position.distance_to(b.global_position) > 9.0:
				continue
			if _obb_overlap(a, b):
				var key := Vector2i(mini(a.get_instance_id(), b.get_instance_id()) % 100000, maxi(a.get_instance_id(), b.get_instance_id()) % 100000)
				now[key] = true
				if not _active_overlaps.has(key):
					_overlap_pairs[key] = int(_overlap_pairs.get(key, 0)) + 1
					_overlap_log.append("t=%.1f\n      A %s\n      B %s\n      queues: %s" % [_t, _car_state(a), _car_state(b), _queue_dump(a, b)])
	_active_overlaps = now


static func _dims(c: TrafficCar) -> Vector2:
	var l: Variant = c.get("body_length")
	var w: Variant = c.get("body_width")
	return Vector2(float(w) if w != null else 1.8, float(l) if l != null else 4.0)


static func _obb_overlap(a: TrafficCar, b: TrafficCar) -> bool:
	var da := _dims(a) * 0.5
	var db := _dims(b) * 0.5
	var ca := Vector2(a.global_position.x, a.global_position.z)
	var cb := Vector2(b.global_position.x, b.global_position.z)
	var fa := Vector2(-a.global_transform.basis.z.x, -a.global_transform.basis.z.z).normalized()
	var fb := Vector2(-b.global_transform.basis.z.x, -b.global_transform.basis.z.z).normalized()
	var axes := [fa, fa.orthogonal(), fb, fb.orthogonal()]
	var t := cb - ca
	for axis: Vector2 in axes:
		var ra := absf(fa.dot(axis)) * da.y + absf(fa.orthogonal().dot(axis)) * da.x
		var rb := absf(fb.dot(axis)) * db.y + absf(fb.orthogonal().dot(axis)) * db.x
		if absf(t.dot(axis)) > ra + rb:
			return false
	return true


func _report() -> void:
	FrameTracer.dump_summary()
	var n := maxi(_frames_detailed, 1)
	print("")
	print("===== traffic sim: %.0f s, max %d cars =====" % [_t, _max_cars])
	print("detailed car-frames        %d" % _frames_detailed)
	print("cross-track error  rms %.2f m   max %.2f m" % [sqrt(_xte_sum_sq / n), _xte_max])
	print("side slip          mean %.2f m/s max %.2f m/s" % [_slip_sum / n, _slip_max])
	print("yaw jerk           mean %.1f   max %.0f rad/s^2" % [_jerk_sum / n, _jerk_max])
	print("yaw twitch on straights    %d of %d frames (%.2f%%)" % [_twitch_frames, _straight_frames, 100.0 * _twitch_frames / maxi(_straight_frames, 1)])
	print("car/car overlaps           %d distinct events (%d pairs)" % [_overlap_total(), _overlap_pairs.size()])
	print("visible pops               appear %d  vanish %d  jump %d" % [_pops_appear, _pops_vanish, _pops_jump])
	print("mean speed                 %.2f m/s" % (_speed_sum / maxi(_car_frames, 1)))
	print("stalled share              %.1f%%" % (100.0 * _stalled_frames / maxi(_car_frames, 1)))
	print("crashed-state frames       %d" % _crash_states)
	print("stall reasons              %s" % str(_stall_reasons))
	for l: String in _overlap_log:
		print("  overlap: ", l)
	print("stalls > 10 s             %d" % _stall_longest.size())
	for l: String in _stall_longest:
		print("  stall: ", l)
	for l: String in _pop_log:
		print("  pop: ", l)
	for l: String in _twitch_log:
		print("  twitch: ", l)


func _car_state(c: TrafficCar) -> String:
	return "%s %.1fm pos(%.1f,%.1f) h(%.2f,%.2f) v=%.1f gap=%.1f yield=%s blocker=%s detailed=%s crashed=%s s=%.1f/%.1f wait=%.1f" % [c.spec.kind, c.body_length, c.global_position.x, c.global_position.z, c.heading().x, c.heading().z, c.current_speed(), c._gap, c._yielding, instance_from_id(c.blocker) == null if c.blocker == 0 else str(c.blocker), c.is_detailed(), c.is_crashed(), c._s, c._handoff_s, c.yield_wait]


func _dump_queues() -> void:
	for node: int in _manager._junctions._queues:
		var q: Array = _manager._junctions._queues[node]
		var waiting := false
		for r: TrafficJunctions.Request in q:
			if not r.granted and Engine.get_physics_frames() - r.since > 400:
				waiting = true
		if not waiting:
			continue
		print("QUEUE node %d" % node)
		for r: TrafficJunctions.Request in q:
			var c: TrafficCar = instance_from_id(r.car_id) as TrafficCar
			var d := "gone"
			if c != null:
				d = "pos(%.0f,%.0f) v=%.1f s=%.1f zin=%.1f zout=%.1f hold=%d gap=%.1f blk=%s way=%d" % [c.global_position.x, c.global_position.z, c.current_speed(), c._s, c._zone_in, c._zone_out, c._held_node, c._gap, str(c.blocker % 1000), c.current_way_id() % 1000]
			print("   car %d %s%s age=%d key=%d dir=(%.1f,%.1f) turn=%.1f  %s" % [r.car_id % 1000, "G" if r.granted else "w", "i" if r.inside else "-", Engine.get_physics_frames() - r.since, r.entry_key % 1000, r.entry_dir.x, r.entry_dir.y, r.turn, d])


func _queue_dump(a: TrafficCar, b: TrafficCar) -> String:
	var out := ""
	for c: TrafficCar in [a, b]:
		var r: TrafficJunctions.Request = _manager._junctions.request_of(c.get_instance_id())
		if r == null:
			out += "[car %d: no request] " % (c.get_instance_id() % 1000)
			continue
		out += "[car %d node %d key %d granted=%s inside=%s waited=%d f turn=%.2f dir=(%.1f,%.1f)] " % [c.get_instance_id() % 1000, r.node, r.entry_key % 1000, r.granted, r.inside, Engine.get_physics_frames() - r.since, r.turn, r.entry_dir.x, r.entry_dir.y]
		var q: Array = _manager._junctions._queues.get(r.node, [])
		out += "queue=" + str(q.map(func(x: TrafficJunctions.Request) -> String: return "%d:%s%s" % [x.car_id % 1000, "G" if x.granted else "w", "i" if x.inside else ""])) + " "
	return out


func _overlap_total() -> int:
	var total := 0
	for k: Vector2i in _overlap_pairs:
		total += int(_overlap_pairs[k])
	return total


# ─── Synthetic town ───────────────────────────────────────────────────────────

var _nodes := {}
var _data: OSMParser.OSMData
var _next_id := 1
var _next_way := 100


func _node(p: Vector3) -> int:
	var key := Vector2i(roundi(p.x * 10.0), roundi(p.z * 10.0))
	if _nodes.has(key):
		return _nodes[key]
	var n := OSMParser.OSMNode.new()
	n.id = _next_id
	_next_id += 1
	n.local_pos = p
	_data.nodes[n.id] = n
	_nodes[key] = n.id
	return n.id


func _way(points: Array, tags: Dictionary) -> void:
	var w := OSMParser.OSMWay.new()
	w.id = _next_way
	_next_way += 1
	w.tags = tags
	for p: Vector3 in points:
		w.node_ids.append(_node(p))
	_data.ways[w.id] = w


func _main_z(x: float) -> float:
	return 12.0 * sin(x / 90.0)


func _make_town() -> OSMParser.OSMData:
	_data = OSMParser.OSMData.new()
	var main: Array = []
	for x in range(-300, 301, 20):
		main.append(Vector3(x, 0, _main_z(x)))
	# Cross-street feet must be vertices of the main street to form junctions.
	for x in [-100, 0, 100]:
		main.append(Vector3(x, 0, _main_z(x)))
	main.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.x < b.x)
	var dedup: Array = []
	for p: Vector3 in main:
		if dedup.is_empty() or absf(dedup[-1].x - p.x) > 0.01:
			dedup.append(p)
	_way(dedup, {"highway": "secondary"})
	for x in [-100, 0, 100]:
		var cross: Array = []
		for z in range(-200, 201, 25):
			cross.append(Vector3(x, 0, z))
		cross.append(Vector3(x, 0, _main_z(x)))
		cross.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.z < b.z)
		_way(cross, {"highway": "residential"})
	for z in [-200, 200]:
		var ring: Array = []
		for x in range(-100, 101, 25):
			ring.append(Vector3(x, 0, z))
		_way(ring, {"highway": "tertiary"})
	# Roundabout east of the main street, with exits north and south.
	var c := Vector3(340, 0, _main_z(300.0))
	var ring_pts: Array = []
	for i in range(0, 361, 20):
		var a := deg_to_rad(float(i)) + PI
		ring_pts.append(c + Vector3(cos(a), 0, sin(a)) * 22.0)
	_way(ring_pts, {"highway": "tertiary", "junction": "roundabout"})
	_way([Vector3(300, 0, _main_z(300.0)), ring_pts[0]], {"highway": "secondary"})
	_way([ring_pts[4], c + Vector3(0, 0, -80)], {"highway": "residential"})
	_way([ring_pts[9], ring_pts[9] + Vector3(60, 0, 0)], {"highway": "residential"})
	_way([ring_pts[14], c + Vector3(0, 0, 80)], {"highway": "residential"})
	return _data


## Gives up after a wall-clock limit, so a run that stalls (a world that never
## reports ready, say) ends with a message instead of sitting there silently. A
## script that fails to *compile* never gets this far: it prints a SCRIPT ERROR and
## idles, so stop it with Ctrl-C when you see one.
func _watchdog() -> void:
	await create_timer(300.0, true, false, true).timeout
	push_error("traffic_sim.gd: gave up after 300 s of wall-clock time")
	quit(2)
