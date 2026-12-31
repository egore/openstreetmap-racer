class_name ForestTrees
extends RefCounted

## Forest trees, drawn cheaply. A forest tile holds up to ~2,000 trees, and the
## models are ~3,000 triangles each, so every tree is an impostor: one quad
## showing the tree as baked from the nearest of eight directions
## (tools/bake_tree_impostors.py), lit by baked normals. All of a tile's
## impostors are one draw call.
##
## Near the camera a flat quad would show, so the full models are kept too, in
## CHUNK-sized MultiMeshes that Godot drops beyond NEAR_FADE_END plus the chunk's
## reach. Between NEAR_FADE_START and NEAR_FADE_END the two dither into each
## other per tree (tree_fade.gdshaderinc). The same shaders dither away a tree
## that stands between the camera and the car (ForestFader).

const ATLAS_INFO := "res://assets/vegetation/tree_impostors.tres"
const ALBEDO_ATLAS := "res://assets/vegetation/tree_impostors_albedo.png"
const NORMAL_ATLAS := "res://assets/vegetation/tree_impostors_normal.png"
const ImpostorShader := preload("res://scripts/shaders/tree_impostor.gdshader")
const NearShader := preload("res://scripts/shaders/tree_near.gdshader")

## A narrow band: inside it a tree is a stipple of both.
const NEAR_FADE_START := 37.0
const NEAR_FADE_END := 42.0
## Side of the square cells the full models are grouped by.
const CHUNK := 32.0
## Extra distance before a chunk's models are dropped, so a chunk doesn't flick
## on and off at the boundary.
const CHUNK_MARGIN := 4.0

static var _atlas: Resource = null
static var _rows: Dictionary = {}
static var _impostor_mesh: ArrayMesh = null
## model path -> ArrayMesh with tree_near materials.
static var _near_meshes: Dictionary = {}


## A tile's forest trees as MultiMesh buffers, laid out off the main thread.
class Layout:
	var count: int = 0
	## Per tree: the 3x4 transform, then atlas row, frame and pad.
	var impostors := PackedFloat32Array()
	var chunks: Array[Chunk] = []


## The full models of one model in one CHUNK cell.
class Chunk:
	var model: String
	var cell: Vector2i
	## Where the chunk's node sits; its trees are relative to this.
	var position: Vector3
	var count: int = 0
	var transforms := PackedFloat32Array()


static var _lock := Mutex.new()


## Lay out a tile's forest trees, or null when there are none. `plants` are
## OSMVegetationPlacer.Plant with forest set. Pure data, safe on a worker.
static func layout(plants: Array) -> Layout:
	if plants.is_empty() or not _load_atlas():
		return null
	var frames: PackedFloat32Array = _atlas.get_meta("frame")
	var pads: PackedFloat32Array = _atlas.get_meta("pad")
	var out := Layout.new()
	out.count = plants.size()
	out.impostors.resize(plants.size() * 16)
	var cells := {}
	for i: int in range(plants.size()):
		var plant: OSMVegetationPlacer.Plant = plants[i]
		var xf := _transform(plant)
		var row: int = _rows.get(plant.model, 0)
		_pack(out.impostors, i * 16, xf)
		out.impostors[i * 16 + 12] = row
		out.impostors[i * 16 + 13] = frames[row]
		out.impostors[i * 16 + 14] = pads[row]
		var cell := Vector2i(floori(xf.origin.x / CHUNK), floori(xf.origin.z / CHUNK))
		var key := "%d|%d|%s" % [cell.x, cell.y, plant.model]
		if not cells.has(key):
			cells[key] = [cell, plant.model, []]
		cells[key][2].append(xf)
	for key: String in cells:
		var entry: Array = cells[key]
		var xfs: Array = entry[2]
		var chunk := Chunk.new()
		chunk.cell = entry[0]
		chunk.model = entry[1]
		chunk.count = xfs.size()
		var y := 0.0
		for xf: Transform3D in xfs:
			y += xf.origin.y
		chunk.position = Vector3(
			(chunk.cell.x + 0.5) * CHUNK, y / xfs.size(), (chunk.cell.y + 0.5) * CHUNK)
		chunk.transforms.resize(xfs.size() * 12)
		for j: int in range(xfs.size()):
			var xf: Transform3D = xfs[j]
			_pack(chunk.transforms, j * 12, Transform3D(xf.basis, xf.origin - chunk.position))
		out.chunks.append(chunk)
	return out


## Build the nodes for a layout, or null for none. Main thread only.
static func build(forest: Layout) -> Node3D:
	if forest == null or forest.count == 0:
		return null
	var root := Node3D.new()
	root.name = "Forest"
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _impostor()
	mm.instance_count = forest.count
	mm.buffer = forest.impostors
	var impostors := MultiMeshInstance3D.new()
	impostors.name = "Impostors_x%d" % forest.count
	impostors.multimesh = mm
	root.add_child(impostors)

	# A tree's fade is measured from its own origin, so a chunk must stay
	# visible until its farthest corner is past NEAR_FADE_END.
	var reach := NEAR_FADE_END + CHUNK * sqrt(0.5) + CHUNK_MARGIN
	for chunk: Chunk in forest.chunks:
		var near := _near_mesh(chunk.model)
		if near == null:
			continue
		var cmm := MultiMesh.new()
		cmm.transform_format = MultiMesh.TRANSFORM_3D
		cmm.mesh = near
		cmm.instance_count = chunk.count
		cmm.buffer = chunk.transforms
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Near_%d_%d_%s" % [
			chunk.cell.x, chunk.cell.y, chunk.model.get_file().get_basename()]
		mmi.multimesh = cmm
		mmi.position = chunk.position
		mmi.visibility_range_end = reach
		mmi.visibility_range_end_margin = CHUNK_MARGIN
		root.add_child(mmi)
	return root


## Write a transform into a MultiMesh buffer as its 3x4 row-major block.
static func _pack(buffer: PackedFloat32Array, at: int, xf: Transform3D) -> void:
	var b := xf.basis
	for r: int in range(3):
		buffer[at + r * 4] = b.x[r]
		buffer[at + r * 4 + 1] = b.y[r]
		buffer[at + r * 4 + 2] = b.z[r]
		buffer[at + r * 4 + 3] = xf.origin[r]


static func _transform(plant: OSMVegetationPlacer.Plant) -> Transform3D:
	var s := plant.jitter
	return Transform3D(Basis(Vector3.UP, plant.yaw).scaled(Vector3.ONE * s), plant.position)


## The atlas row of a model, or -1 if it has no impostor.
static func row_of(model: String) -> int:
	if not _load_atlas():
		return -1
	return _rows.get(model, -1)


## Tile workers lay out forests concurrently, so the first load is locked.
static func _load_atlas() -> bool:
	_lock.lock()
	if _atlas == null:
		var info: Resource = load(ATLAS_INFO)
		if info == null:
			push_warning("ForestTrees: %s is missing; run tools/bake_tree_impostors.py" % ATLAS_INFO)
		else:
			var models: PackedStringArray = info.get_meta("models")
			for i: int in range(models.size()):
				_rows[models[i]] = i
			_atlas = info
	_lock.unlock()
	return _atlas != null


## A unit quad, x in [-0.5, 0.5] and y in [0, 1], that the shader turns to the
## camera and sizes to each tree's frame. Its bounds must hold any tree at any
## turn, or Godot would cull trees whose quad still reaches into view.
static func _impostor() -> ArrayMesh:
	if _impostor_mesh != null:
		return _impostor_mesh
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0), Vector3(0.5, 1, 0), Vector3(-0.5, 1, 0)])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([
		Vector3.BACK, Vector3.BACK, Vector3.BACK, Vector3.BACK])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([
		Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 2, 1, 0, 3, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var largest := 0.0
	for f: float in (_atlas.get_meta("frame") as PackedFloat32Array):
		largest = maxf(largest, f)
	var r := largest * (1.0 + OSMVegetationPlacer.SIZE_JITTER)
	mesh.custom_aabb = AABB(Vector3(-r, -r * 0.1, -r), Vector3(2.0 * r, 1.1 * r, 2.0 * r))
	var mat := ShaderMaterial.new()
	mat.shader = ImpostorShader
	mat.set_shader_parameter("albedo_atlas", load(ALBEDO_ATLAS))
	mat.set_shader_parameter("normal_atlas", load(NORMAL_ATLAS))
	mat.set_shader_parameter("views", int(_atlas.get_meta("views")))
	_set_fade(mat)
	mesh.surface_set_material(0, mat)
	_impostor_mesh = mesh
	return mesh


## The model's mesh with each surface's colour moved onto tree_near.gdshader.
static func _near_mesh(model: String) -> ArrayMesh:
	if _near_meshes.has(model):
		return _near_meshes[model]
	var source := OSMVegetationPlacer.model_mesh(model)
	var mesh: ArrayMesh = null
	if source is ArrayMesh:
		mesh = (source as ArrayMesh).duplicate()
		for s: int in range(mesh.get_surface_count()):
			var src := mesh.surface_get_material(s) as BaseMaterial3D
			var mat := ShaderMaterial.new()
			mat.shader = NearShader
			if src != null:
				mat.set_shader_parameter("albedo", src.albedo_color)
				mat.set_shader_parameter("roughness", src.roughness)
				mat.set_shader_parameter("metallic", src.metallic)
				mat.set_shader_parameter("specular", src.metallic_specular)
			mat.set_shader_parameter("tree_size", mesh.get_aabb().size.y)
			_set_fade(mat)
			mesh.surface_set_material(s, mat)
	_near_meshes[model] = mesh
	return mesh


static func _set_fade(mat: ShaderMaterial) -> void:
	mat.set_shader_parameter("fade_start", NEAR_FADE_START)
	mat.set_shader_parameter("fade_end", NEAR_FADE_END)
