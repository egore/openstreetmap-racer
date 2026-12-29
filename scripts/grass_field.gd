class_name GrassField
extends Node3D

## Grass blades on every green patch of ground around the camera.
##
## Two instanced LODs (a dense near field and a sparser, coarser far field) are
## laid out entirely on the GPU by scripts/shaders/grass.gdshader; this node
## only keeps the shader's inputs current:
##
##  • A ground mask — a top-down, unshaded render of the static map around the
##    camera. Tile geometry is tagged onto MASK_LAYER (mark_ground), and the mask
##    camera sees nothing else, so cars, particles and markers never leave
##    grass-free (or grassy) stamps in it. The shader grows clumps only where
##    this mask is green, which is what keeps blades off roads, pavements,
##    car parks, water and building footprints without any of those builders
##    knowing about grass.
##  • A height grid — the terrain mesh's vertex heights around the camera, so
##    clumps sit exactly on the triangulated ground.
##
## Both are re-centred in MASK_SNAP steps as the camera travels, and the mask is
## re-rendered every mask_refresh_interval seconds to pick up streamed tiles.

const GrassShader: Shader = preload("res://scripts/shaders/grass.gdshader")

## Render layer (bit 19) carrying static map geometry for the mask camera.
const MASK_LAYER := 1 << 18
## Render layer (bit 20) the grass itself lives on; kept out of the mask so a
## blade leaning over a kerb can't turn the kerb green on the next refresh.
const GRASS_LAYER := 1 << 19

## World extent (metres) and resolution of the mask. 128 m / 1024 px = 12.5 cm
## per texel, fine enough to resolve a kerb line.
const MASK_SIZE := 128.0
const MASK_RESOLUTION := 1024
## Mask/height re-centring step. A whole number of mask texels, so the map
## rasterises identically after every move and the verges don't shimmer.
const MASK_SNAP := 8.0
## How high above the camera the mask camera looks down from.
const MASK_CAMERA_HEIGHT := 400.0

## Blades per clump. The far field is seen small and at a glancing angle, where
## fewer, wider blades read the same and cost far less.
const NEAR_BLADES_PER_CLUMP := 7
const FAR_BLADES_PER_CLUMP := 4

@export var tile_manager_path: NodePath
@export var enabled := true
@export var mask_refresh_interval := 1.0

@export_group("Near field")
@export var near_radius := 22.0
@export var near_spacing := 0.26

@export_group("Far field")
## Must stay below MASK_SIZE / 2 minus the worst re-centring offset.
@export var far_radius := 54.0
@export var far_spacing := 0.6

var _tile_manager: OSMTileManager = null
var _near: MultiMeshInstance3D = null
var _far: MultiMeshInstance3D = null
var _near_material: ShaderMaterial = null
var _far_material: ShaderMaterial = null

var _mask_viewport: SubViewport = null
var _mask_camera: Camera3D = null
var _mask_center := Vector2(INF, INF)
var _refresh_timer := 0.0

var _height_image: Image = null
var _height_texture: ImageTexture = null
var _height_n := 0


## Put every geometry node under `node` on MASK_LAYER (on top of the layers it
## already has, so normal cameras still see it). Called by the tile manager for
## each ground mesh and map feature it adds; labels are skipped because they
## billboard towards whichever camera draws them, the mask camera included.
static func mark_ground(node: Node) -> void:
	if node is GeometryInstance3D and not node is Label3D:
		var gi := node as GeometryInstance3D
		gi.layers = gi.layers | MASK_LAYER
	for child: Node in node.get_children():
		mark_ground(child)


func _ready() -> void:
	_tile_manager = get_node_or_null(tile_manager_path) as OSMTileManager
	_build_mask_viewport()

	_height_image = Image.create_empty(2, 2, false, Image.FORMAT_RF)
	_height_texture = ImageTexture.create_from_image(_height_image)
	_height_n = 2

	_near_material = _make_material(near_spacing, near_radius, 0.0, 1.0, 1.0)
	# Far clumps are sparser, so their blades are wider and a little taller to
	# keep the same coverage where the near field hands over.
	_far_material = _make_material(far_spacing, far_radius, near_radius, 1.1, 2.2)
	_near = _make_field("NearGrass", build_clump_mesh(NEAR_BLADES_PER_CLUMP),
		near_spacing, near_radius, _near_material)
	_far = _make_field("FarGrass", build_clump_mesh(FAR_BLADES_PER_CLUMP),
		far_spacing, far_radius, _far_material)
	set_enabled(enabled)


func set_enabled(on: bool) -> void:
	enabled = on
	# Nothing is tracked while off, so start over from a fresh mask and heights.
	_mask_center = Vector2(INF, INF)
	if _near != null:
		_near.visible = on
		_far.visible = on


func _process(delta: float) -> void:
	if not enabled:
		return
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var pos := camera.global_position

	for mat: ShaderMaterial in [_near_material, _far_material]:
		mat.set_shader_parameter("field_center", pos)
	# The instances are placed in the shader, so the engine can't know where
	# they are; give each field a box around the camera for frustum culling.
	for field: MultiMeshInstance3D in [_near, _far]:
		var r: float = far_radius if field == _far else near_radius
		field.custom_aabb = AABB(Vector3(pos.x - r, pos.y - 500.0, pos.z - r),
			Vector3(r * 2.0, 1000.0, r * 2.0))

	var snapped_center := Vector2(snappedf(pos.x, MASK_SNAP), snappedf(pos.z, MASK_SNAP))
	_refresh_timer -= delta
	if snapped_center != _mask_center:
		_mask_center = snapped_center
		_rebuild_heights()
		_render_mask(pos.y)
	elif _refresh_timer <= 0.0:
		_render_mask(pos.y)


## One grass clump: `blades` tapered, gently curved blades fanned around the
## origin, ~0.3 m tall. UV.y runs 0 at the root to 1 at the tip; the shader uses
## it for the colour ramp and to keep roots planted while tips sway.
static func build_clump_mesh(blades: int, seed_value: int = 1337) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	const SEGMENTS := 3
	for b: int in range(blades):
		var ang := rng.randf() * TAU
		var dist := sqrt(rng.randf()) * 0.12
		var base := Vector3(cos(ang) * dist, 0.0, sin(ang) * dist)
		var facing := rng.randf() * TAU
		var across := Vector3(cos(facing), 0.0, sin(facing))
		var lean_dir := Vector3(-across.z, 0.0, across.x) * (1.0 if rng.randf() < 0.5 else -1.0)
		var height := rng.randf_range(0.22, 0.42)
		var width := rng.randf_range(0.025, 0.04)
		var lean := rng.randf_range(0.04, 0.16)
		var normal := lean_dir.lerp(Vector3.UP, 0.5).normalized()

		var left: Array[Vector3] = []
		var right: Array[Vector3] = []
		var ts: Array[float] = []
		for s: int in range(SEGMENTS):
			var t := float(s) / float(SEGMENTS)
			var centre := base + lean_dir * lean * t * t + Vector3.UP * height * t
			var w := width * (1.0 - t * 0.85)
			left.append(centre - across * w)
			right.append(centre + across * w)
			ts.append(t)
		var tip_pos := base + lean_dir * lean + Vector3.UP * height

		for s: int in range(SEGMENTS - 1):
			_blade_vertex(st, left[s], ts[s], normal)
			_blade_vertex(st, right[s], ts[s], normal)
			_blade_vertex(st, right[s + 1], ts[s + 1], normal)
			_blade_vertex(st, left[s], ts[s], normal)
			_blade_vertex(st, right[s + 1], ts[s + 1], normal)
			_blade_vertex(st, left[s + 1], ts[s + 1], normal)
		var last := SEGMENTS - 1
		_blade_vertex(st, left[last], ts[last], normal)
		_blade_vertex(st, right[last], ts[last], normal)
		_blade_vertex(st, tip_pos, 1.0, normal)
	return st.commit()


static func _blade_vertex(st: SurfaceTool, pos: Vector3, t: float, normal: Vector3) -> void:
	st.set_normal(normal)
	st.set_uv(Vector2(0.0, t))
	st.add_vertex(pos)


## Clumps per side of a field's square grid. Even, so the camera sits on a
## cell corner in the middle of the grid.
static func grid_size(radius: float, spacing: float) -> int:
	return int(ceil(radius * 2.0 / spacing / 2.0)) * 2


func _make_material(spacing: float, radius: float, inner: float,
		height_scale: float, width_scale: float) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = GrassShader
	mat.set_shader_parameter("grid_n", grid_size(radius, spacing))
	mat.set_shader_parameter("spacing", spacing)
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("fade_start", radius * 0.7)
	mat.set_shader_parameter("inner_radius", inner)
	mat.set_shader_parameter("inner_fade_start", inner * 0.7)
	mat.set_shader_parameter("blade_height", height_scale)
	mat.set_shader_parameter("blade_width", width_scale)
	mat.set_shader_parameter("mask_tex", _mask_viewport.get_texture())
	mat.set_shader_parameter("mask_size", MASK_SIZE)
	mat.set_shader_parameter("height_tex", _height_texture)
	return mat


func _make_field(field_name: String, clump: Mesh, spacing: float, radius: float,
		mat: ShaderMaterial) -> MultiMeshInstance3D:
	var n := grid_size(radius, spacing)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = clump
	mm.instance_count = n * n
	var mmi := MultiMeshInstance3D.new()
	mmi.name = field_name
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.layers = GRASS_LAYER
	# Thousands of thin blades in every shadow cascade would cost more than the
	# whole rest of the scene; the root darkening stands in for self-shadowing.
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	return mmi


func _build_mask_viewport() -> void:
	_mask_viewport = SubViewport.new()
	_mask_viewport.name = "GrassMask"
	_mask_viewport.size = Vector2i(MASK_RESOLUTION, MASK_RESOLUTION)
	_mask_viewport.transparent_bg = true
	# Raw albedo is all the mask needs: no lights, shadows or post effects, and
	# the shader can compare colours without the time of day getting in the way.
	_mask_viewport.debug_draw = Viewport.DEBUG_DRAW_UNSHADED
	_mask_viewport.positional_shadow_atlas_size = 0
	_mask_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_mask_viewport)

	_mask_camera = Camera3D.new()
	_mask_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_mask_camera.size = MASK_SIZE
	_mask_camera.near = 1.0
	_mask_camera.far = MASK_CAMERA_HEIGHT * 2.0
	_mask_camera.cull_mask = MASK_LAYER
	# Looking straight down with screen-up along -Z: texture u follows +X and v
	# follows +Z, which is the mapping grass.gdshader's mask_uv assumes.
	_mask_camera.rotation = Vector3(-PI / 2.0, 0.0, 0.0)
	var env := Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR
	env.background_color = Color(0, 0, 0, 0)
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_mask_camera.environment = env
	_mask_viewport.add_child(_mask_camera)


func _render_mask(camera_y: float) -> void:
	_refresh_timer = mask_refresh_interval
	_mask_camera.global_position = Vector3(
		_mask_center.x, camera_y + MASK_CAMERA_HEIGHT, _mask_center.y)
	_mask_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	for mat: ShaderMaterial in [_near_material, _far_material]:
		mat.set_shader_parameter("mask_center", _mask_center)


## Refill the height grid with the terrain mesh's vertex heights over the mask
## window. Flat worlds get zeros and sink the roots to the flat ground plane.
func _rebuild_heights() -> void:
	var hp: HeightProvider = null
	var step := 6.25
	if _tile_manager != null:
		hp = _tile_manager.get_height_provider()
		step = _tile_manager.get_terrain_grid_step()
	var has_terrain := hp != null and hp.is_ready()

	var half := MASK_SIZE * 0.5
	var gx0 := floori((_mask_center.x - half) / step) - 1
	var gz0 := floori((_mask_center.y - half) / step) - 1
	var n := int(ceil(MASK_SIZE / step)) + 4

	if _height_image.get_width() != n:
		_height_image = Image.create_empty(n, n, false, Image.FORMAT_RF)
	for j: int in range(n):
		for i: int in range(n):
			var h := 0.0
			if has_terrain:
				h = hp.sample_local_xz(float(gx0 + i) * step, float(gz0 + j) * step)
			_height_image.set_pixel(i, j, Color(h, 0.0, 0.0))
	if _height_n != n:
		_height_texture.set_image(_height_image)
		_height_n = n
	else:
		_height_texture.update(_height_image)

	for mat: ShaderMaterial in [_near_material, _far_material]:
		mat.set_shader_parameter("height_origin", Vector2(gx0, gz0))
		mat.set_shader_parameter("height_n", n)
		mat.set_shader_parameter("grid_step", step)
		# Terrain meshes sit at the sampled height; the flat fallback plane sits
		# 5 cm below zero.
		mat.set_shader_parameter("ground_offset", -0.03 if has_terrain else -0.08)
