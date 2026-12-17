extends SceneTree

## Captures the AI traffic in the real world scene: a chase view of a few cars on
## the road, from behind and from the side, plus a street view of the whole flow.
##
##   godot --path . --resolution 1280x720 -s tools/traffic_shots.gd -- --output-dir /path
##
## Needs a real renderer (not --headless).

var _main: Node
var _cam: Camera3D
var _out := "user://traffic-shots"
var _target: TrafficCar = null


func _initialize() -> void:
	_watchdog()
	var args := OS.get_cmdline_user_args()
	var i := args.find("--output-dir")
	if i >= 0 and i + 1 < args.size():
		_out = args[i + 1]
	DirAccess.make_dir_recursive_absolute(_out)
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	_main.world_ready.connect(_on_ready)


func _on_ready() -> void:
	_run.call_deferred()


func _run() -> void:
	_cam = Camera3D.new()
	_cam.fov = 55.0
	_cam.far = 600.0
	_main.add_child(_cam)
	for t: int in range(240):
		await physics_frame
	var shots := 0
	for attempt: int in range(40):
		var car := _pick()
		if car == null:
			for f: int in range(60):
				await physics_frame
			continue
		_target = car
		_cam.current = true
		await _shoot("chase_%d" % shots, Vector3(0, 2.4, 7.5))
		await _shoot("side_%d" % shots, Vector3(6.5, 1.6, 0.5))
		await _shoot("front_%d" % shots, Vector3(-3.2, 1.4, -6.5))
		shots += 1
		if shots >= 4:
			break
		for f: int in range(90):
			await physics_frame
	print("shots: ", shots)
	quit()


func _pick() -> TrafficCar:
	var best: TrafficCar = null
	var best_score := -INF
	var player: Node3D = _main.car
	for c: TrafficCar in _main.traffic_manager._cars:
		if c.current_way_id() == -1 or c._route == null:
			continue
		var d := c.global_position.distance_to(player.global_position)
		if d < 15.0 or d > 90.0:
			continue
		if c == _target:
			continue
		var score := c.body_length + randf() * 2.0
		if score > best_score:
			best_score = score
			best = c
	return best


func _shoot(name: String, offset: Vector3) -> void:
	var c := _target
	var basis := Basis(Vector3.UP, c._yaw)
	_cam.global_position = c.global_position + basis * offset
	_cam.look_at(c.global_position + Vector3(0, 0.5, 0), Vector3.UP)
	for f: int in range(6):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(_out.path_join(name + ".png"))
	print("saved %s (%s, %.0f m long)" % [name, TrafficVehicleSpec.CATALOGUE[c.spec.kind]["name"], c.body_length])


## Gives up after a wall-clock limit, so a run that stalls (a world that never
## reports ready, say) ends with a message instead of sitting there silently. A
## script that fails to *compile* never gets this far: it prints a SCRIPT ERROR and
## idles, so stop it with Ctrl-C when you see one.
func _watchdog() -> void:
	await create_timer(180.0, true, false, true).timeout
	push_error("traffic_shots.gd: gave up after 180 s of wall-clock time")
	quit(2)
