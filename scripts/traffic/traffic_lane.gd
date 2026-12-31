class_name TrafficLane
extends RefCounted

## Pure geometry for turning an OSM road centreline into the line a car actually
## drives: shifted into its lane, rounded off, and joined to the next road through
## a smooth turn. No scene tree, no physics.
##
## The old traffic cars chased a point on the raw centreline, so every polyline
## kink was a steering step and every junction was a jump in the target between
## two unrelated roads. That is where the wobble came from. Here the car instead
## gets one continuous, G1-smooth line (current lane, junction fillet, next lane)
## whose curvature is known, so it can steer smoothly and slow down for corners.

## Chaikin passes used to round the corners of a lane. Two passes turn the
## polygonal approximation of a curve that OSM mappers draw into something with a
## sane, near-constant curvature while leaving long straights untouched.
const SMOOTHING_PASSES := 2
## Turning radius (m) used when rounding a junction. Tighter than a car can
## actually manage would just be overshot; this is roughly a city-street corner.
const JUNCTION_RADIUS := 7.0
## A road is never trimmed by more than this share of its length for a junction
## fillet, so a short connecting stub still leaves something to drive on.
const MAX_TRIM_SHARE := 0.45
## Length (m) over which a lane slides sideways to meet the lane of the road it
## joins, and the spacing (m) of the points that shape the slide. A road never
## spends more than half its length on either end's slide.
const LANE_SLIDE := 15.0
const SLIDE_STEP := 1.5


static func xz_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i: int in range(points.size() - 1):
		total += _xz(points[i], points[i + 1])
	return total


static func _xz(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


## Flat (XZ) unit direction of the polyline's first segment with real length, or
## ZERO for a degenerate line.
static func start_direction(points: PackedVector3Array) -> Vector3:
	for i: int in range(points.size() - 1):
		var d := points[i + 1] - points[i]
		d.y = 0.0
		if d.length_squared() > 0.0001:
			return d.normalized()
	return Vector3.ZERO


static func end_direction(points: PackedVector3Array) -> Vector3:
	for i: int in range(points.size() - 1, 0, -1):
		var d := points[i] - points[i - 1]
		d.y = 0.0
		if d.length_squared() > 0.0001:
			return d.normalized()
	return Vector3.ZERO


## The polyline shifted `offset` metres to the driver's right (a negative value
## goes left), with mitred joins so the shifted line stays parallel around bends.
## The shift is purely horizontal so the road's height is preserved.
static func offset_polyline(points: PackedVector3Array, offset: float) -> PackedVector3Array:
	if points.size() < 2 or absf(offset) < 0.0001:
		return points
	var offsets := PackedFloat32Array()
	offsets.resize(points.size())
	offsets.fill(offset)
	return _shift(points, offsets)


## Like `offset_polyline`, but the lane starts `start_offset` to the right and ends
## `end_offset` to the right, sliding to `offset` along an S-curve over the first
## and last `slide` metres. This is how a lane on a one-way road moves into the
## lane of the two-way road it runs on to, so the two carriageways of a fork do not
## share a lane where they meet.
static func sliding_offset_polyline(
		points: PackedVector3Array, offset: float, start_offset: float, end_offset: float,
		slide: float = LANE_SLIDE) -> PackedVector3Array:
	var total := xz_length(points)
	var run := minf(slide, total * 0.5)
	if points.size() < 2 or run < 0.5 \
			or (is_equal_approx(start_offset, offset) and is_equal_approx(end_offset, offset)):
		return offset_polyline(points, offset)
	var dense := PackedVector3Array()
	var offsets := PackedFloat32Array()
	var along := 0.0
	for i: int in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg := _xz(a, b)
		if i == 0:
			dense.append(a)
			offsets.append(_slid_offset(0.0, total, run, offset, start_offset, end_offset))
		# Cut every segment at the ends of both slides, and every SLIDE_STEP inside them.
		var cuts: Array[float] = []
		for edge: float in [0.0, run, total - run, total]:
			if edge > along + 0.001 and edge < along + seg - 0.001:
				cuts.append(edge - along)
		var steps := ceili(seg / SLIDE_STEP)
		for k: int in range(1, steps):
			var at := seg * k / steps
			var s := along + at
			if s < run or s > total - run:
				cuts.append(at)
		cuts.sort()
		cuts.append(seg)
		var last := -1.0
		for at: float in cuts:
			if at - last < 0.001:
				continue
			last = at
			dense.append(a.lerp(b, at / seg) if seg > 0.0001 else b)
			offsets.append(_slid_offset(along + at, total, run, offset, start_offset, end_offset))
		along += seg
	return _shift(dense, offsets)


static func _slid_offset(s: float, total: float, run: float, offset: float, start_offset: float, end_offset: float) -> float:
	if s < run:
		return lerpf(start_offset, offset, smoothstep(0.0, run, s))
	if s > total - run:
		return lerpf(end_offset, offset, smoothstep(0.0, run, total - s))
	return offset


## The polyline with every point shifted its own distance to the driver's right.
static func _shift(points: PackedVector3Array, offsets: PackedFloat32Array) -> PackedVector3Array:
	var n := points.size()
	var dirs: Array[Vector3] = []
	for i: int in range(n - 1):
		var d := points[i + 1] - points[i]
		d.y = 0.0
		dirs.append(d.normalized() if d.length_squared() > 0.0001 else Vector3.ZERO)
	# Degenerate (zero-length) segments borrow a neighbour's direction.
	for i: int in range(dirs.size()):
		if dirs[i] == Vector3.ZERO:
			dirs[i] = dirs[i - 1] if i > 0 else Vector3.ZERO
	for i: int in range(dirs.size() - 1, -1, -1):
		if dirs[i] == Vector3.ZERO and i + 1 < dirs.size():
			dirs[i] = dirs[i + 1]
	var out := PackedVector3Array()
	out.resize(n)
	for i: int in range(n):
		var d_prev: Vector3 = dirs[maxi(i - 1, 0)]
		var d_next: Vector3 = dirs[mini(i, dirs.size() - 1)]
		var r_prev := d_prev.cross(Vector3.UP)
		var r_next := d_next.cross(Vector3.UP)
		var miter := r_prev + r_next
		var shift: Vector3
		if miter.length_squared() < 0.0001:
			shift = r_next * offsets[i]
		else:
			miter = miter.normalized()
			# Shift along the miter by offset / cos(half angle), capped so a
			# hairpin can't throw the lane metres off the road.
			var scale := 1.0 / maxf(miter.dot(r_next), 0.5)
			shift = miter * offsets[i] * scale
		out[i] = points[i] + shift
	return out


## Chaikin corner cutting, keeping both end points exactly where they are.
static func smooth(points: PackedVector3Array, passes: int = SMOOTHING_PASSES) -> PackedVector3Array:
	var cur := points
	for _p: int in range(passes):
		if cur.size() < 3:
			break
		var next := PackedVector3Array()
		next.append(cur[0])
		for i: int in range(cur.size() - 1):
			var a := cur[i]
			var b := cur[i + 1]
			if i > 0:
				next.append(a.lerp(b, 0.25))
			if i < cur.size() - 2:
				next.append(a.lerp(b, 0.75))
		next.append(cur[cur.size() - 1])
		cur = next
	return cur


## Remove `from_start` metres off the front and `from_end` off the back (measured
## on the ground). Always leaves at least a sliver so callers never get an empty
## line back from a short road.
static func trim(points: PackedVector3Array, from_start: float, from_end: float) -> PackedVector3Array:
	var total := xz_length(points)
	if points.size() < 2 or total <= 0.0:
		return points
	var a := clampf(from_start, 0.0, total * 0.95)
	var b := clampf(total - from_end, a + 0.01, total)
	var out := PackedVector3Array()
	out.append(point_at(points, a))
	var travelled := 0.0
	for i: int in range(points.size() - 1):
		travelled += _xz(points[i], points[i + 1])
		if travelled > a + 0.001 and travelled < b - 0.001:
			out.append(points[i + 1])
	out.append(point_at(points, b))
	return out


## The point `dist` metres along the polyline (ground distance), clamped to it.
static func point_at(points: PackedVector3Array, dist: float) -> Vector3:
	if points.is_empty():
		return Vector3.ZERO
	if dist <= 0.0 or points.size() == 1:
		return points[0]
	var remaining := dist
	for i: int in range(points.size() - 1):
		var seg := _xz(points[i], points[i + 1])
		if remaining <= seg:
			if seg <= 0.0001:
				return points[i + 1]
			return points[i].lerp(points[i + 1], remaining / seg)
		remaining -= seg
	return points[points.size() - 1]


## A point on the lane `offset` metres right of the centreline at `dist` along it.
static func point_on_lane(points: PackedVector3Array, dist: float, offset: float) -> Vector3:
	var pos := point_at(points, dist)
	if absf(offset) < 0.0001:
		return pos
	var ahead := point_at(points, dist + 1.0)
	var d := ahead - pos
	d.y = 0.0
	if d.length_squared() < 0.0001:
		d = pos - point_at(points, maxf(dist - 1.0, 0.0))
		d.y = 0.0
	if d.length_squared() < 0.0001:
		return pos
	return pos + d.normalized().cross(Vector3.UP) * offset


## Re-space a polyline at (almost exactly) `spacing` metres, so a position along
## it is an array lookup. The spacing is nudged so every step is identical and
## both end points are kept. Returns the points; the step is length / (count - 1).
static func resample(points: PackedVector3Array, spacing: float) -> PackedVector3Array:
	var total := xz_length(points)
	var out := PackedVector3Array()
	if points.size() < 2 or total <= 0.0001:
		out.append(points[0] if points.size() > 0 else Vector3.ZERO)
		return out
	var steps := maxi(1, ceili(total / spacing))
	var step := total / steps
	var seg := 0
	var seg_start := 0.0
	var seg_len := _xz(points[0], points[1])
	for k: int in range(steps + 1):
		var want := k * step
		while seg < points.size() - 2 and want > seg_start + seg_len:
			seg_start += seg_len
			seg += 1
			seg_len = _xz(points[seg], points[seg + 1])
		var t := 1.0 if seg_len <= 0.0001 else clampf((want - seg_start) / seg_len, 0.0, 1.0)
		out.append(points[seg].lerp(points[seg + 1], t))
	return out


## Distance to trim from each road so a turn of the angle between `dir_in` and
## `dir_out` can be rounded with `radius`: the tangent length of a fillet arc.
static func fillet_trim(dir_in: Vector3, dir_out: Vector3, radius: float = JUNCTION_RADIUS) -> float:
	if dir_in == Vector3.ZERO or dir_out == Vector3.ZERO:
		return 0.0
	var angle := acos(clampf(dir_in.dot(dir_out), -1.0, 1.0))
	if angle < 0.05:
		return 0.0
	# A hairpin has an unbounded tangent length; treat anything past ~150 deg as 150.
	return radius * tan(minf(angle, 2.6) * 0.5)


## Smooth joining curve (cubic Hermite) from `p0` heading `d0` to `p1` heading
## `d1`, as `steps` points strictly after p0 up to and including p1. Heights are
## interpolated linearly.
static func connector(p0: Vector3, d0: Vector3, p1: Vector3, d1: Vector3, steps: int = 8) -> PackedVector3Array:
	var out := PackedVector3Array()
	var chord := _xz(p0, p1)
	if chord < 0.05 or d0 == Vector3.ZERO or d1 == Vector3.ZERO:
		out.append(p1)
		return out
	var m0 := d0 * chord
	var m1 := d1 * chord
	for k: int in range(1, steps + 1):
		var t := float(k) / steps
		var t2 := t * t
		var t3 := t2 * t
		var h00 := 2.0 * t3 - 3.0 * t2 + 1.0
		var h10 := t3 - 2.0 * t2 + t
		var h01 := -2.0 * t3 + 3.0 * t2
		var h11 := t3 - t2
		var p := p0 * h00 + m0 * h10 + p1 * h01 + m1 * h11
		p.y = lerpf(p0.y, p1.y, t)
		out.append(p)
	return out
