class_name ReplayTrafficView
extends Node3D

## Draws the traffic of a replay: one model per recorded car, put where the
## recording says. There is no simulation and no collision, only the same low-poly
## bodies, paint and brake lights the live traffic has. Models are pooled by the
## recorded slot, so playing a few minutes makes a few dozen of them.

const ReplayDataScript := preload("res://scripts/replay/replay_data.gd")

## One pooled model.
class Slot:
	var mesh: MeshInstance3D
	var tail: StandardMaterial3D
	## The appearance it is dressed as, -1 for none yet.
	var appearance: int = -1

var _slots: Dictionary = {}
## Paint per appearance, so cars that look alike share a material.
var _paints: Dictionary = {}


## Show these cars and hide every pooled model that is not among them.
func show_traffic(data: ReplayDataScript, cars: Array[ReplayDataScript.TrafficState]) -> void:
	var used: Dictionary = {}
	for car: ReplayDataScript.TrafficState in cars:
		if car.appearance >= data.appearance_count():
			continue
		used[car.slot] = true
		var slot := _slot_for(car.slot)
		if slot.appearance != car.appearance:
			_dress(slot, data, car.appearance)
		var jitter := data.appearance_scale(car.appearance)
		slot.mesh.global_transform = Transform3D(
			Basis(car.rotation).scaled(Vector3.ONE * jitter), car.position)
		slot.mesh.visible = true
		slot.tail.emission_energy_multiplier = TrafficVehicleMesh.TAIL_BRAKING if car.braking \
			else TrafficVehicleMesh.TAIL_IDLE
	for id: int in _slots:
		if not used.has(id):
			(_slots[id] as Slot).mesh.visible = false


## Models in use (shown), for tests and diagnostics.
func visible_count() -> int:
	var count := 0
	for id: int in _slots:
		if (_slots[id] as Slot).mesh.visible:
			count += 1
	return count


func _slot_for(id: int) -> Slot:
	if _slots.has(id):
		return _slots[id]
	var slot := Slot.new()
	slot.mesh = MeshInstance3D.new()
	slot.mesh.name = "Car%d" % id
	slot.mesh.visible = false
	add_child(slot.mesh)
	slot.tail = TrafficVehicleMesh.make_tail_material()
	_slots[id] = slot
	return slot


func _dress(slot: Slot, data: ReplayDataScript, appearance: int) -> void:
	slot.appearance = appearance
	slot.mesh.mesh = TrafficVehicleMesh.mesh_for(data.appearance_kind(appearance))
	slot.mesh.set_surface_override_material(
		TrafficVehicleMesh.SURF_PAINT, _paint_for(data, appearance))
	slot.mesh.set_surface_override_material(TrafficVehicleMesh.SURF_TAIL, slot.tail)


func _paint_for(data: ReplayDataScript, appearance: int) -> StandardMaterial3D:
	if not _paints.has(appearance):
		_paints[appearance] = TrafficVehicleMesh.make_paint_material(data.appearance_color(appearance))
	return _paints[appearance]
