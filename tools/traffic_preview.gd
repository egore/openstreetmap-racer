extends SceneTree

## Renders a line-up of every AI vehicle kind from a few angles.
##
##   godot --path . -s tools/traffic_preview.gd -- --output-dir /path/to/captures
##
## Needs a real renderer (not --headless).

var _world: Node3D
var _camera: Camera3D


func _initialize() -> void:
	_watchdog()
	_run.call_deferred()


func _run() -> void:
	var output := "user://traffic-preview"
	var args := OS.get_cmdline_user_args()
	var index := args.find("--output-dir")
	if index >= 0 and index + 1 < args.size():
		output = args[index + 1]
	DirAccess.make_dir_recursive_absolute(output)
	root.size = Vector2i(1600, 800)

	_world = Node3D.new()
	root.add_child(_world)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_SKY
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment.sky = Sky.new()
	var sky_material := ProceduralSkyMaterial.new()
	env.environment.sky.sky_material = sky_material
	env.environment.ssao_enabled = true
	env.environment.glow_enabled = true
	_world.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, -38, 0)
	sun.shadow_enabled = true
	_world.add_child(sun)

	var road := MeshInstance3D.new()
	var road_mesh := PlaneMesh.new()
	road_mesh.size = Vector2(400, 400)
	road.mesh = road_mesh
	var road_mat := StandardMaterial3D.new()
	road_mat.albedo_color = Color(0.22, 0.23, 0.25)
	road_mat.roughness = 0.9
	road.material_override = road_mat
	_world.add_child(road)

	_camera = Camera3D.new()
	_camera.fov = 40.0
	_world.add_child(_camera)
	_camera.current = true

	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var kinds: Array = TrafficVehicleSpec.CATALOGUE.keys()
	var rows: Array = [[], []]
	var spacing := [8.0, 13.5]
	for i: int in range(kinds.size()):
		var spec := TrafficVehicleSpec.from_kind(kinds[i], rng)
		spec.variation = 1.0
		var node := _vehicle(spec)
		var row: int = i / 4
		node.position = Vector3((i % 4 - 1.5) * spacing[row], 0, 0)
		_world.add_child(node)
		node.visible = false
		rows[row].append(node)
	_sky_fix(sky_material)

	for shot: Array in [["front34", 215.0], ["rear34", 35.0], ["side", 90.0], ["front", 180.0]]:
		for r: int in range(2):
			for v: Node3D in rows[r]:
				v.rotation_degrees.y = shot[1]
				v.visible = true
			var dist := 27.0 if r == 0 else 44.0
			await _shot(output.path_join("%s_%d.png" % [shot[0], r]), Vector3(0, dist * 0.22, dist), Vector3(0, 0.9, 0))
			for v: Node3D in rows[r]:
				v.visible = false
	quit()


func _sky_fix(m: ProceduralSkyMaterial) -> void:
	m.sky_top_color = Color(0.35, 0.55, 0.85)
	m.sky_horizon_color = Color(0.75, 0.82, 0.9)
	m.ground_horizon_color = Color(0.6, 0.62, 0.6)


## A vehicle assembled the way TrafficCar does, for the preview.
func _vehicle(spec: TrafficVehicleSpec) -> Node3D:
	var root_node := Node3D.new()
	var mi := MeshInstance3D.new()
	mi.mesh = TrafficVehicleMesh.mesh_for(spec.kind)
	mi.set_surface_override_material(TrafficVehicleMesh.SURF_PAINT, TrafficVehicleMesh.make_paint_material(spec.color))
	root_node.add_child(mi)
	return root_node


func _shot(path: String, from: Vector3, to: Vector3) -> void:
	_camera.position = from
	_camera.look_at(to)
	for frame: int in range(10):
		await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	image.save_png(path)
	print("Saved ", path)


## Gives up after a wall-clock limit, so a run that stalls (a world that never
## reports ready, say) ends with a message instead of sitting there silently. A
## script that fails to *compile* never gets this far: it prints a SCRIPT ERROR and
## idles, so stop it with Ctrl-C when you see one.
func _watchdog() -> void:
	await create_timer(120.0, true, false, true).timeout
	push_error("traffic_preview.gd: gave up after 120 s of wall-clock time")
	quit(2)
