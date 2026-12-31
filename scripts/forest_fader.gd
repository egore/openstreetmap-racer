class_name ForestFader
extends Node

## Clears the forest trees that stand between the camera and the car, as
## BuildingFader does for buildings.
##
## A forest tile's trees are one MultiMesh, so they cannot be swapped one by one
## the way a building's meshes are. Instead this publishes the sight line as
## global shader uniforms and tree_fade.gdshaderinc dithers away each tree that
## stands on it, in the vertex shader. Nothing is scanned or registered, so
## streamed tiles need no hook and the cost does not grow with the forest.

const EYE_UNIFORM := "sight_eye"
const TARGET_UNIFORM := "sight_target"

## The car the camera must be able to see.
@export var target_path: NodePath

## Height of the car's centre above its origin, in metres.
@export var target_height := 0.7

## The sight line last published: where it starts and the car's centre. Both
## are zero when there is none. The headless renderer does not hold shader
## globals, so tests read these.
var eye := Vector3.ZERO
var target := Vector3.ZERO

var _target: Node3D


func _ready() -> void:
	if not target_path.is_empty():
		_target = get_node_or_null(target_path) as Node3D


func _process(_delta: float) -> void:
	update()


## Publish this frame's sight line. Public so tests can drive it.
func update() -> void:
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera == null or _target == null:
		clear()
		return
	var centre := _target.global_position + Vector3.UP * target_height
	_publish(BuildingFader.eye_position(camera, centre), centre)


## Without a camera or a car there is nothing to see; an empty line hides no tree.
func clear() -> void:
	_publish(Vector3.ZERO, Vector3.ZERO)


func _exit_tree() -> void:
	clear()


func _publish(from: Vector3, to: Vector3) -> void:
	eye = from
	target = to
	RenderingServer.global_shader_parameter_set(EYE_UNIFORM, from)
	RenderingServer.global_shader_parameter_set(TARGET_UNIFORM, to)
