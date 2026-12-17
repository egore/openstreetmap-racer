class_name TrafficRoute
extends RefCounted

## The line one AI car is following: a polyline resampled at a constant step, so
## "where am I / where is the road 12 m ahead / how sharp is it there" are array
## lookups rather than polyline walks. Built once per road hand-off, then read
## every physics frame by the car, so everything here is allocation-free.
##
## Curvature is precomputed per point (unsigned, 1/m) over a window wide enough
## to ignore single-vertex jitter in the OSM data but still see a real corner.

const SPACING := 1.0
## Half-width, in samples, of the window over which heading change is measured.
const _CURVATURE_WINDOW := 3

var points: PackedVector3Array = PackedVector3Array()
var kappa: PackedFloat32Array = PackedFloat32Array()
## Exact distance between consecutive points (the requested spacing, nudged so the
## route divides evenly).
var step: float = SPACING
var length: float = 0.0


static func from_polyline(poly: PackedVector3Array, spacing: float = SPACING) -> TrafficRoute:
	var r := TrafficRoute.new()
	if poly.size() < 2:
		return r
	r.points = TrafficLane.resample(poly, spacing)
	if r.points.size() < 2:
		r.points = PackedVector3Array()
		return r
	r.length = TrafficLane.xz_length(r.points)
	r.step = r.length / (r.points.size() - 1)
	r._compute_curvature()
	return r


func is_empty() -> bool:
	return points.size() < 2


func _compute_curvature() -> void:
	var n := points.size()
	kappa.resize(n)
	var w := _CURVATURE_WINDOW
	for i: int in range(n):
		var a := points[maxi(i - w, 0)]
		var b := points[i]
		var c := points[mini(i + w, n - 1)]
		var d1 := Vector2(b.x - a.x, b.z - a.z)
		var d2 := Vector2(c.x - b.x, c.z - b.z)
		if d1.length_squared() < 0.0001 or d2.length_squared() < 0.0001:
			kappa[i] = 0.0
			continue
		var span := (d1.length() + d2.length()) * 0.5
		kappa[i] = absf(d1.angle_to(d2)) / maxf(span, 0.01)


func pos_at(s: float) -> Vector3:
	if points.is_empty():
		return Vector3.ZERO
	var f := clampf(s, 0.0, length) / step
	var i := mini(int(f), points.size() - 2)
	if i < 0:
		return points[0]
	return points[i].lerp(points[i + 1], f - i)


## 3D unit tangent (carries the grade) at `s`.
func dir_at(s: float) -> Vector3:
	if points.size() < 2:
		return Vector3.ZERO
	var i := mini(int(clampf(s, 0.0, length) / step), points.size() - 2)
	var d := points[i + 1] - points[i]
	return d.normalized() if d.length_squared() > 0.000001 else Vector3.ZERO


## Rise over ground run at `s`.
func grade_at(s: float) -> float:
	var d := dir_at(s)
	var run := Vector2(d.x, d.z).length()
	return d.y / run if run > 0.0001 else 0.0


func curvature_at(s: float) -> float:
	if kappa.is_empty():
		return 0.0
	var i := clampi(roundi(s / step), 0, kappa.size() - 1)
	return kappa[i]


## Arc length of the point on the route nearest `p` (ground plane). Only looks
## from `back` metres behind `hint` to `ahead` metres in front of it: a route that
## loops back close to itself (a roundabout, a hairpin) then can't make the car
## believe it has jumped to the far side. If nothing in that window is near, falls
## back to a full search so a car knocked far off-line still finds the road.
func project(p: Vector3, hint: float, back: float = 4.0, ahead: float = 16.0) -> float:
	if points.size() < 2:
		return 0.0
	var lo := maxi(int((hint - back) / step), 0)
	var hi := mini(int((hint + ahead) / step) + 1, points.size() - 2)
	var best := _project_range(p, lo, hi)
	if best[1] > 36.0 and (lo > 0 or hi < points.size() - 2):
		best = _project_range(p, 0, points.size() - 2)
	return best[0]


## Returns [arc length, squared ground distance] for the best segment in [lo, hi].
func _project_range(p: Vector3, lo: int, hi: int) -> Array[float]:
	var best_s := 0.0
	var best_d2 := INF
	for i: int in range(lo, hi + 1):
		var a := points[i]
		var b := points[i + 1]
		var abx := b.x - a.x
		var abz := b.z - a.z
		var len2 := abx * abx + abz * abz
		var t := 0.0
		if len2 > 0.000001:
			t = clampf(((p.x - a.x) * abx + (p.z - a.z) * abz) / len2, 0.0, 1.0)
		var dx := p.x - (a.x + abx * t)
		var dz := p.z - (a.z + abz * t)
		var d2 := dx * dx + dz * dz
		if d2 < best_d2:
			best_d2 = d2
			best_s = (i + t) * step
	return [best_s, best_d2]


## Signed ground distance of `p` from the route near arc length `s`: positive when
## `p` lies to the driver's right of the direction of travel.
func lateral_offset(p: Vector3, s: float) -> float:
	var q := pos_at(s)
	var d := dir_at(s)
	var right := Vector3(d.x, 0.0, d.z).cross(Vector3.UP)
	if right.length_squared() < 0.0001:
		return 0.0
	return (p - q).dot(right.normalized())
