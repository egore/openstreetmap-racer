class_name Transmission
extends RefCounted

## Computes which gear a car is in based on its current forward speed.
##
## This is a pure data/logic helper with no knowledge of the physics body or the
## HUD — the car owns one of these and asks it "what gear am I in at X km/h?".
## Keeping it standalone makes the gear curve easy to tune and unit-test, and
## means the sound system can later read the same gear/RPM data without touching
## the physics code.
##
## Gear numbering convention used throughout the project:
##   -1 = reverse
##    0 = neutral (stationary / coasting through the clutch zone)
##  1..N = forward gears (N = forward_gear_count, default FORWARD_GEAR_COUNT)

## Default number of forward gears. A real car layout: 6 forward + 1 reverse.
const FORWARD_GEAR_COUNT := 6

## Special gear indices so callers don't pass around magic numbers.
const GEAR_REVERSE := -1
const GEAR_NEUTRAL := 0

## How much "taller" each successive gear is than the previous one. A real
## gearbox spaces ratios geometrically: 1st covers a narrow speed band for snappy
## launches, and each higher gear stretches over a wider band. A value of 1.0
## would give evenly-sized bands; >1.0 makes the lower gears progressively
## shorter and the top gears longer, which is what gives that familiar
## "quick through the low gears, long pull in top" feel.
var gear_spacing: float = 1.15

## Below this speed (km/h) the car is treated as in neutral so the HUD shows "N"
## instead of flickering into 1st while sitting still.
var neutral_speed_threshold: float = 1.0

## Number of forward gears in use: FORWARD_GEAR_COUNT, or as many as the ratios
## given to set_gear_ratios().
var forward_gear_count: int = FORWARD_GEAR_COUNT

## Real gearbox ratios, 1st gear first, or empty for the geometric default.
var _gear_ratios: PackedFloat32Array = PackedFloat32Array()

## Upper speed boundary (km/h) of each forward gear, index 0 = 1st gear.
## Built once from max_speed; the last entry always equals max_speed.
var _upshift_points: PackedFloat32Array = PackedFloat32Array()

## The max forward speed (km/h) the bands were built for, so we can rebuild lazily
## if the car's max_speed is retuned at runtime.
var _built_for_max_speed: float = -1.0


## Recomputes the per-gear speed bands for the given top speed (km/h).
##
## The boundaries follow a geometric progression: the width of gear i is
## proportional to gear_spacing^i. We normalise those widths so the cumulative
## sum of all six lands exactly on max_speed_kmh, guaranteeing 6th gear tops out
## at the car's real maximum with no gaps or overlap.
##
## With gear ratios from set_gear_ratios() the bands come from the gearbox
## instead: every gear runs to the same redline, so the top of gear i is
## max_speed * top_ratio / ratio_i and the top gear still ends at max_speed.
func build_for_max_speed(max_speed_kmh: float) -> void:
	_built_for_max_speed = max_speed_kmh
	_upshift_points.resize(forward_gear_count)
	if not _gear_ratios.is_empty():
		var top_ratio := _gear_ratios[forward_gear_count - 1]
		for i: int in forward_gear_count:
			_upshift_points[i] = max_speed_kmh * top_ratio / _gear_ratios[i]
		return

	# Relative width of each gear band, e.g. [1, 1.28, 1.64, ...].
	var weights := PackedFloat32Array()
	weights.resize(forward_gear_count)
	var total_weight := 0.0
	for i: int in forward_gear_count:
		var w: float = pow(gear_spacing, float(i))
		weights[i] = w
		total_weight += w

	# Convert widths into cumulative upper-speed boundaries scaled to max_speed.
	var cumulative := 0.0
	for i: int in forward_gear_count:
		cumulative += weights[i]
		_upshift_points[i] = max_speed_kmh * (cumulative / total_weight)


## Use a real gearbox's ratios (1st gear first, each smaller than the one before)
## for the gear bands, and as many forward gears as there are ratios. Fewer than
## two ratios, or ratios that do not fall gear by gear, restore the geometric
## default with FORWARD_GEAR_COUNT gears.
func set_gear_ratios(ratios: PackedFloat32Array) -> void:
	var valid := ratios.size() >= 2
	for i: int in range(1, ratios.size()):
		if ratios[i] <= 0.0 or ratios[i] >= ratios[i - 1]:
			valid = false
	_gear_ratios = ratios.duplicate() if valid else PackedFloat32Array()
	forward_gear_count = _gear_ratios.size() if valid else FORWARD_GEAR_COUNT
	# Rebuild on the next query.
	_built_for_max_speed = -1.0


## Returns the current gear for a signed forward speed (km/h).
##   forward_speed_kmh > 0 -> moving forward, returns 1..forward_gear_count
##   forward_speed_kmh < 0 -> moving backward, returns GEAR_REVERSE
##   |forward_speed_kmh| below the neutral threshold -> GEAR_NEUTRAL
##
## max_speed_kmh is passed in so the car remains the single source of truth for
## its top speed; the bands are rebuilt automatically if it has changed.
func gear_for_speed(forward_speed_kmh: float, max_speed_kmh: float) -> int:
	if not is_equal_approx(max_speed_kmh, _built_for_max_speed):
		build_for_max_speed(max_speed_kmh)

	if forward_speed_kmh <= -neutral_speed_threshold:
		return GEAR_REVERSE
	if forward_speed_kmh < neutral_speed_threshold:
		return GEAR_NEUTRAL

	# Find the first gear whose upper boundary the speed has not yet exceeded.
	for i: int in forward_gear_count:
		if forward_speed_kmh <= _upshift_points[i]:
			return i + 1
	return forward_gear_count


## Returns 0..1 indicating how far through the current gear band the car
## is.  0 = bottom of the gear (just shifted in), 1 = top (about to
## upshift).  Used by the engine sound to set pitch.  Returns 0 in neutral
## or reverse.
func gear_ratio_for_speed(forward_speed_kmh: float, max_speed_kmh: float) -> float:
	var gear := gear_for_speed(forward_speed_kmh, max_speed_kmh)
	if gear <= GEAR_NEUTRAL:
		return 0.0
	# Lower bound of this gear band (0 for 1st, else previous gear's upper).
	var lower := 0.0
	if gear >= 2:
		lower = _upshift_points[gear - 2]
	var upper := _upshift_points[gear - 1]
	if upper <= lower:
		return 0.0
	return clampf((forward_speed_kmh - lower) / (upper - lower), 0.0, 1.0)


## Human-readable label for a gear index, for the HUD ("R", "N", "1".."6").
static func gear_label(gear: int) -> String:
	if gear == GEAR_REVERSE:
		return "R"
	if gear == GEAR_NEUTRAL:
		return "N"
	return str(gear)
