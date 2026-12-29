class_name BuildingFader
extends Node

## Swaps a building for a faint shell while it stands between the camera and the
## car, so the car stays visible from the chase camera hugging a wall and from
## the isometric camera looking over a rooftop.
##
## Buildings register themselves in GROUP when OSMBuildingBuilder makes them, so
## tiles that stream in or out need no hook here. Every building is a handful of
## meshes with materials from BuildingMaterialFactory; fading replaces each
## mesh's material_override with one shared cutaway material and restores the
## original afterwards.

## Every OSM building is in this group.
const GROUP := &"osm_buildings"
const CUTAWAY_SHADER: Shader = preload("res://scripts/shaders/building_cutaway.gdshader")

## The car the camera must be able to see.
@export var target_path: NodePath

## Seconds between sightline scans. Running over every loaded building is the
## expensive part, and a fade that trails the camera by a few frames goes
## unnoticed.
@export var scan_interval := 0.1

## Buildings registered per scan. Their bounds are measured on first sight, so
## a tile that streams in is spread over a few scans instead of one hitch.
@export var registrations_per_scan := 300

## Height of the car's centre above its origin, in metres.
@export var target_height := 0.7

## Half the car's width, so a wall edge grazing the car's side still fades.
@export var target_half_width := 1.0

var _target: Node3D
var _material := ShaderMaterial.new()
var _views: Dictionary = {}
var _faded: Array[BuildingView] = []
var _since_scan := 0.0


## How far the sight lines to the car's outline can stray from the one to its
## centre. Must cover target_half_width and the vertical offsets.
const SIGHTLINE_MARGIN := 1.5


class BuildingView:
	var root: Node3D
	var meshes: Array[MeshInstance3D] = []
	var bounds: AABB
	var originals := {}

	func _init(building: Node3D) -> void:
		root = building
		bounds = AABB()
		var first := true
		for node: Node in building.find_children("*", "MeshInstance3D", true, false):
			var mesh := node as MeshInstance3D
			if mesh.mesh == null:
				continue
			meshes.append(mesh)
			var box := mesh.global_transform * mesh.get_aabb()
			bounds = box if first else bounds.merge(box)
			first = false
		# The sight lines to the car's sides and top run up to this far from the
		# one to its centre, so one test against the grown box rejects the
		# buildings nowhere near any of them.
		bounds = bounds.grow(SIGHTLINE_MARGIN)

	func is_faded() -> bool:
		return not originals.is_empty()

	func fade(material: Material) -> void:
		if is_faded():
			return
		for mesh in meshes:
			if is_instance_valid(mesh):
				originals[mesh] = mesh.material_override
				mesh.material_override = material

	func restore() -> void:
		for mesh in originals:
			if is_instance_valid(mesh):
				mesh.material_override = originals[mesh]
		originals.clear()


func _ready() -> void:
	_material.shader = CUTAWAY_SHADER
	if not target_path.is_empty():
		_target = get_node_or_null(target_path) as Node3D


func _process(delta: float) -> void:
	if _target == null:
		return
	# The hole around the car follows it every frame, however rarely we scan.
	_material.set_shader_parameter("car_center", _target_centre())
	_since_scan += delta
	if _since_scan < scan_interval:
		return
	_since_scan = 0.0
	scan()


## Fade the buildings that hide the car from the active camera and restore the
## rest. Runs on a timer from _process; public so tests can drive it.
func scan() -> void:
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera == null or _target == null:
		restore_all()
		return
	var centre := _target_centre()
	var eye := eye_position(camera, centre)
	var targets := sightline_targets(centre, camera.global_basis.x, target_half_width)
	var registered := 0
	var gone: Array = []
	for node: Node in get_tree().get_nodes_in_group(GROUP):
		var id := node.get_instance_id()
		var view: BuildingView = _views.get(id)
		if view == null:
			if registered >= registrations_per_scan:
				continue
			registered += 1
			view = BuildingView.new(node as Node3D)
			_views[id] = view
		if view.meshes.is_empty():
			continue
		if _blocks_view(view, eye, targets) and view.root.is_visible_in_tree():
			view.fade(_material)
		elif view.is_faded():
			view.restore()
	for id: int in _views:
		if not is_instance_valid(_views[id].root):
			gone.append(id)
	for id: int in gone:
		_views.erase(id)


func is_faded(node: Node) -> bool:
	for view: BuildingView in _views.values():
		if view.is_faded() and is_instance_valid(view.root) and view.root.is_ancestor_of(node):
			return true
	return false


func restore_all() -> void:
	for view: BuildingView in _views.values():
		view.restore()


func _exit_tree() -> void:
	restore_all()


func _target_centre() -> Vector3:
	return _target.global_position + Vector3.UP * target_height


## Where sight lines to `centre` start. A perspective camera sees along rays
## from its position. An orthogonal one sees along parallel rays, and the ones
## that reach the car start on the car's own line of sight, not at the camera
## (which eases behind the car and is rarely centred on it).
static func eye_position(camera: Camera3D, centre: Vector3) -> Vector3:
	if camera.projection != Camera3D.PROJECTION_ORTHOGONAL:
		return camera.global_position
	var back := camera.global_basis.z
	return centre + back * (camera.global_position - centre).dot(back)


## Points on the car to keep in view: its centre, a little above and below, and
## its sides, so a wall catching only a corner of the car still fades.
static func sightline_targets(centre: Vector3, right: Vector3, half_width: float) -> Array[Vector3]:
	var side := right * half_width
	return [centre, centre + Vector3.UP * 0.6, centre - Vector3.UP * 0.4,
		centre + side, centre - side]


func _blocks_view(view: BuildingView, eye: Vector3, targets: Array[Vector3]) -> bool:
	if view.bounds.intersects_segment(eye, targets[0]) == null:
		return false
	# A footprint's box is mostly empty for an L-shaped or gabled building, so
	# confirm against the geometry. Mesh caches its triangle tree.
	for node in view.meshes:
		if not is_instance_valid(node) or not node.is_visible_in_tree():
			continue
		var box := node.get_aabb()
		var origin := node.to_local(eye)
		for target in targets:
			var end := node.to_local(target)
			if box.intersects_segment(origin, end) == null:
				continue
			var triangles := node.mesh.generate_triangle_mesh()
			if triangles and not triangles.intersect_segment(origin, end).is_empty():
				return true
	return false
