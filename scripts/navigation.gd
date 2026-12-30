extends CanvasLayer

## Turn-by-turn directions along a planned route (SprintRoute points).
##
## Turns come from the route's geometry: wherever its direction changes by more
## than TURN_MIN_ANGLE, the driver is told to bear, turn or turn sharply left or
## right, or to make a U-turn, and when the street changes, which street to turn
## onto. The instruction at the top of the screen counts down the distance to
## the next turn and announces the arrival. Used for free-drive destinations
## (optional, ignorable) and for checkpoint sprints (the course to hold).

const Units := preload("res://scripts/units.gd")
const InterfaceTheme := preload("res://scripts/interface_theme.gd")

## Top of the instruction line, in pixels from the top of the screen: below the
## timed runs' clock panel (RunHud, which ends at ~100 px) and above their split
## times (from 188 px).
const INSTRUCTION_TOP := 112

## Smallest change of direction (degrees) announced as a turn.
const TURN_MIN_ANGLE := 25.0
## Below this a turn is "bear left/right", above SHARP_ANGLE "turn sharp", above
## U_TURN_ANGLE a U-turn. A plain street corner (~90 degrees) is a "turn".
const BEAR_MAX_ANGLE := 40.0
const SHARP_ANGLE := 120.0
const U_TURN_ANGLE := 160.0
## Turns closer together than this (m) are one manoeuvre.
const MIN_TURN_SPACING := 40.0
## How far (m) the route is looked along behind and ahead of a point to measure
## its turn, so a curve drawn as many short segments reads as one turn while two
## corners a block apart stay two turns.
const LOOK_DISTANCE := 20.0
## Distance (m) before the finish at which the driver has arrived.
const ARRIVAL_DISTANCE := 25.0
## A turn this close behind the car (m) is still announced, so the instruction
## does not skip ahead while the car is in the middle of turning.
const TURN_PASSED_MARGIN := 8.0

## True once the car is within ARRIVAL_DISTANCE of the end of the route.
var arrived: bool = false

var _points := PackedVector3Array()
## Driving distance (m) from the start to each point.
var _along := PackedFloat32Array()
## { "dist": float, "text": String } per turn, in driving order.
var _turns: Array[Dictionary] = []
var _label: Label
var _active: bool = false


func _ready() -> void:
	# Styled like the HUD's other centre-top call-outs (RunHud's split times).
	_label = InterfaceTheme.label("", 26, InterfaceTheme.PAPER, true)
	_label.name = "Instruction"
	_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_label.add_theme_constant_override("outline_size", 6)
	_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_label.offset_left = -320
	_label.offset_right = 320
	_label.offset_top = INSTRUCTION_TOP
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.visible = _active
	add_child(_label)


## Follow a new route. `names` holds the street name of each point (parallel to
## `points`, "" where unnamed) and may be empty.
func set_route(points: PackedVector3Array, names: Array[String] = []) -> void:
	_points = points
	_along = _cumulative_along(points)
	_turns = plan_turns(points, names)
	arrived = false
	_active = points.size() > 1
	if _label != null:
		_label.visible = _active


func clear_route() -> void:
	_active = false
	if _label != null:
		_label.visible = false


## Update the instruction for a car at `car_pos`. Call once per frame.
func update(car_pos: Vector3) -> void:
	if not _active:
		return
	_label.text = instruction_at(car_pos)


## The instruction for a car at `car_pos`: the next turn and how far away it is,
## the distance left when no turn remains, or the arrival.
func instruction_at(car_pos: Vector3) -> String:
	# The nearest route point is precise enough at the spacing of road points.
	var best := 0
	var best_d := INF
	for i: int in _points.size():
		var d := _flat(_points[i] - car_pos).length_squared()
		if d < best_d:
			best_d = d
			best = i
	var here := _along[best]
	var remaining := _along[_along.size() - 1] - here
	if remaining < ARRIVAL_DISTANCE:
		arrived = true
		return "You have arrived"
	for turn: Dictionary in _turns:
		if float(turn["dist"]) > here + TURN_PASSED_MARGIN:
			return "In %s, %s" % [format_distance(float(turn["dist"]) - here), turn["text"]]
	return "Continue %s to destination" % format_distance(remaining)


## The turns along `points`, as { "dist": metres from the start, "text": the
## manoeuvre } in driving order. `names` is the street of each point, or empty.
static func plan_turns(points: PackedVector3Array, names: Array[String] = []) -> Array[Dictionary]:
	var turns: Array[Dictionary] = []
	var along := _cumulative_along(points)
	var count := points.size()
	# How sharply the route bends at each point, and to which side (+Y cross
	# product: to the left, with X east and Z south).
	var angles := PackedFloat32Array()
	var crosses := PackedFloat32Array()
	angles.resize(count)
	crosses.resize(count)
	var total := along[count - 1] if count > 0 else 0.0
	for i: int in range(1, count - 1):
		# Near the ends there is not enough route to measure a turn by.
		if along[i] < LOOK_DISTANCE * 0.5 or total - along[i] < LOOK_DISTANCE * 0.5:
			continue
		var back := _flat(points[i] - _point_at(points, along, along[i] - LOOK_DISTANCE))
		var fwd := _flat(_point_at(points, along, along[i] + LOOK_DISTANCE) - points[i])
		angles[i] = rad_to_deg(back.normalized().angle_to(fwd.normalized()))
		crosses[i] = back.normalized().cross(fwd.normalized()).y
	var last_turn := -INF
	for i: int in range(1, count - 1):
		var angle := angles[i]
		if angle < TURN_MIN_ANGLE or along[i] - last_turn < MIN_TURN_SPACING:
			continue
		# The look vectors already see a corner up to LOOK_DISTANCE before and
		# after it; only its sharpest point is the turn.
		if not _is_peak(angles, along, i):
			continue
		var side := "left" if crosses[i] > 0.0 else "right"
		var text := "turn " + side
		if angle > U_TURN_ANGLE:
			text = "make a U-turn"
		elif angle > SHARP_ANGLE:
			text = "turn sharp " + side
		elif angle < BEAR_MAX_ANGLE:
			text = "bear " + side
		# Name the street turned onto when it has a name and is a different one.
		if names.size() == count:
			var before := names[_index_before(along, along[i] - LOOK_DISTANCE)]
			var after := names[_index_after(along, along[i] + LOOK_DISTANCE)]
			if after != "" and after != before:
				text += " onto " + after
		turns.append({"dist": along[i], "text": text})
		last_turn = along[i]
	return turns


## True when no point within LOOK_DISTANCE of `i` bends more (ties go to the
## first).
static func _is_peak(angles: PackedFloat32Array, along: PackedFloat32Array, i: int) -> bool:
	var j := i - 1
	while j >= 0 and along[i] - along[j] <= LOOK_DISTANCE:
		if angles[j] >= angles[i]:
			return false
		j -= 1
	j = i + 1
	while j < angles.size() and along[j] - along[i] <= LOOK_DISTANCE:
		if angles[j] > angles[i]:
			return false
		j += 1
	return true


## Index of the last point at or before `d` metres along the route (0 at least).
static func _index_before(along: PackedFloat32Array, d: float) -> int:
	var i := 0
	while i + 1 < along.size() and along[i + 1] <= d:
		i += 1
	return i


## Index of the first point at or beyond `d` metres along the route (the last
## point at most).
static func _index_after(along: PackedFloat32Array, d: float) -> int:
	var i := along.size() - 1
	while i > 0 and along[i - 1] >= d:
		i -= 1
	return i


## The point `d` metres along the route (clamped to its ends).
static func _point_at(points: PackedVector3Array, along: PackedFloat32Array, d: float) -> Vector3:
	if d <= 0.0:
		return points[0]
	for i: int in range(1, points.size()):
		if along[i] >= d:
			var span := along[i] - along[i - 1]
			if span <= 0.0:
				return points[i]
			return points[i - 1].lerp(points[i], (d - along[i - 1]) / span)
	return points[points.size() - 1]


## A distance for directions in the player's units, rounded the way a satnav
## says it: to 10 m / 50 ft below 1 km / 1000 ft, else to 0.1 km / 0.1 mi.
static func format_distance(meters: float) -> String:
	if not Units.is_us():
		if meters < 1000.0:
			return "%d m" % int(roundf(meters / 10.0) * 10.0)
		return "%.1f km" % (meters / 1000.0)
	var feet := meters * Units.FEET_PER_METRE
	if feet < 1000.0:
		return "%d ft" % int(roundf(feet / 50.0) * 50.0)
	return "%.1f mi" % (meters / Units.METRES_PER_MILE)


static func _cumulative_along(points: PackedVector3Array) -> PackedFloat32Array:
	var along := PackedFloat32Array()
	var total := 0.0
	for i: int in points.size():
		if i > 0:
			total += _flat(points[i] - points[i - 1]).length()
		along.append(total)
	return along


static func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)
