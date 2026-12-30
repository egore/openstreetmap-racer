class_name BridgeStructure
extends RefCounted

const RoadProfileScript := preload("res://scripts/road_profile.gd")

## Everything that holds a raised road up and keeps the car on it: the underside
## and fascia of the deck, parapets along its edges, piers where it stands well
## clear of the ground, and the physics bodies that make all of it solid.
##
## The ribbon builder lays the road surface and hands over the edges it drew; this
## builds what hangs under and beside them. The two cannot disagree about where
## the deck is, because the structure is derived from the very edge vertices the
## ribbon used.
##
## ── Bridges and embankments ──────────────────────────────────────────────────
## A BRIDGE deck is a slab with air beneath it, held up by piers. An approach
## ramp (the road climbing to meet a high bridge end) is an EMBANKMENT instead:
## the ground is solid down to the terrain, so its sides are skirted with a
## retaining wall and its collider fills the whole block. Otherwise the car could
## drive in underneath a ramp.
##
## A SKYWAY (RoadElevation's overhead plan) is a deck hung between buildings: it
## gets its slab and fascia but no piers, parapets or colliders, since the car
## only ever passes underneath.
##
## ── Colliders ────────────────────────────────────────────────────────────────
## One convex hull per ~8 m of deck, parapet and pier, all on a single
## StaticBody3D. A concave trimesh per bridge would have to be cooked, which is
## what the tile manager already traces as its hot spot for terrain; convex hulls
## cost nothing to build (the buildings use them for the same reason).

const STYLE_ROAD := 0
const STYLE_RAIL := 1
const STYLE_WATER := 2

const KIND_BRIDGE := 0
const KIND_EMBANKMENT := 1
const KIND_SKYWAY := 2

## A segment whose deck is lower than this above the ground gets no structure at
## all: it is flush enough that the terrain collider and the ribbon do the job.
const MIN_LIFT := 0.15

## Parapets are only worth having where there is something to fall off.
const PARAPET_MIN_LIFT := 0.6
const PARAPET_HEIGHT := 1.0
const PARAPET_WIDTH := 0.25

## Slab thickness of the deck, by carriageway width.
const THICKNESS_MIN := 0.4
const THICKNESS_MAX := 1.0

## Depth of the collider below the deck surface on a bridge.
const COLLIDER_DEPTH := 0.5

## Piers are spaced this far apart where the deck is at least PIER_MIN_HEIGHT above
## the ground.
const PIER_SPACING := 24.0
const PIER_MIN_HEIGHT := 1.5
const PIER_ALONG := 1.3

## How far a skirt or pier reaches below the terrain, so a slope never shows a gap.
const FOOTING := 0.4

const CONCRETE := Color(0.62, 0.61, 0.58)

static var _concrete: StandardMaterial3D = null


## Build the structure for the decks of one way.
##
## `decks` is an Array of { "left": Array[Vector3], "right": Array[Vector3],
## "lift": PackedFloat32Array } — the ribbon's edges (surface height included) and
## how far each station is above the ground. `ground_fn` is `func(x, z) -> float`
## (invalid: flat ground at 0). Returns null when nothing is raised enough to
## need a structure.
## `pier_allowed` is `func(xz: Vector2, radius: float) -> bool` (see
## RoadElevation.allows_pier); a pier it rejects moves on along the deck. Invalid:
## piers stand wherever the deck is high enough.
static func build(
		decks: Array, kind: int, ground_fn: Callable, style: int = STYLE_ROAD,
		pier_allowed: Callable = Callable()) -> Node3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_material(_material())
	var shapes: Array[PackedVector3Array] = []
	var since_pier := PIER_SPACING * 0.5
	var skin := RoadProfileScript.ROAD_Y

	for deck: Dictionary in decks:
		var left: Array = deck["left"]
		var right: Array = deck["right"]
		var lift: PackedFloat32Array = deck["lift"]
		for i: int in range(left.size() - 1):
			since_pier += _flat(left[i], left[i + 1]).length()
			var seg_lift := maxf(lift[i], lift[i + 1])
			if seg_lift < MIN_LIFT:
				continue
			var l0: Vector3 = left[i]
			var l1: Vector3 = left[i + 1]
			var r0: Vector3 = right[i]
			var r1: Vector3 = right[i + 1]
			var thick := clampf(
				THICKNESS_MIN + _flat(l0, r0).length() * 0.05, THICKNESS_MIN, THICKNESS_MAX)

			# The deck's top, under the skin the ribbon is drawn on.
			var drop := Vector3(0.0, skin, 0.0)
			var lt0 := l0 - drop
			var lt1 := l1 - drop
			var rt0 := r0 - drop
			var rt1 := r1 - drop

			if kind == KIND_SKYWAY:
				_underside(st, lt0, lt1, rt0, rt1, thick)
				continue
			if kind == KIND_BRIDGE:
				_underside(st, lt0, lt1, rt0, rt1, thick)
				var under := COLLIDER_DEPTH
				_shape_slab(shapes, l0, l1, r0, r1,
					l0.y - under, l1.y - under, r0.y - under, r1.y - under)
				if style != STYLE_WATER and since_pier >= PIER_SPACING \
						and _pier(st, shapes, lt0, lt1, rt0, rt1, thick, ground_fn, pier_allowed):
					since_pier = 0.0
			else:
				_skirts(st, lt0, lt1, rt0, rt1, ground_fn)
				_shape_slab(shapes, l0, l1, r0, r1,
					_foot(l0, ground_fn), _foot(l1, ground_fn),
					_foot(r0, ground_fn), _foot(r1, ground_fn))

			if style != STYLE_WATER and seg_lift >= PARAPET_MIN_LIFT:
				_parapet(st, shapes, lt0, lt1,
					_flat(rt0, lt0).normalized(), _flat(rt1, lt1).normalized())
				_parapet(st, shapes, rt0, rt1,
					_flat(lt0, rt0).normalized(), _flat(lt1, rt1).normalized())

	var mesh := st.commit()
	if shapes.is_empty() and mesh.get_surface_count() == 0:
		return null

	var root := Node3D.new()
	root.name = "Structure"
	if mesh.get_surface_count() > 0:
		var mi := MeshInstance3D.new()
		mi.name = "Body"
		mi.mesh = mesh
		root.add_child(mi)
	if shapes.is_empty():
		return root
	var body := StaticBody3D.new()
	body.name = "Collision"
	for points: PackedVector3Array in shapes:
		var shape := ConvexPolygonShape3D.new()
		shape.points = points
		var col := CollisionShape3D.new()
		col.shape = shape
		body.add_child(col)
	root.add_child(body)
	return root


# ─── Deck ────────────────────────────────────────────────────────────────────

static func _underside(
		st: SurfaceTool, lt0: Vector3, lt1: Vector3, rt0: Vector3, rt1: Vector3,
		thick: float) -> void:
	var drop := Vector3(0.0, thick, 0.0)
	var lb0 := lt0 - drop
	var lb1 := lt1 - drop
	var rb0 := rt0 - drop
	var rb1 := rt1 - drop
	PolygonUtils.add_quad_facing(st, lb0, lb1, rb1, rb0, Vector3.DOWN)
	# Fascia: the deck's edge face, seen from beside the bridge.
	var out_l := _flat(rt0, lt0).normalized()
	var out_r := -out_l
	PolygonUtils.add_quad_facing(st, lt0, lt1, lb1, lb0, out_l)
	PolygonUtils.add_quad_facing(st, rt0, rt1, rb1, rb0, out_r)


## The retaining wall on each side of an embankment, from the deck edge down to
## the terrain.
static func _skirts(
		st: SurfaceTool, lt0: Vector3, lt1: Vector3, rt0: Vector3, rt1: Vector3,
		ground_fn: Callable) -> void:
	var out_l := _flat(rt0, lt0).normalized()
	var lb0 := Vector3(lt0.x, _foot(lt0, ground_fn), lt0.z)
	var lb1 := Vector3(lt1.x, _foot(lt1, ground_fn), lt1.z)
	var rb0 := Vector3(rt0.x, _foot(rt0, ground_fn), rt0.z)
	var rb1 := Vector3(rt1.x, _foot(rt1, ground_fn), rt1.z)
	PolygonUtils.add_quad_facing(st, lt0, lt1, lb1, lb0, out_l)
	PolygonUtils.add_quad_facing(st, rt0, rt1, rb1, rb0, -out_l)


# ─── Parapets ────────────────────────────────────────────────────────────────

## A low wall along one edge of the deck. `edge0`/`edge1` are the deck-top points
## on that edge and `inward0`/`inward1` the flat unit vectors from them toward the
## middle of the deck, which is the side the wall's thickness is laid on.
static func _parapet(
		st: SurfaceTool, shapes: Array[PackedVector3Array],
		edge0: Vector3, edge1: Vector3, inward0: Vector3, inward1: Vector3) -> void:
	var rise := Vector3(0.0, PARAPET_HEIGHT, 0.0)
	var i0 := edge0 + inward0 * PARAPET_WIDTH
	var i1 := edge1 + inward1 * PARAPET_WIDTH
	PolygonUtils.add_quad_facing(st, edge0 + rise, edge1 + rise, i1 + rise, i0 + rise, Vector3.UP)
	PolygonUtils.add_quad_facing(st, edge0, edge1, edge1 + rise, edge0 + rise, -inward0)
	PolygonUtils.add_quad_facing(st, i0, i1, i1 + rise, i0 + rise, inward0)
	shapes.append(PackedVector3Array([
		edge0, edge1, i0, i1, edge0 + rise, edge1 + rise, i0 + rise, i1 + rise]))


# ─── Piers ───────────────────────────────────────────────────────────────────

## One pier under the middle of a segment, when the deck is high enough off the
## ground to need it. Returns whether one was placed.
static func _pier(
		st: SurfaceTool, shapes: Array[PackedVector3Array],
		lt0: Vector3, lt1: Vector3, rt0: Vector3, rt1: Vector3,
		thick: float, ground_fn: Callable, pier_allowed: Callable = Callable()) -> bool:
	var centre := (lt0 + lt1 + rt0 + rt1) * 0.25
	var ground := _ground(centre, ground_fn)
	var underside := centre.y - thick
	if underside - ground < PIER_MIN_HEIGHT:
		return false
	var across := _flat((rt0 + rt1) * 0.5, (lt0 + lt1) * 0.5)
	var width := across.length()
	if width < 0.1:
		return false
	across = across / width
	var along := _flat((lt1 + rt1) * 0.5, (lt0 + rt0) * 0.5).normalized()
	var half_across := across * clampf(width * 0.22, 0.4, 1.75)
	var half_along := along * (PIER_ALONG * 0.5)
	# A pier never stands in a street or on a railway below; the next segment
	# along the deck tries again.
	if pier_allowed.is_valid() and not pier_allowed.call(
			Vector2(centre.x, centre.z), (half_across + half_along).length()):
		return false
	var middle := Vector3(centre.x, 0.0, centre.z)
	var bottom := ground - FOOTING
	var top := underside + 0.05
	var ring: Array[Vector3] = [
		middle - half_across - half_along, middle - half_across + half_along,
		middle + half_across + half_along, middle + half_across - half_along]
	var pts := PackedVector3Array()
	for c: Vector3 in ring:
		pts.append(Vector3(c.x, bottom, c.z))
	for c: Vector3 in ring:
		pts.append(Vector3(c.x, top, c.z))
	for k: int in range(4):
		var n := (k + 1) % 4
		var outward := ((ring[k] + ring[n]) * 0.5 - middle).normalized()
		PolygonUtils.add_quad_facing(
			st,
			Vector3(ring[k].x, bottom, ring[k].z), Vector3(ring[n].x, bottom, ring[n].z),
			Vector3(ring[n].x, top, ring[n].z), Vector3(ring[k].x, top, ring[k].z),
			outward)
	shapes.append(pts)
	return true


# ─── Colliders ───────────────────────────────────────────────────────────────

## A slab from the deck surface (l0 l1 r0 r1) down to the given height under each
## corner.
static func _shape_slab(
		shapes: Array[PackedVector3Array],
		l0: Vector3, l1: Vector3, r0: Vector3, r1: Vector3,
		bl0: float, bl1: float, br0: float, br1: float) -> void:
	shapes.append(PackedVector3Array([
		l0, l1, r0, r1,
		Vector3(l0.x, minf(bl0, l0.y - 0.2), l0.z),
		Vector3(l1.x, minf(bl1, l1.y - 0.2), l1.z),
		Vector3(r0.x, minf(br0, r0.y - 0.2), r0.z),
		Vector3(r1.x, minf(br1, r1.y - 0.2), r1.z)]))


# ─── Helpers ─────────────────────────────────────────────────────────────────

static func _flat(a: Vector3, b: Vector3) -> Vector3:
	return Vector3(a.x - b.x, 0.0, a.z - b.z)


static func _ground(p: Vector3, ground_fn: Callable) -> float:
	return ground_fn.call(p.x, p.z) if ground_fn.is_valid() else 0.0


## Height a skirt or footing reaches down to under `p`.
static func _foot(p: Vector3, ground_fn: Callable) -> float:
	return _ground(p, ground_fn) - FOOTING


static func _material() -> StandardMaterial3D:
	if _concrete == null:
		_concrete = StandardMaterial3D.new()
		_concrete.albedo_color = CONCRETE
		_concrete.roughness = 0.92
	return _concrete
