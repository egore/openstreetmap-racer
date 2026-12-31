class_name TrafficManager
extends Node3D

## Spawns and manages a population of AI traffic cars around the player.
##
## Design goals (from the feature request):
##   * Cars drive along the OSM roads, flowing from one road onto a connected one
##     at shared junctions (a road *graph*, not isolated segments) so they don't
##     teleport between disjoint ways. A car that reaches the end of its road is
##     continued onto a road attached to that junction, keeping its speed.
##   * They don't need to be globally persistent — just consistently *present*
##     within a radius of the player. Cars are pooled; one that drifts out of
##     range, or hits a genuine dead end, is recycled onto a fresh nearby road.
##   * Cars in view get full physics (solid obstacles the player can hit); cars
##     out of view fall back to cheap kinematic motion to stay performant.
##   * The larger the street, the more cars — width-scaled capacity, decided by
##     TrafficRoadNetwork / TrafficSpawnPolicy.
##   * Cars appear and disappear out of sight: a car is only ever placed where
##     the camera can't see it (outside the view, behind a building, or far off),
##     and only ever recycled while it is out of view.
##   * Cars see each other: every frame the manager tells each car what is the
##     first thing on its path (another car, the player, crossing traffic) so it
##     can queue, give way and never drive through anyone.
##
## Composition: the scene wires `car_path` (the player) so the manager knows the
## center to keep traffic around, and it reads the OSM data from the tile manager
## via `tile_manager_path`. It builds the road network once the data is ready.

## How far from the player, in meters, to keep traffic populated. Roughly matches
## a couple of tile radii so cars exist a little beyond view and stream naturally.
@export var active_radius: float = 260.0
## Cars beyond this (a bit past active_radius, for hysteresis) are recycled onto a
## nearer road so the population follows the player without thrashing.
@export var recycle_radius: float = 275.0
## Hard cap on live AI cars. The single biggest performance lever; the spawn
## policy fills big roads first up to this budget.
@export var max_cars: int = 55
## Seconds between population refreshes (which roads are active, spawn/recycle).
## The per-frame driving still runs every physics frame; only the bookkeeping is
## throttled.
@export var refresh_interval: float = 0.75
## Distance (m) from the camera within which a car is treated as "in view" and
## upgraded to full physics. Slightly generous so cars are solid just before they
## enter the frustum.
@export var detail_distance: float = 90.0
## Extra distance (m) a car must drift past detail_distance before it is demoted
## again, so one hovering on the boundary doesn't flip level of detail every frame.
@export var detail_hysteresis: float = 20.0
## Cars are never placed closer than this (m) to the camera, whatever the view.
@export var spawn_min_distance: float = 30.0
## Beyond this (m) a car may be placed even in the camera's view: fog and depth of
## field hide it, and it keeps the road ahead of a fast player populated.
@export var spawn_far_distance: float = 160.0
## A spot this close (m) to the camera is considered visible even if a building
## stands in the way, since the player could be around the corner in a second.
@export var spawn_occlusion_min_distance: float = 45.0

## Emitted when the player has hit a traffic car: how much speed (m/s) the
## impact took off the player. The game turns this into a crash penalty.
signal player_impact(speed_lost: float)

## The player car (traffic centers on it, and it's excluded from detail checks).
@export var car_path: NodePath
## The tile manager to pull parsed OSM data from.
@export var tile_manager_path: NodePath

## How far the player must move from the last network-build center before the
## drivable graph is rebuilt around the new position. Keeps the graph following
## the player when streaming a country (where the whole map is never resident)
## without rebuilding every frame. Zero-cost on the single-file path too.
##
## Tuned against build_radius (~600 m): a larger threshold means successive
## rebuild regions overlap less, but every overlapping tile is now served from
## the shared parse cache, so a rebuild only pays for the NEW ring of tiles. At
## 200 m the recycle radius (340 m) still comfortably covers the gap travelled
## between rebuilds, so cars never reach an ungraphed edge. Rebuilds also run
## off-thread, so this only controls how often — not whether it stalls a frame.
const _NETWORK_REBUILD_THRESHOLD := 200.0

## Packed scene for a single traffic car (the stub block).
const TRAFFIC_CAR_SCENE := preload("res://scenes/traffic_car.tscn")

# Preloaded so the tracer resolves regardless of global class_name cache order
# (headless test discovery can race class_name registration — same reason the
# tile manager preloads its collaborators).
const FrameTracerScript := preload("res://scripts/frame_tracer.gd")

## Free space (m) required around a spawn spot, nose to tail, so a new car is
## never placed on top of another.
const _SPAWN_CLEARANCE := 12.0
## A car stationary this long (s) is treated as gridlocked and cleared once unseen.
const _GRIDLOCK_SECONDS := 14.0
## How far (m) from either end of a road a car may be placed.
const _SPAWN_JUNCTION_MARGIN := 16.0
## Spawn spots tried per missing car on each refresh before giving up until the
## next one.
const _SPAWN_ATTEMPTS := 14
## Look-ahead (m) used to find what is in a car's way: scales with speed, within these.
const _AWARE_MIN := 30.0
const _AWARE_MAX := 60.0
const _AWARE_STEP := 2.0
## Offsets (m) from a spawn spot also tested against the camera frustum, so a
## car whose body only just pokes into view still counts as visible.
const _VIEW_PROBES: Array[Vector3] = [
	Vector3.ZERO, Vector3(3, 0, 0), Vector3(-3, 0, 0), Vector3(0, 0, 3), Vector3(0, 0, -3)]
## A car starts queueing for a junction when it is this close (m) to its edge.
const _JUNCTION_APPROACH := 60.0
## A player move bigger than this (m) in one physics frame is a teleport.
const _TELEPORT_DISTANCE := 25.0
## How long (physics frames, ~4 s) a car that has waited too long may pull out.
const _PRIORITY_GRANT_FRAMES := 240
## The player car's footprint, for the others to keep clear of (m).
const _PLAYER_HALF_LENGTH := 2.1
const _PLAYER_HALF_WIDTH := 0.95

var _network := TrafficRoadNetwork.new()
var _junctions: TrafficJunctions = TrafficJunctions.new()
var _car: Node3D = null
var _tile_manager: OSMTileManager = null

# ─── Async graph rebuild state ────────────────────────────────────────────────
# Rebuilding the drivable graph (collect_osm_near + TrafficRoadNetwork.build over
# hundreds of roads) is pure data work but far too heavy for the physics thread —
# doing it inline froze the frame every ~120 m travelled. Cars keep driving the
# CURRENT graph until the fresh one is ready, then it's swapped in on the main
# thread.
#
# It runs on a DEDICATED Thread, not WorkerThreadPool. A fresh region's collect
# cold-parses ~64 tile files serially (~870 ms); on the shared pool that one long
# task saturated the workers the engine + tile streaming also use, and the frame
# hitched even though the traffic work itself was off-thread. A private Thread
# never competes with that pool, so the rebuild is truly invisible.
#
#   _rebuild_thread    the running Thread, or null when idle.
#   _rebuild_center    center the in-flight rebuild is building around.
#   _pending_network   result the thread produced, awaiting main-thread swap-in.
#   _rebuild_done      set true by the thread when finished (guarded by mutex).
# `_use_threads` lets headless tests force synchronous rebuilds for determinism.
var _rebuild_thread: Thread = null
var _rebuild_center: Vector3 = Vector3.ZERO
var _pending_network: TrafficRoadNetwork = null
var _rebuild_done: bool = false
var _rebuild_mutex := Mutex.new()
var _use_threads: bool = true
## Live traffic cars (both LODs). Recycled in place rather than freed.
var _cars: Array[TrafficCar] = []
var _refresh_accum: float = 0.0
## Deterministic-ish RNG for speeds and spawn offsets; seeded once so behavior is
## reproducible within a run.
var _rng := RandomNumberGenerator.new()
## Per-car rolling route plan: car instance id -> Array[Continuation] still to
## drive. This is the car's *long-term intention* — a few segments planned ahead
## via TrafficRoadNetwork.plan_route so it commits to a path through junctions
## instead of re-deciding at every corner (which read as aimless wiggling). The
## queue is consumed one continuation per junction and refilled when it empties.
var _routes: Dictionary = {}

## How many segments to plan ahead for each car. Long enough that a car reads as
## "heading somewhere" through a couple of intersections, short enough that
## re-planning is cheap and traffic still spreads out over the network.
const _PLAN_AHEAD := 6

## Narrowest road (m) the player is spawned on when a wider one is in reach; a
## 3 m service alley behind a supermarket is a poor first view of the city.
const _SPAWN_MIN_WIDTH := 4.0

## World position the current road graph was built around, and whether a graph
## has been built at all. Used to decide when to rebuild as the player drives.
var _last_player_pos: Vector3 = Vector3.ZERO
var _have_player_pos: bool = false
var _network_center: Vector3 = Vector3.ZERO
var _network_built: bool = false


func _ready() -> void:
	_rng.randomize()
	# Freeze all traffic bookkeeping (spawning, junction hand-offs) with the scene
	# pause. Main runs PROCESS_MODE_ALWAYS so Escape works; this node must opt back
	# into pausing or it would keep driving traffic while the menu is up.
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_car = get_node_or_null(car_path) as Node3D
	_tile_manager = get_node_or_null(tile_manager_path) as OSMTileManager
	if _tile_manager == null:
		push_warning("TrafficManager: no tile manager wired; traffic disabled")
		return
	# Build the graph around the player as soon as the tile source is ready;
	# otherwise wait for the signal (mirrors how main.gd handles spawn timing).
	# The network is built from the region around the car (not the whole map) so
	# a streamed country works — see _rebuild_network_around.
	if _tile_manager.is_data_ready():
		_on_data_loaded(null)
	else:
		_tile_manager.data_loaded.connect(_on_data_loaded)


## Join an in-flight rebuild thread before this node is torn down. The thread
## body calls back into this instance; freeing the node while it ran would call
## into a freed object. wait_to_finish blocks until the build completes (bounded:
## one region build) and only happens on scene exit. A Thread that was started
## MUST be joined or Godot errors on shutdown.
func _exit_tree() -> void:
	if _rebuild_thread != null:
		_rebuild_thread.wait_to_finish()
		_rebuild_thread = null
	_pending_network = null


func _on_data_loaded(_osm_data: OSMParser.OSMData) -> void:
	# Build the initial graph around wherever the car currently is. If the car
	# isn't wired yet, defer to the first _physics_process, which will build once
	# a center is available. The FIRST build is synchronous so traffic appears
	# promptly; later rebuilds (as the player drives) run off-thread.
	if _car != null:
		_rebuild_network_sync(_car.global_position)
		_refresh_population()


## Radius the drivable graph is built over. Reaches past recycle_radius so
## continuations near the edge still connect and the plan-ahead has room to
## resolve; clamped to a sane floor.
##
## Sized to recycle_radius + one tile: any car within recycle range, plus the
## tile it might flow into before the next rebuild, is graphed — so no car reaches
## an ungraphed edge. This is deliberately TIGHTER than the old
## recycle+active (~600 m) because the collect parses one tile file per grid cell;
## 540 m over 200 m tiles is ~49 cells vs ~64, roughly a third less cold-parse
## work per fresh-region rebuild (the felt-stutter source).
func _build_radius() -> float:
	var ts := _tile_manager.tile_size if _tile_manager != null else 200.0
	return maxf(recycle_radius + ts, 400.0)


## Assemble the region OSM data + build the road graph. PURE DATA (no scene tree,
## no physics) so it is safe to run on a WorkerThreadPool thread. Returns the
## freshly built network; does NOT touch any manager state.
func _build_network_for(center: Vector3) -> TrafficRoadNetwork:
	# Split the two halves so we can see whether the cost is re-collecting the
	# region (tile walk + parse) or building the graph. Both run off-thread, so
	# record_usec (thread-safe) rather than begin/end spans.
	var t0 := Time.get_ticks_usec()
	# yield_every=4: on the rebuild thread, yield the scheduler every 4 cold tile
	# parses so a fresh region's parse burst doesn't monopolize the shared
	# allocator against the main thread. 0 in the sync path (tests) keeps it tight.
	var yield_every := 4 if _use_threads else 0
	var osm_data := _tile_manager.collect_osm_near(center, _build_radius(), yield_every)
	var t1 := Time.get_ticks_usec()
	FrameTracerScript.record_usec("traffic_collect_osm", t1 - t0)
	var net := TrafficRoadNetwork.new()
	net.build(osm_data)
	FrameTracerScript.record_usec("traffic_network_build", Time.get_ticks_usec() - t1)
	return net


## Swap a freshly built graph in as the live network (MAIN THREAD). Cars whose
## segment vanished from the rebuilt graph (roads just outside the new region)
## are unrouted; they keep driving their cached polyline this frame and
## _refresh_population recycles them onto a live road next tick.
func _adopt_network(net: TrafficRoadNetwork, center: Vector3) -> void:
	# The swap-in + car rerouting runs on the main thread; trace it in case the
	# reroute loop over many cars ever becomes a spike itself.
	var _trace := FrameTracerScript.scope("traffic_adopt_network")
	_network = net
	_network_center = center
	_network_built = true
	for c: TrafficCar in _cars:
		var wid := c.current_way_id()
		if wid != -1 and _network.find_road(wid) == null:
			_routes.erase(c.get_instance_id())


## Build + adopt the graph synchronously on the calling (main) thread. Used for
## the very first build, where there is no existing graph to drive on while a
## worker task runs, and in the headless/test path (_use_threads = false).
func _rebuild_network_sync(center: Vector3) -> void:
	_adopt_network(_build_network_for(center), center)


## Kick off an off-thread rebuild around `center` if one isn't already running.
## Cars keep driving the current graph until the thread finishes and its result
## is adopted in _physics_process. Falls back to a synchronous rebuild when
## threads are disabled (tests).
func _request_rebuild(center: Vector3) -> void:
	if _rebuild_thread != null:
		return  # a rebuild is already in flight; it'll re-center soon enough
	if not _use_threads:
		_rebuild_network_sync(center)
		_refresh_population()
		return
	_rebuild_center = center
	_rebuild_mutex.lock()
	_rebuild_done = false
	_rebuild_mutex.unlock()
	_rebuild_thread = Thread.new()
	# A dedicated Thread (not WorkerThreadPool) so a fresh region's ~870 ms
	# cold-parse never competes with the pool the engine + tile streaming use.
	_rebuild_thread.start(_rebuild_thread_body)


## Dedicated-thread body: build the graph for _rebuild_center and publish it.
## Touches only pure-data collect/build paths (thread-safe: collect_osm_near uses
## the mutex-guarded parse_tile cache). Sets _rebuild_done under the mutex so the
## main thread can observe completion without a data race.
func _rebuild_thread_body() -> void:
	var t0 := Time.get_ticks_usec()
	var net := _build_network_for(_rebuild_center)
	FrameTracerScript.record_usec("traffic_rebuild_task", Time.get_ticks_usec() - t0)
	_rebuild_mutex.lock()
	_pending_network = net
	_rebuild_done = true
	_rebuild_mutex.unlock()


## Main thread: adopt a finished rebuild, if any. Non-blocking — while the thread
## is still working, _rebuild_done is false and we return immediately. Once done,
## join the thread (near-instant, it has already finished) and swap in the graph.
func _collect_finished_rebuild() -> void:
	if _rebuild_thread == null:
		return
	_rebuild_mutex.lock()
	var done := _rebuild_done
	_rebuild_mutex.unlock()
	if not done:
		return
	_rebuild_thread.wait_to_finish()  # join; returns at once since it's finished
	_rebuild_thread = null
	if _pending_network != null:
		_adopt_network(_pending_network, _rebuild_center)
		_pending_network = null
		_refresh_population()


func _physics_process(delta: float) -> void:
	if _car == null:
		return

	# The player appearing somewhere new (a recovery, a restarted run) must not land
	# on a car: clear the road around wherever they have been put down.
	if _have_player_pos and _car.global_position.distance_to(_last_player_pos) > _TELEPORT_DISTANCE:
		make_room_at(_car.global_position)
	_last_player_pos = _car.global_position
	_have_player_pos = true

	# Adopt any off-thread rebuild that finished since last frame.
	_collect_finished_rebuild()

	# Keep the drivable graph centered on the player: rebuild the region graph
	# whenever the player has moved far enough. On a small single-file map the
	# build radius covers the whole area so this is effectively the classic
	# once-built graph; on a streamed country it follows the player. The first
	# build is synchronous (no graph to drive on yet); later rebuilds run on a
	# worker thread so the physics frame never stalls on collect + build.
	if _tile_manager != null and _tile_manager.is_data_ready():
		if not _network_built:
			# First build: synchronous, so cars exist as soon as data is ready.
			_rebuild_network_sync(_car.global_position)
			_refresh_population()
		elif _car.global_position.distance_to(_network_center) > _NETWORK_REBUILD_THRESHOLD:
			# Subsequent rebuilds: off-thread, driving the old graph meanwhile.
			_request_rebuild(_car.global_position)

	if _network.road_count() == 0:
		return
	# Flow every car that reached the end of its road onto a connected road *this*
	# frame, so it rolls through the junction with no visible pause or teleport.
	_advance_finished_cars()
	# Tell every car whether it may enter the junction ahead, and what is in its
	# way, before it moves this frame.
	_update_junctions()
	_update_awareness()
	# Cheap every-frame work: update each car's LOD based on distance to the
	# camera. The heavier "which roads / spawn / recycle" pass is throttled.
	_update_car_lod()

	_refresh_accum += delta
	if _refresh_accum >= refresh_interval:
		_refresh_accum = 0.0
		_refresh_population()


## Top up the roads near the player toward their desired car count. This only
## *adds* cars to under-populated roads, and only at spots the player cannot see;
## it never touches a car that is driving a route, nor one that is in view, which
## is what keeps traffic from popping in and out in front of the camera.
func _refresh_population() -> void:
	if _car == null:
		return
	# Trace the population refresh: it may instance new TrafficCar scenes
	# (add_child) which is main-thread work and a possible stutter source.
	var _trace := FrameTracerScript.scope("traffic_refresh_population")
	var center := _car.global_position
	var plans := TrafficSpawnPolicy.select_active_roads(
		_network.get_roads(), center, active_radius, max_cars)

	var free_cars: Array[TrafficCar] = []
	for c: TrafficCar in _cars:
		if _is_recyclable(c, center):
			free_cars.append(c)

	for plan: TrafficSpawnPolicy.RoadPlan in plans:
		var have := _count_cars_on_road(plan.road)
		var need := plan.desired_cars - have
		while need > 0:
			var spot := _find_spawn_spot(plan.road, center)
			if spot.is_empty():
				break
			var car := _take_free_car(free_cars)
			if car == null:
				if _cars.size() >= max_cars:
					return  # budget exhausted
				car = _spawn_car()
			_assign_to_road(car, plan.road, spot["distance"], spot["reversed"], false, spot["lane"])
			need -= 1


## A car may be taken off its route and reused only when nobody can see it: never
## in view, whatever else is true of it.
func _is_recyclable(c: TrafficCar, center: Vector3) -> bool:
	if _in_view(c.global_position, false):
		return false
	if c.current_way_id() == -1 or c.dead_end or c.stuck_time > _GRIDLOCK_SECONDS:
		return true
	if _out_of_range(c.global_position, center, recycle_radius):
		return true
	return c.is_wrecked() and c.crash_age() > 8.0


## Pick where to put a new car on `road`: a random lane position that is within
## range, clear of other cars and the player, and out of the camera's sight.
## Returns {distance, reversed, lane}, or {} when nothing suitable was found (the next
## refresh tries again).
func _find_spawn_spot(road: TrafficRoadNetwork.Road, center: Vector3) -> Dictionary:
	var length := TrafficLane.xz_length(road.points)
	# Keep clear of both ends: a car dropped inside a junction would be in the way
	# of whoever the junction has admitted.
	var margin := _SPAWN_JUNCTION_MARGIN
	if length < margin * 2.0 + 4.0:
		return {}
	# Try several spots and take the one nearest the player that is out of sight,
	# so traffic fills the space around the player rather than only the far edge.
	var best := {}
	var best_dist := INF
	for _i: int in range(_SPAWN_ATTEMPTS):
		var reversed := not road.one_way and _rng.randf() < 0.5
		var pts := _reverse_points(road.points) if reversed else road.points
		var dist := _rng.randf_range(margin, length - margin)
		var lane := TrafficRoadNetwork.pick_lane(road, reversed, _rng.randf())
		var pos := TrafficLane.point_on_lane(pts, dist, _lane_offset_for(road, reversed, lane))
		if _out_of_range(pos, center, active_radius):
			continue
		var d := Vector2(pos.x - center.x, pos.z - center.z).length()
		if d >= best_dist:
			continue
		if not _spot_is_free(pos, center):
			continue
		if not _is_hidden_spawn(pos):
			continue
		best = {"distance": dist, "reversed": reversed, "lane": lane}
		best_dist = d
	return best


func _spot_is_free(pos: Vector3, player_pos: Vector3) -> bool:
	if Vector2(pos.x - player_pos.x, pos.z - player_pos.z).length() < _SPAWN_CLEARANCE * 2.0:
		return false
	for c: TrafficCar in _cars:
		if c.current_way_id() == -1:
			continue
		var clear := _SPAWN_CLEARANCE + c.body_length * 0.5
		if Vector2(pos.x - c.global_position.x, pos.z - c.global_position.z).length() < clear:
			return false
	return true


## Can the player see `pos`? True when it is inside the camera's view (with a
## margin for the body's size). Cars never get placed in view; a car is never
## removed from view.
##
## Beyond spawn_far_distance fog and depth of field make a pop-in unnoticeable, so
## far spots count as hidden - without that, a fast player would have no traffic
## ahead. With `occlusion`, a spot behind a building (and not too near) also
## counts as hidden, which is what lets traffic appear round corners.
func _in_view(pos: Vector3, occlusion: bool) -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var cam_pos := cam.global_position
	var flat := Vector2(pos.x - cam_pos.x, pos.z - cam_pos.z).length()
	if flat >= spawn_far_distance:
		return false
	if flat < spawn_min_distance:
		return true
	var p := pos + Vector3.UP
	var seen := false
	for probe: Vector3 in _VIEW_PROBES:
		if cam.is_position_in_frustum(p + probe):
			seen = true
			break
	if not seen:
		return false
	if occlusion and flat >= spawn_occlusion_min_distance and _is_occluded(cam, p):
		return false
	return true


func _is_hidden_spawn(pos: Vector3) -> bool:
	return not _in_view(pos, true)


## Is something solid (a building, the terrain) between the camera and `p`?
func _is_occluded(cam: Camera3D, p: Vector3) -> bool:
	var space := cam.get_world_3d().direct_space_state
	if space == null:
		return false
	var query := PhysicsRayQueryParameters3D.create(cam.global_position, p)
	var hit := space.intersect_ray(query)
	return not hit.is_empty() and hit["collider"] is StaticBody3D


## Continue any car that reached the end of its current road onto a connected
## road at that junction, so it drives *through* the junction seamlessly instead
## of teleporting. A car at a true dead end just waits there (it has a wall in
## front of it) until nobody is looking, when it is recycled.
func _advance_finished_cars() -> void:
	var center := _car.global_position
	for c: TrafficCar in _cars:
		if c.current_way_id() == -1 or c.dead_end or not c.is_finished():
			continue
		# Far away and out of sight, it's cheaper to recycle than to keep flowing.
		if _out_of_range(c.global_position, center, recycle_radius) and not _in_view(c.global_position, false):
			_unroute(c)
			continue
		if not _continue_car(c):
			c.dead_end = true
			_routes.erase(c.get_instance_id())


func _unroute(c: TrafficCar) -> void:
	c.set_route(PackedVector3Array(), 0.0, -1)
	_routes.erase(c.get_instance_id())


## Roll a finished car onto a road connected at its exit junction. Returns false
## when there's no legal continuation (dead end / one-way trap). The car keeps
## its speed, momentum and position across the seam (continue_route, no teleport)
## and any overshoot carries into the new road so there's no stutter.
func _continue_car(car: TrafficCar) -> bool:
	var road := _network.find_road(car.current_way_id())
	if road == null:
		return false
	# The car exits at the far end of its *travel* direction: for a forward
	# traversal that's the road's end_node, for a reversed one it's the start_node.
	# Follow the car's planned route (its long-term intention). Pull the next
	# planned continuation; if the plan is empty or stale, re-plan from here.
	var cont := _next_planned_continuation(car, road)
	if cont == null:
		return false
	var path := _reverse_points(cont.road.points) if cont.reversed else cont.road.points
	var lane_start := TrafficRoadNetwork.junction_lane_offset(road, not car.is_reversed(), cont, car.lane)
	car.continue_route(path, car.overshoot(), cont.road.segment_id, cont.reversed, _lane_offset_for(cont.road, cont.reversed, car.lane), lane_start)
	car.cruise_speed = _cruise_for(cont.road, car)
	car.on_roundabout = cont.road.roundabout
	_set_successor(car, cont.road, cont.reversed)
	return true


## Give the car sight of the road after its current one, so it can round the
## junction and brake for the corner before it arrives.
func _set_successor(car: TrafficCar, road: TrafficRoadNetwork.Road, reversed: bool) -> void:
	var key := car.get_instance_id()
	var plan: Array = _routes.get(key, [])
	if plan.is_empty():
		plan = _network.plan_route(road, reversed, _PLAN_AHEAD, _rng)
		_routes[key] = plan
	if plan.is_empty():
		car.set_next_route(PackedVector3Array())
		return
	var head: TrafficRoadNetwork.Continuation = plan[0]
	var pts := _reverse_points(head.road.points) if head.reversed else head.road.points
	var node := road.start_node if reversed else road.end_node
	var junction_offset := TrafficRoadNetwork.junction_lane_offset(road, not reversed, head, car.lane)
	var next_end := NAN
	if plan.size() > 1:
		next_end = TrafficRoadNetwork.junction_lane_offset(head.road, not head.reversed, plan[1], car.lane)
	car.set_next_route(pts, _lane_offset_for(head.road, head.reversed, car.lane), node, junction_offset, next_end)


static func _cruise_for(road: TrafficRoadNetwork.Road, car: TrafficCar) -> float:
	var factor := car.spec.speed_factor if car.spec != null else 1.0
	return road.speed_limit * factor


## Return the next continuation from the car's planned route, refilling the plan
## when it runs out. Guards against a stale plan (whose head no longer starts at
## the junction the car actually reached, e.g. after a recycle) by re-planning.
## Null means a genuine dead end.
func _next_planned_continuation(car: TrafficCar, road: TrafficRoadNetwork.Road) -> TrafficRoadNetwork.Continuation:
	var key := car.get_instance_id()
	var plan: Array = _routes.get(key, [])
	# The next hop must start at the junction the car is exiting; if the queued
	# head doesn't connect to `road`, the plan is stale — drop it and re-plan.
	if not plan.is_empty():
		var head: TrafficRoadNetwork.Continuation = plan[0]
		if not _connects(road, car.is_reversed(), head):
			plan = []
	if plan.is_empty():
		plan = _network.plan_route(road, car.is_reversed(), _PLAN_AHEAD, _rng)
	if plan.is_empty():
		_routes.erase(key)
		return null
	var cont: TrafficRoadNetwork.Continuation = plan.pop_front()
	_routes[key] = plan
	return cont


## True when `cont` is a legal next hop out of `road` given the travel direction:
## the junction `road` exits at must be the entering endpoint of `cont.road`.
static func _connects(road: TrafficRoadNetwork.Road, reversed: bool, cont: TrafficRoadNetwork.Continuation) -> bool:
	var junction: int = road.start_node if reversed else road.end_node
	var enter: int = cont.road.end_node if cont.reversed else cont.road.start_node
	return junction == enter


## Place a car on a road: pick it a vehicle that fits, orient the polyline for the
## travel direction, give it the road's cruise speed, and record the way id +
## direction so it can be counted and continued later. start_distance seeds
## progress (0 at the entering junction).
##
## This is only ever a *fresh* placement (spawn or recycle) — cars flowing across
## a junction go through continue_route(), not here. With `choose_direction` a
## two-way road gets a direction coin-flip, which is what makes both lanes carry
## traffic; the spawner decides the direction itself (it needs it to test the
## spot) and passes choose_direction = false.
func _assign_to_road(car: TrafficCar, road: TrafficRoadNetwork.Road, start_distance: float, reversed: bool = false, choose_direction: bool = true, lane: int = -1) -> void:
	if choose_direction and not reversed and not road.one_way:
		reversed = _rng.randf() < 0.5
	var path := _reverse_points(road.points) if reversed else road.points
	car.lane = lane if lane >= 0 else TrafficRoadNetwork.pick_lane(road, reversed, _rng.randf())
	car.apply_spec(TrafficVehicleSpec.random(_rng, road.width))
	car.cruise_speed = _cruise_for(road, car)
	car.set_route(path, start_distance, road.segment_id, reversed, _lane_offset_for(road, reversed, car.lane))
	car.on_roundabout = road.roundabout
	# Seed a fresh long-term plan from this road/direction so the car has an
	# intention the moment it's placed (rather than deciding only when it reaches
	# the first junction).
	_routes[car.get_instance_id()] = _network.plan_route(road, reversed, _PLAN_AHEAD, _rng)
	_set_successor(car, road, reversed)


## Take every car off the road within `radius` metres of `pos`. Called when the
## player is put down somewhere (the start, a recovery): traffic placed before the
## player arrived, with nobody looking, must not be sitting where they land.
func make_room_at(pos: Vector3, radius: float = 35.0) -> void:
	for c: TrafficCar in _cars:
		if c.current_way_id() == -1:
			continue
		var d := Vector2(c.global_position.x - pos.x, c.global_position.z - pos.z).length()
		if d < radius + c.body_length * 0.5:
			_unroute(c)


## Where the player should start near `pos`: in the right-hand lane of the
## nearest proper street (alleys and service roads only as a fallback), facing
## along it. Returns {position, forward}, or {} until a road graph exists.
func spawn_pose_near(pos: Vector3) -> Dictionary:
	var hit := _network.nearest_point(pos, _SPAWN_MIN_WIDTH)
	if hit.is_empty():
		hit = _network.nearest_point(pos)
	if hit.is_empty():
		return {}
	var forward: Vector3 = hit["direction"]
	var right := forward.cross(Vector3.UP)
	return {
		"position": (hit["position"] as Vector3) + right * _lane_offset_for(hit["road"]),
		"forward": forward,
	}


## The current road graph around the player. Replaced (not mutated) when it is
## rebuilt, so a caller holding it keeps a consistent snapshot.
func road_network() -> TrafficRoadNetwork:
	return _network


## The road a car at `pos` heading along `heading` is driving on, or null when
## off-road or before the road graph exists.
func road_under(pos: Vector3, heading: Vector3) -> TrafficRoadNetwork.Road:
	return _network.road_under(pos, heading)


## How far right of the centreline a car in this lane of the road should drive, in
## meters.
func _lane_offset_for(road: TrafficRoadNetwork.Road, reversed: bool = false, lane: int = 0) -> float:
	return TrafficRoadNetwork.lane_offset(road, lane, reversed)


## Instance a new pooled traffic car and track it.
func _spawn_car() -> TrafficCar:
	var car: TrafficCar = TRAFFIC_CAR_SCENE.instantiate()
	car.ground_sampler = _terrain_height
	car.deck_sampler = _deck_height
	add_child(car)
	_cars.append(car)
	car.impacted.connect(_on_car_impacted.bind(car))
	return car


## Height of the terrain mesh the cars drive on at a world (x, z); NAN where the
## world is flat or not loaded, so the car falls back to its own route.
func _terrain_height(x: float, z: float) -> float:
	var provider := _tile_manager.get_height_provider() if _tile_manager != null else null
	if provider == null or not provider.is_ready():
		return NAN
	return provider.sample_mesh_height(x, z)


## Height of the bridge deck or approach ramp at (x, z) that a route at `route_y`
## there is on; NAN when it is on none.
func _deck_height(x: float, z: float, route_y: float) -> float:
	return _network.deck_height_at(x, z, route_y)


## A traffic car was hit. If the player is what hit it, tell the game how hard:
## by conservation of momentum the player lost the car's velocity change scaled by
## the two masses.
func _on_car_impacted(velocity_change: float, car: TrafficCar) -> void:
	if _car == null:
		return
	var reach := car.body_length * 0.5 + 3.5
	if car.global_position.distance_to(_car.global_position) > reach:
		return
	var player_mass := 1200.0
	if _car is RigidBody3D:
		player_mass = (_car as RigidBody3D).mass
		if (_car as RigidBody3D).linear_velocity.length() < 2.0:
			return
	player_impact.emit(velocity_change * car.mass / player_mass)


## Pull a reusable car off the free list, or null if none are free.
func _take_free_car(free_cars: Array[TrafficCar]) -> TrafficCar:
	while free_cars.size() > 0:
		var c: TrafficCar = free_cars.pop_back()
		if is_instance_valid(c):
			return c
	return null


## Upgrade cars near the camera to full physics, and demote distant ones to the
## cheap kinematic mover. Uses the active camera so the LOD tracks what's on
## screen, not just proximity to the player body. A car between the two radii
## keeps its mode, so one hovering on the boundary doesn't flip every frame.
func _update_car_lod() -> void:
	var cam := get_viewport().get_camera_3d()
	var ref_pos := cam.global_position if cam != null else _car.global_position
	var near2 := detail_distance * detail_distance
	var far2 := (detail_distance + detail_hysteresis) * (detail_distance + detail_hysteresis)
	for c: TrafficCar in _cars:
		if c.current_way_id() == -1:
			continue
		var dx := c.global_position.x - ref_pos.x
		var dz := c.global_position.z - ref_pos.z
		var d2 := dx * dx + dz * dz
		if d2 <= near2:
			c.set_detailed(true)
		elif d2 > far2:
			c.set_detailed(false)


## Keep the junction queues up to date and tell each car whether it may enter the
## junction ahead.
func _update_junctions() -> void:
	var frame := Engine.get_physics_frames()
	for c: TrafficCar in _cars:
		var id := c.get_instance_id()
		if c.current_way_id() == -1 or not c.has_junction() or c.is_crashed():
			_junctions.release(id)
			c.junction_granted = true
			continue
		# Only cars actually approaching a junction queue for it, so the queue
		# order is the order they arrive in rather than the order they joined the
		# road in.
		if c.holding_node() == 0 and c.junction_distance() > _JUNCTION_APPROACH:
			_junctions.release(id)
			c.junction_granted = true
			continue
		if c.holding_node() != 0 and _junctions.request_of(id) != null:
			_junctions.request_of(id).inside = true
			c.junction_granted = true
			continue
		var r: TrafficJunctions.Request = _junctions.request(id, c.junction_node(), c.entry_key(), c.junction_entry_dir(), c.junction_turn(), frame)
		r.inside = c.in_junction()
	_junctions.update(frame)
	for c: TrafficCar in _cars:
		var r: TrafficJunctions.Request = _junctions.request_of(c.get_instance_id())
		if r != null:
			c.junction_granted = r.granted


## Work out, for every routed car, the first thing in its way and hand it over.
## Cars near the player are evaluated every physics frame; distant ones, which
## move slowly relative to how often they need to react, every third.
func _update_awareness() -> void:
	var _trace := FrameTracerScript.scope("traffic_awareness")
	var frame := Engine.get_physics_frames()
	var bodies: Array[TrafficAvoidance.Body] = []
	var routed: Array[TrafficCar] = []
	for c: TrafficCar in _cars:
		if c.current_way_id() == -1:
			continue
		var v := c.current_speed()
		var horizon := clampf(v * 3.0 + v * v / (2.0 * TrafficDriving.COMFORT_BRAKE), _AWARE_MIN, _AWARE_MAX)
		bodies.append(c.avoidance_body(horizon, _AWARE_STEP))
		routed.append(c)
	bodies.append(_player_body())
	for i: int in range(routed.size()):
		var c := routed[i]
		if not c.is_detailed() and (frame + i) % 3 != 0:
			continue
		# A car that has been stuck giving way for a while goes anyway; the wait
		# is staggered per car so a four-way standoff doesn't release in unison.
		var patience := 3.0 + float(c.get_instance_id() % 7) * 0.6
		if c.yield_wait > patience:
			c.priority_until = frame + _PRIORITY_GRANT_FRAMES
			c.yield_wait = 0.0
		var found := TrafficAvoidance.find_constraint(bodies[i], bodies, frame < c.priority_until)
		c.set_constraint(found.gap, found.lead_speed, found.yielding, found.blocker_id)


func _player_body() -> TrafficAvoidance.Body:
	var b := TrafficAvoidance.Body.new()
	b.id = _car.get_instance_id()
	b.pos = _car.global_position
	var forward := -_car.global_transform.basis.z
	forward.y = 0.0
	forward = forward.normalized() if forward.length_squared() > 0.0001 else Vector3(0, 0, -1)
	var vel := Vector3.ZERO
	if _car is RigidBody3D:
		vel = (_car as RigidBody3D).linear_velocity
	vel.y = 0.0
	if vel.length() > 1.5:
		forward = vel.normalized()
	b.forward = forward
	b.speed = vel.length()
	b.half_length = _PLAYER_HALF_LENGTH
	b.half_width = _PLAYER_HALF_WIDTH
	b.path_step = _AWARE_STEP
	b.path = PackedVector3Array([b.pos, b.pos + forward * (b.speed * 4.0 + 4.0)])
	return b


## Switch the traffic's headlamps for day or night.
func set_night(night: bool) -> void:
	TrafficVehicleMesh.set_night(night)


## How many live cars are currently routed on the given road, matched by the
## unique segment id (a stable identity — the old length-based signature collided
## between same-length and reversed roads, which made the manager repeatedly "top
## up" roads it thought were empty and teleport cars around). Note the OSM way id
## is *not* unique now that ways split into per-junction segments, so we match on
## segment_id.
func _count_cars_on_road(road: TrafficRoadNetwork.Road) -> int:
	var count := 0
	for c: TrafficCar in _cars:
		if c.current_way_id() == road.segment_id:
			count += 1
	return count


## The pooled cars. A car's index is stable for as long as it lives, which is
## what a replay records it under.
func cars() -> Array[TrafficCar]:
	return _cars


## Take all traffic out of the game, or put it back: hidden, undetailed and not
## processing. A replay draws the recorded traffic itself, so the live cars must
## neither be seen nor go on driving (and hitting things) behind it. Cars come
## back where they were, and the level of detail picks them up again.
func set_suspended(suspended: bool) -> void:
	process_mode = Node.PROCESS_MODE_DISABLED if suspended else Node.PROCESS_MODE_PAUSABLE
	visible = not suspended
	for c: TrafficCar in _cars:
		if suspended:
			c.set_detailed(false)
		c.process_mode = Node.PROCESS_MODE_DISABLED if suspended else Node.PROCESS_MODE_PAUSABLE


## Number of live traffic cars (for the HUD / debugging / tests).
func car_count() -> int:
	return _cars.size()


## Number of cars currently in full-physics (in-view) mode.
func detailed_car_count() -> int:
	var n := 0
	for c: TrafficCar in _cars:
		if c.is_detailed():
			n += 1
	return n


# --- Internals -------------------------------------------------------------

static func _out_of_range(pos: Vector3, center: Vector3, radius: float) -> bool:
	var dx := pos.x - center.x
	var dz := pos.z - center.z
	return dx * dx + dz * dz > radius * radius


static func _reverse_points(points: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(points.size())
	var n := points.size()
	for i: int in range(n):
		out[i] = points[n - 1 - i]
	return out
