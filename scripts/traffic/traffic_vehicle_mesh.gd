class_name TrafficVehicleMesh
extends RefCounted

## Builds the low-poly body of an AI vehicle from its TrafficVehicleSpec silhouette:
## a lofted lower body, a tapered glasshouse with inset window glass, wheels with
## rims and dark arches, mirrors, grille, plates and lamps.
##
## One ArrayMesh per vehicle kind (cached), with a handful of surfaces so a car
## costs five draws no matter how detailed it looks:
##   0 PAINT    body colour; a per-car clear-coat material is put on top
##   1 GLASS    opaque dark mirror glass (cheaper than real transparency)
##   2 DETAIL   tyres, rims, arches, grille, plates; colour comes from the vertices
##   3 HEAD     headlamps, shared so day/night switches them all at once
##   4 TAIL     tail lamps, per car so a car can light its own brake lights
##
## Model space: +X right, +Y up, forward is -Z, the origin on the ground under the
## middle of the vehicle. The mesh is built at the kind's nominal size; instances
## scale it for their size jitter.

const SURF_PAINT := 0
const SURF_GLASS := 1
const SURF_DETAIL := 2
const SURF_HEAD := 3
const SURF_TAIL := 4

const _TYRE := Color(0.035, 0.035, 0.04)
const _RIM := Color(0.62, 0.64, 0.68)
const _ARCH := Color(0.02, 0.02, 0.025)
const _GRILLE := Color(0.05, 0.05, 0.06)
const _PLATE_FRONT := Color(0.88, 0.88, 0.84)
const _PLATE_REAR := Color(0.92, 0.74, 0.08)
const _WHEEL_SEGMENTS := 12

static var _meshes: Dictionary = {}
static var _glass_material: StandardMaterial3D = null
static var _detail_material: StandardMaterial3D = null
static var _head_material: StandardMaterial3D = null

var _st: Array[SurfaceTool] = []
var _hw: float = 0.9
var _spec: Dictionary = {}
var _length: float = 4.0
var _width: float = 1.8


## The (cached) mesh for a vehicle kind.
static func mesh_for(kind: int) -> ArrayMesh:
	if not _meshes.has(kind):
		_meshes[kind] = TrafficVehicleMesh.new()._build(kind)
	return _meshes[kind]


## Headlamps glow harder at night. Shared material, so this flips every car.
static func set_night(night: bool) -> void:
	var m := _head_mat()
	m.emission_energy_multiplier = 3.0 if night else 0.35


static func make_paint_material(color: Color) -> StandardMaterial3D:
	return CarPaint.new().build_paint_material(color)


## A fresh tail-lamp material for one car. Brighter when `energy` is raised.
static func make_tail_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.45, 0.02, 0.02)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.04, 0.03)
	m.emission_energy_multiplier = TAIL_IDLE
	return m


const TAIL_IDLE := 0.5
const TAIL_BRAKING := 3.5


static func _head_mat() -> StandardMaterial3D:
	if _head_material == null:
		_head_material = StandardMaterial3D.new()
		_head_material.albedo_color = Color(0.95, 0.94, 0.85)
		_head_material.emission_enabled = true
		_head_material.emission = Color(1.0, 0.95, 0.80)
		_head_material.emission_energy_multiplier = 0.35
	return _head_material


static func _glass_mat() -> StandardMaterial3D:
	if _glass_material == null:
		_glass_material = StandardMaterial3D.new()
		_glass_material.albedo_color = Color(0.035, 0.045, 0.06)
		_glass_material.metallic = 0.6
		_glass_material.metallic_specular = 0.9
		_glass_material.roughness = 0.04
	return _glass_material


static func _detail_mat() -> StandardMaterial3D:
	if _detail_material == null:
		_detail_material = StandardMaterial3D.new()
		_detail_material.vertex_color_use_as_albedo = true
		_detail_material.vertex_color_is_srgb = true
		_detail_material.metallic = 0.3
		_detail_material.roughness = 0.6
	return _detail_material


func _build(kind: int) -> ArrayMesh:
	_spec = TrafficVehicleSpec.profile(kind)
	_length = float(_spec["length"])
	_width = float(_spec["width"])
	_hw = _width * 0.5
	for i: int in range(5):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_st.append(st)

	_build_hull()
	_build_glasshouse()
	_build_wheels()
	_build_lamps_and_details()

	var mesh := ArrayMesh.new()
	for st: SurfaceTool in _st:
		st.commit(mesh)
	mesh.surface_set_material(SURF_GLASS, _glass_mat())
	mesh.surface_set_material(SURF_DETAIL, _detail_mat())
	mesh.surface_set_material(SURF_HEAD, _head_mat())
	mesh.surface_set_material(SURF_PAINT, make_paint_material(Color.WHITE))
	mesh.surface_set_material(SURF_TAIL, make_tail_material())
	return mesh


# ─── Parts ────────────────────────────────────────────────────────────────────

func _z(u: float) -> float:
	return -_length * 0.5 + u * _length


func _build_hull() -> void:
	var clear: float = _spec["clear"]
	var hull: Array = _spec["hull"]
	var rings: Array = []
	var inside := Vector3(0.0, (clear + _spec_top(hull)) * 0.5, 0.0)
	for st_def: Array in hull:
		var z := _z(float(st_def[0]))
		var y_top: float = st_def[1]
		var hw: float = _hw * float(st_def[2])
		var y_mid := y_top - minf(0.12, (y_top - clear) * 0.3)
		rings.append([
			Vector3(-hw * 0.94, clear, z), Vector3(-hw, y_mid, z), Vector3(-hw * 0.90, y_top, z),
			Vector3(hw * 0.90, y_top, z), Vector3(hw, y_mid, z), Vector3(hw * 0.94, clear, z)])
	for i: int in range(rings.size() - 1):
		var a: Array = rings[i]
		var b: Array = rings[i + 1]
		for k: int in range(6):
			var k2 := (k + 1) % 6
			_poly(SURF_PAINT, [a[k], b[k], b[k2], a[k2]], inside)
	_poly(SURF_PAINT, rings[0], inside)
	_poly(SURF_PAINT, rings[rings.size() - 1], inside)


static func _spec_top(hull: Array) -> float:
	var top := 0.0
	for s: Array in hull:
		top = maxf(top, float(s[1]))
	return top


## y of the glasshouse top line at `u`, or -1 outside it.
func _cabin_y(u: float) -> float:
	var cabin: Array = _spec["cabin"]
	for i: int in range(cabin.size() - 1):
		var u0: float = cabin[i][0]
		var u1: float = cabin[i + 1][0]
		if u >= u0 - 0.0001 and u <= u1 + 0.0001:
			if u1 - u0 < 0.0001:
				return maxf(float(cabin[i][1]), float(cabin[i + 1][1]))
			return lerpf(float(cabin[i][1]), float(cabin[i + 1][1]), (u - u0) / (u1 - u0))
	return -1.0


func _gh_half_width(y: float) -> float:
	var belt: float = _spec["belt"]
	var roof := _roof_height()
	var gb: float = _hw * float(_spec["gb"])
	var t := clampf((y - belt) / maxf(roof - belt, 0.01), 0.0, 1.0)
	return lerpf(gb, gb * float(_spec["inset"]), t)


func _roof_height() -> float:
	var roof := 0.0
	for c: Array in _spec["cabin"]:
		roof = maxf(roof, float(c[1]))
	return roof


func _build_glasshouse() -> void:
	var belt: float = _spec["belt"]
	var cabin: Array = _spec["cabin"]
	var inside := Vector3(0.0, (belt + _roof_height()) * 0.5, _z(0.5))
	var stations: Array = []
	for c: Array in cabin:
		var z := _z(float(c[0]))
		var y: float = c[1]
		var gb: float = _hw * float(_spec["gb"])
		var gw := _gh_half_width(y)
		stations.append([Vector3(-gb, belt, z), Vector3(-gw, y, z), Vector3(gw, y, z), Vector3(gb, belt, z)])
	for i: int in range(stations.size() - 1):
		var a: Array = stations[i]
		var b: Array = stations[i + 1]
		for k: int in range(3):
			_poly(SURF_PAINT, [a[k], b[k], b[k + 1], a[k + 1]], inside)
	_poly(SURF_PAINT, stations[0], inside)
	_poly(SURF_PAINT, stations[stations.size() - 1], inside)

	if _spec.get("windscreen", false):
		_slope_window(stations[0], stations[1], inside)
	if _spec.get("rear_window", false):
		var n := stations.size()
		_slope_window(stations[n - 1], stations[n - 2], inside)
	_side_windows(inside)
	_mirrors()


## Glass on the sloped face between two glasshouse stations (a = the lower edge).
func _slope_window(a: Array, b: Array, inside: Vector3) -> void:
	var lo := 0.12
	var hi := 0.90
	if absf((a[1] as Vector3).y - (b[1] as Vector3).y) < 0.05:
		return
	var pillar := 0.07
	var l_lo: Vector3 = (a[0] as Vector3).lerp(b[1], lo)
	var l_hi: Vector3 = (a[0] as Vector3).lerp(b[1], hi)
	var r_lo: Vector3 = (a[3] as Vector3).lerp(b[2], lo)
	var r_hi: Vector3 = (a[3] as Vector3).lerp(b[2], hi)
	l_lo.x += pillar
	l_hi.x += pillar
	r_lo.x -= pillar
	r_hi.x -= pillar
	_poly(SURF_GLASS, [l_lo, l_hi, r_hi, r_lo], inside, Color.WHITE, 0.012)


func _side_windows(inside: Vector3) -> void:
	var belt: float = _spec["belt"]
	var bottom := belt + float(_spec.get("win_bottom", 0.07))
	var top_margin: float = _spec.get("win_top", 0.09)
	var cabin: Array = _spec["cabin"]
	for w: Array in _spec["windows"]:
		var u0: float = w[0]
		var u1: float = w[1]
		var y0 := _cabin_y(u0)
		var y1 := _cabin_y(u1)
		if y0 < 0.0 or y1 < 0.0:
			continue
		# Run the top edge along the roofline, following any bend between u0 and u1.
		var top: Array = [[u0, y0 - top_margin]]
		for c: Array in cabin:
			if float(c[0]) > u0 + 0.001 and float(c[0]) < u1 - 0.001:
				top.append([float(c[0]), float(c[1]) - top_margin])
		top.append([u1, y1 - top_margin])
		var usable := false
		for t: Array in top:
			if float(t[1]) > bottom + 0.12:
				usable = true
		if not usable:
			continue
		for side: float in [-1.0, 1.0]:
			var pts: Array = []
			pts.append(Vector3(side * _gh_half_width(bottom), bottom, _z(u0)))
			pts.append(Vector3(side * _gh_half_width(bottom), bottom, _z(u1)))
			for i: int in range(top.size() - 1, -1, -1):
				var ty := maxf(float(top[i][1]), bottom + 0.05)
				pts.append(Vector3(side * _gh_half_width(ty), ty, _z(float(top[i][0]))))
			_poly(SURF_GLASS, pts, Vector3(0.0, inside.y, inside.z), Color.WHITE, 0.012)


func _mirrors() -> void:
	var belt: float = _spec["belt"]
	var cabin: Array = _spec["cabin"]
	var z := _z(float(cabin[0][0])) + 0.12
	var gb: float = _hw * float(_spec["gb"])
	var size := Vector3(0.09, 0.08, 0.16) * clampf(_width / 1.8, 0.8, 1.3)
	for side: float in [-1.0, 1.0]:
		_box(SURF_PAINT, Vector3(side * (gb + size.x * 0.5 + 0.02), belt + 0.06, z), size)


func _build_wheels() -> void:
	var r: float = _spec["wheel"]
	var ww := clampf(r * 0.72, 0.18, 0.34)
	var axles: Array = []
	var front_u: float = _spec["axles"][0]
	axles.append(front_u)
	if _spec.has("rear_axles"):
		axles.append_array(_spec["rear_axles"])
	else:
		axles.append(front_u + float(_spec["wheelbase"]) / _length)
	for u: float in axles:
		var z := _z(u)
		for side: float in [-1.0, 1.0]:
			var outer := _hw + 0.035
			_cylinder_x(Vector3(side * (outer - ww * 0.5), r, z), r, ww, _TYRE, side)
			_disc_x(Vector3(side * (outer + 0.004), r, z), r * 0.62, _RIM, side)
			_disc_x(Vector3(side * (_hw * 0.99 + 0.004), r, z), r * 1.14, _ARCH, side)


func _build_lamps_and_details() -> void:
	var hull: Array = _spec["hull"]
	var clear: float = _spec["clear"]
	var front: Array = hull[0]
	var rear: Array = hull[hull.size() - 1]
	var fy := float(front[1])
	var ry := float(rear[1])
	var fz := _z(0.0) - 0.008
	var rz := _z(1.0) + 0.008
	var fhw := _hw * float(front[2])
	var rhw := _hw * float(rear[2])
	var lamp_w := clampf(_width * 0.17, 0.22, 0.45)
	var lamp_h := clampf(_width * 0.055, 0.09, 0.2)

	var head_y := lerpf(clear, fy, 0.66)
	var tail_y := lerpf(clear, ry, 0.66)
	var front_in := Vector3(0.0, (clear + fy) * 0.5, fz + 1.0)
	var rear_in := Vector3(0.0, (clear + ry) * 0.5, rz - 1.0)
	for side: float in [-1.0, 1.0]:
		_rect_z(SURF_HEAD, Vector3(side * fhw * 0.66, head_y, fz), lamp_w, lamp_h, front_in)
		_rect_z(SURF_TAIL, Vector3(side * rhw * 0.66, tail_y, rz), lamp_w, lamp_h, rear_in)
	_rect_z(SURF_DETAIL, Vector3(0.0, lerpf(clear, fy, 0.5), fz), fhw * 0.7, lamp_h * 0.8, front_in, _GRILLE)
	_rect_z(SURF_DETAIL, Vector3(0.0, lerpf(clear, fy, 0.22), fz), minf(0.52, fhw * 0.55), 0.11, front_in, _PLATE_FRONT)
	_rect_z(SURF_DETAIL, Vector3(0.0, lerpf(clear, ry, 0.30), rz), minf(0.52, rhw * 0.55), 0.11, rear_in, _PLATE_REAR)


# ─── Primitives ───────────────────────────────────────────────────────────────

## Add a flat polygon (convex, any winding) to a surface, wound so its front face
## points away from `inside`. `lift` pushes it outward along its normal, for
## decals that must sit just proud of the body.
func _poly(surface: int, verts: Array, inside: Vector3, color: Color = Color.WHITE, lift: float = 0.0) -> void:
	var pts: Array[Vector3] = []
	for v: Vector3 in verts:
		if pts.is_empty() or pts[pts.size() - 1].distance_squared_to(v) > 0.000001:
			pts.append(v)
	if pts.size() > 1 and pts[0].distance_squared_to(pts[pts.size() - 1]) <= 0.000001:
		pts.pop_back()
	if pts.size() < 3:
		return
	var centroid := Vector3.ZERO
	for p: Vector3 in pts:
		centroid += p
	centroid /= pts.size()
	var normal := Vector3.ZERO
	for i: int in range(pts.size()):
		var a := pts[i] - centroid
		var b := pts[(i + 1) % pts.size()] - centroid
		normal += a.cross(b)
	if normal.length_squared() < 0.0000001:
		return
	normal = normal.normalized()
	if normal.dot(centroid - inside) < 0.0:
		normal = -normal
		pts.reverse()
	# `normal` now faces outward for a counter-clockwise winding; Godot's front
	# faces are clockwise, so emit the fan in reverse.
	pts.reverse()
	var st := _st[surface]
	var offset := normal * lift
	for i: int in range(1, pts.size() - 1):
		for p: Vector3 in [pts[0], pts[i], pts[i + 1]]:
			st.set_normal(normal)
			st.set_color(color)
			st.add_vertex(p + offset)


func _box(surface: int, center: Vector3, size: Vector3) -> void:
	var h := size * 0.5
	var c := center
	var corners := [
		c + Vector3(-h.x, -h.y, -h.z), c + Vector3(h.x, -h.y, -h.z),
		c + Vector3(h.x, h.y, -h.z), c + Vector3(-h.x, h.y, -h.z),
		c + Vector3(-h.x, -h.y, h.z), c + Vector3(h.x, -h.y, h.z),
		c + Vector3(h.x, h.y, h.z), c + Vector3(-h.x, h.y, h.z)]
	for f: Array in [[0, 1, 2, 3], [5, 4, 7, 6], [4, 0, 3, 7], [1, 5, 6, 2], [3, 2, 6, 7], [4, 5, 1, 0]]:
		_poly(surface, [corners[f[0]], corners[f[1]], corners[f[2]], corners[f[3]]], center)


## A flat rectangle facing along Z (a lamp or plate on a bumper face).
func _rect_z(surface: int, center: Vector3, w: float, h: float, inside: Vector3, color: Color = Color.WHITE) -> void:
	var hx := w * 0.5
	var hy := h * 0.5
	_poly(surface, [
		center + Vector3(-hx, -hy, 0), center + Vector3(hx, -hy, 0),
		center + Vector3(hx, hy, 0), center + Vector3(-hx, hy, 0)], inside, color)


## Cylinder lying along X (a tyre). `side` is the outward direction.
func _cylinder_x(center: Vector3, radius: float, width: float, color: Color, side: float) -> void:
	var ring_a: Array = []
	var ring_b: Array = []
	for i: int in range(_WHEEL_SEGMENTS):
		var a := TAU * i / _WHEEL_SEGMENTS
		var yz := Vector3(0.0, sin(a) * radius, cos(a) * radius)
		ring_a.append(center + yz + Vector3(-width * 0.5, 0, 0))
		ring_b.append(center + yz + Vector3(width * 0.5, 0, 0))
	for i: int in range(_WHEEL_SEGMENTS):
		var j := (i + 1) % _WHEEL_SEGMENTS
		_poly(SURF_DETAIL, [ring_a[i], ring_a[j], ring_b[j], ring_b[i]], center, color)
	_poly(SURF_DETAIL, ring_a, center, color)
	_poly(SURF_DETAIL, ring_b, center, color)


## Flat disc facing sideways (`side` = +1 right, -1 left): a rim or a wheel arch.
func _disc_x(center: Vector3, radius: float, color: Color, side: float) -> void:
	var ring: Array = []
	for i: int in range(_WHEEL_SEGMENTS):
		var a := TAU * i / _WHEEL_SEGMENTS
		ring.append(center + Vector3(0.0, sin(a) * radius, cos(a) * radius))
	_poly(SURF_DETAIL, ring, center - Vector3(side, 0, 0), color)
