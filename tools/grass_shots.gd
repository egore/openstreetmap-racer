extends SceneTree

## Captures the ground cover around the spawn point: the normal chase view, a
## low view across the road edge and a close look at a verge, so the grass can be
## judged from an image (and checked for blades poking through the tarmac).
##
##   godot --path . --resolution 1280x720 -s tools/grass_shots.gd -- --output-dir /path
##
## Needs a real renderer (not --headless).

const GrassFieldScript := preload("res://scripts/grass_field.gd")

var _main: Node
var _cam: Camera3D
var _out := "user://grass-shots"


func _initialize() -> void:
	_watchdog()
	var args := OS.get_cmdline_user_args()
	var i := args.find("--output-dir")
	if i >= 0 and i + 1 < args.size():
		_out = args[i + 1]
	DirAccess.make_dir_recursive_absolute(_out)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	_main.world_ready.connect(_on_ready)


func _on_ready() -> void:
	_run.call_deferred()


func _run() -> void:
	for f: int in range(120):
		await physics_frame
	await _save("chase")

	var car: Node3D = _main.car
	var fwd := -car.global_basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var side := fwd.cross(Vector3.UP).normalized()
	_cam = Camera3D.new()
	_cam.fov = 60.0
	_cam.far = 1000.0
	_main.add_child(_cam)
	_cam.current = true

	var p := car.global_position
	await _shoot("verge_low", p + side * 7.0 + Vector3(0, 1.0, 0) - fwd * 4.0,
		p + fwd * 12.0 + Vector3(0, 0.2, 0))
	await _shoot("road_edge", p + side * 2.0 + Vector3(0, 1.6, 0) - fwd * 6.0,
		p + side * 5.0 + fwd * 8.0)
	await _shoot("overview", p + Vector3(0, 18.0, 0) - fwd * 22.0, p + fwd * 20.0)
	# A/B the frame time from the chase camera with the grass on and off, twice
	# each, so a one-off hitch can't masquerade as the cost of the grass.
	_cam.current = false
	var grass: GrassFieldScript = _main.get_node_or_null("GrassField")
	for round_i: int in range(2):
		for on: bool in [true, false]:
			if grass != null:
				grass.set_enabled(on)
			print("grass %s: %.2f ms/frame" % ["on " if on else "off", await _time_frames(180)])
	quit()


func _time_frames(count: int) -> float:
	for f: int in range(30):
		await process_frame
	var t0 := Time.get_ticks_usec()
	for f: int in range(count):
		await process_frame
	return float(Time.get_ticks_usec() - t0) / 1000.0 / count


func _shoot(shot: String, from: Vector3, at: Vector3) -> void:
	_cam.global_position = from
	_cam.look_at(at, Vector3.UP)
	for f: int in range(20):
		await process_frame
	await _save(shot)


func _save(shot: String) -> void:
	await RenderingServer.frame_post_draw
	var path := _out.path_join(shot + ".png")
	root.get_texture().get_image().save_png(path)
	print("saved ", path)


## Gives up after a wall-clock limit, so a run that stalls (a world that never
## reports ready, say) ends with a message instead of sitting there silently.
func _watchdog() -> void:
	await create_timer(180.0, true, false, true).timeout
	push_error("grass_shots.gd: gave up after 180 s of wall-clock time")
	quit(2)
