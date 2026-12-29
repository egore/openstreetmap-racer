class_name BridgeProfile
extends RefCounted

## The vertical line of an elevated road: how high its surface runs at every
## station along it.
##
## Pure maths, no scene tree. RoadElevation decides WHAT a bridge has to clear and
## where it is anchored; this solves the deck line from those answers, so the
## rules can be tested exactly without building a mesh.
##
## The result is the LOWEST line that
##   * starts and ends at the heights it is anchored to,
##   * never climbs or falls steeper than `max_grade`, and
##   * stays at or above `ground + clearance` wherever the grade allows it.
##
## Lowest, because a bridge only needs to be as high as the thing it crosses. A
## 12 m footbridge over a ditch therefore stays nearly flat (it cannot rise more
## than ~0.4 m at 6 %), while a long viaduct climbs onto a plateau and stays there.
## Where the grade does not allow the full clearance, the line falls short of it
## rather than turning into a ramp nobody could drive.

## Steepest a deck may climb or fall (rise / run). A road is built to 6-8 %.
const MAX_GRADE := 0.06

## Passes of [1 2 1] smoothing, which take the kinks off the foot and crest of a
## ramp so it reads as a vertical curve rather than a tent.
const SMOOTH_PASSES := 2

## Distance along the way at each station, ascending.
var stations := PackedFloat32Array()
## Absolute surface height (metres) at each station. This is the road surface
## before the ribbon's own ROAD_Y skin is added.
var heights := PackedFloat32Array()


## Solve a deck line.
##
## `ground` and `clearance` hold, per station, the terrain height and how far
## above it the deck should run. `start_height` / `end_height` are the absolute
## heights at the first and last station (the ground for a plain bridge, or the
## top of an approach ramp). `pins` maps a station index to a height the deck must
## be at there, which is how a junction in the middle of a bridge keeps the deck
## on the ground where its cap is draped.
static func solve(
		stations_in: PackedFloat32Array, ground: PackedFloat32Array,
		clearance: PackedFloat32Array, start_height: float, end_height: float,
		pins: Dictionary = {}, max_grade: float = MAX_GRADE) -> BridgeProfile:
	var out := BridgeProfile.new()
	var n := stations_in.size()
	out.stations = stations_in.duplicate()
	out.heights.resize(n)
	if n == 0:
		return out
	if n == 1:
		out.heights[0] = start_height
		return out

	var last := n - 1
	var s0 := stations_in[0]
	var s_end := stations_in[last]

	# The lowest the deck is asked to be at each station, held back to what the
	# grade can reach from the anchors and pins. A floor nobody can climb to would
	# otherwise drag the whole line up to a height the ends cannot meet.
	var floor_h := PackedFloat32Array()
	floor_h.resize(n)
	for i: int in range(n):
		var s := stations_in[i]
		var reach := minf(
			start_height + max_grade * (s - s0),
			end_height + max_grade * (s_end - s))
		for p: int in pins:
			reach = minf(reach, float(pins[p]) + max_grade * absf(s - stations_in[p]))
		floor_h[i] = minf(ground[i] + clearance[i], reach)
	floor_h[0] = start_height
	floor_h[last] = end_height
	for p: int in pins:
		floor_h[p] = float(pins[p])

	# Lowest line at or above the floors that never changes faster than the grade:
	# one sweep each way is exact.
	var rising := floor_h.duplicate()
	for i: int in range(1, n):
		rising[i] = maxf(rising[i], rising[i - 1] - max_grade * (stations_in[i] - stations_in[i - 1]))
	var falling := floor_h.duplicate()
	for i: int in range(last - 1, -1, -1):
		falling[i] = maxf(falling[i], falling[i + 1] - max_grade * (stations_in[i + 1] - stations_in[i]))
	var h := PackedFloat32Array()
	h.resize(n)
	for i: int in range(n):
		h[i] = maxf(rising[i], falling[i])

	for _pass: int in range(SMOOTH_PASSES):
		var next := h.duplicate()
		for i: int in range(1, last):
			if pins.has(i):
				continue
			next[i] = 0.25 * h[i - 1] + 0.5 * h[i] + 0.25 * h[i + 1]
		h = next
	# Smoothing rounds a crest down; the floors are what the deck is for.
	for i: int in range(n):
		h[i] = maxf(h[i], floor_h[i])
	h[0] = start_height
	h[last] = end_height
	for p: int in pins:
		h[p] = float(pins[p])

	out.heights = h
	return out


## Surface height at distance `s` along the way, linear between stations and
## held at the first/last height outside them.
func height_at(s: float) -> float:
	var n := stations.size()
	if n == 0:
		return 0.0
	if s <= stations[0]:
		return heights[0]
	if s >= stations[n - 1]:
		return heights[n - 1]
	var i := _interval(s)
	var span := stations[i + 1] - stations[i]
	if span <= 0.0:
		return heights[i]
	return lerpf(heights[i], heights[i + 1], (s - stations[i]) / span)


## Rise over run at `s`.
func grade_at(s: float) -> float:
	var n := stations.size()
	if n < 2:
		return 0.0
	var i := _interval(clampf(s, stations[0], stations[n - 1]))
	var span := stations[i + 1] - stations[i]
	return (heights[i + 1] - heights[i]) / span if span > 0.0 else 0.0


## Index of the station interval containing `s` (binary search).
func _interval(s: float) -> int:
	var lo := 0
	var hi := stations.size() - 2
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		if stations[mid] <= s:
			lo = mid
		else:
			hi = mid - 1
	return lo


## Highest surface height anywhere on the line.
func peak() -> float:
	var best := -INF
	for h: float in heights:
		best = maxf(best, h)
	return best
