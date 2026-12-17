class_name TrafficAvoidance
extends RefCounted

## Decides, for one car, "what is the first thing I must not hit, how far away is
## it, and how fast is it going". Pure logic over plain snapshots: no physics, no
## scene tree, so the rules can be unit-tested and every car - in view or not, AI
## or the player - is treated the same.
##
## A car sweeps its own footprint along its predicted path (not just straight
## ahead) and asks where that first overlaps another vehicle's footprint - either
## where that vehicle *is* (a car in my lane ahead) or where it *will be* when I
## get there (one merging or crossing, following its own predicted path). That is
## what lets it queue behind the car in front *round a bend*, wait for traffic to
## clear a junction it is about to cross, and notice the player pulling out - and,
## because it is exact geometry rather than a safety radius, it does not block
## itself on cars that merely pass close.
##
## Who gives way:
##   * Between AI cars, junctions are sorted out beforehand by TrafficJunctions, so
##     all that is left is not driving into a car that is in the way: whatever its
##     heading, a car whose footprint overlaps my path is a leader to follow.
##   * The player is not under that control, so it gets the full treatment below.
##   * Same direction (a car ahead on my path): always follow it - the IDM turns
##     the gap and its speed into a safe pace.
##   * Oncoming: only when our paths really meet and we would arrive together; the
##     car that is turning gives way to the one going straight.
##   * Crossing and merging: the same, and traffic gives way to whoever approaches
##     from the right (the default rule on unmarked junctions in the Netherlands,
##     where this game's map is). Nobody drives into a stopped car in the way.
##   * Roundabouts: traffic already circulating has priority over traffic entering.
##   * A car with priority still waits for one that physically cannot stop in time.
##   * Two cars that are each waiting for the other: the one with the lower id
##     goes first, as long as they are not touching.
##   * `ignore_priority` lets a car that has waited far too long go anyway, which
##     is how a longer standoff (a ring of four, each with someone on their right)
##     resolves. It still waits for anything immediately in front of it.

## Spare room (m) added around the other vehicle's footprint.
const MARGIN := 0.25
## Slower than this a car counts as stationary, i.e. an obstacle rather than traffic.
const STOPPED_SPEED := 1.0
## Headings closer than this (cosine) make a vehicle in my way a leader to follow
## rather than traffic to merge with.
const FOLLOW_COS := 0.85
## A turn this much sharper (rad) than the other car's makes me the one to give way.
const TURN_MARGIN := 0.25
## Something this close along the path (m) is physically in the way, whoever has priority.
const IMMEDIATE := 3.5
## Braking (m/s^2) assumed of a car that is expected to give way, to judge whether it still can.
const ASSUMED_BRAKE := 4.5
## Seconds of uncertainty in when another vehicle reaches a meeting point.
const TIME_SLACK := 0.6
## Slowest speed (m/s) used to estimate when I reach a point on my path, so a car
## waiting at a stop line still looks at traffic about to cross in front of it.
const MIN_PLAN_SPEED := 2.5
## Seconds ahead over which other vehicles' movement is considered.
const PLAN_HORIZON := 3.0
## Path samples skipped between space-time checks (4 m at the default step).
const PLAN_STRIDE := 2


## Everything the avoidance logic needs to know about one vehicle.
class Body:
	var id: int = 0
	var pos: Vector3 = Vector3.ZERO
	## Flat unit heading.
	var forward: Vector3 = Vector3(0, 0, -1)
	## Speed along `forward` (m/s, >= 0).
	var speed: float = 0.0
	var half_length: float = 2.0
	var half_width: float = 0.9
	## Predicted positions along the intended path, `path_step` metres apart,
	## starting at the current position. Only needed on the car doing the looking.
	var path: PackedVector3Array = PackedVector3Array()
	var path_step: float = 2.0
	## Id of whatever this vehicle was waiting for last frame (0 = nothing).
	var blocker: int = 0
	## How much (rad) the path bends over the next stretch: 0 = straight on.
	var turn: float = 0.0
	## True for AI cars under junction control (everything except the player).
	var controlled: bool = false
	## Higher beats lower at a meeting of paths (1 = on a roundabout, 0 = anything else).
	var priority: int = 0


## The most restrictive thing found ahead.
class Constraint:
	## Distance (m) the car can still travel before touching it; INF when clear.
	var gap: float = INF
	## Its speed along our heading (m/s), floored at 0.
	var lead_speed: float = 0.0
	## True when we are giving way (crossing/oncoming) rather than following.
	var yielding: bool = false
	var blocker_id: int = 0


static func find_constraint(me: Body, others: Array[Body], ignore_priority: bool = false) -> Constraint:
	var best := Constraint.new()
	if me.path.size() < 2:
		return best
	var reach := (me.path.size() - 1) * me.path_step
	var right := me.forward.cross(Vector3.UP)
	var my_radius := Vector2(me.half_length, me.half_width).length()
	for o: Body in others:
		if o.id == me.id:
			continue
		var rel := Vector3(o.pos.x - me.pos.x, 0.0, o.pos.z - me.pos.z)
		var o_radius := Vector2(o.half_length, o.half_width).length() + MARGIN
		# Something fast can be a long way off now and still be at my path in time.
		var max_dist := reach + my_radius + o_radius + o.speed * PLAN_HORIZON
		if rel.length_squared() > max_dist * max_dist:
			continue
		# Centred well behind me: not an obstacle, whatever its footprint does.
		if rel.dot(me.forward) < -me.half_length * 0.5:
			continue

		var heading_dot := me.forward.dot(o.forward)
		var near := my_radius + o_radius
		var s_here := _first_overlap(me, o, near)
		if o.controlled:
			if s_here < 0.0:
				continue
			# Two cars stopped nose to nose, each waiting for the other.
			if o.speed < STOPPED_SPEED and o.blocker == me.id and me.blocker == o.id \
					and me.id < o.id and not _touching(me, o):
				continue
			if s_here < best.gap:
				best.gap = s_here
				best.lead_speed = maxf(0.0, o.speed * heading_dot)
				best.yielding = false
				best.blocker_id = o.id
			continue
		# A vehicle already in my way and going my way is a leader to follow.
		var following := s_here >= 0.0 and heading_dot > FOLLOW_COS
		var s_hit := s_here
		if not following:
			s_hit = _first_predicted_overlap(me, o, near)
		if s_hit < 0.0:
			continue

		var stopped := o.speed < STOPPED_SPEED
		var yielding := false
		if not following:
			var immediate := s_hit <= IMMEDIATE
			if ignore_priority and not immediate:
				continue
			# Two cars each waiting for the other: someone has to go first.
			if stopped and o.blocker == me.id and me.blocker == o.id and me.id < o.id and not _touching(me, o):
				continue
			if not stopped:
				var meet := _path_point(me, s_hit)
				# Already past the meeting point and driving away from it.
				if (meet - o.pos).dot(o.forward) < -o.half_length:
					continue
				var d_o := Vector2(meet.x - o.pos.x, meet.z - o.pos.z).length()
				if heading_dot <= -0.5:
					# Oncoming: the one going straight on has priority.
					if me.turn < o.turn - TURN_MARGIN and not _cannot_stop(o, d_o):
						continue
				else:
					var mine := me.priority > o.priority
					var from_left := me.priority == o.priority and rel.dot(right) <= 0.0
					# Crossing traffic that gives way to me - unless it can no
					# longer stop, in which case I have to.
					if (mine or from_left) and not _cannot_stop(o, d_o):
						continue
			yielding = true

		if s_hit < best.gap:
			best.gap = s_hit
			best.lead_speed = maxf(0.0, o.speed * heading_dot)
			best.yielding = yielding
			best.blocker_id = o.id
	return best


static func _cannot_stop(o: Body, dist_to_meeting: float) -> bool:
	return o.speed * o.speed / (2.0 * ASSUMED_BRAKE) > dist_to_meeting - o.half_length


## Are the two vehicles' footprints actually overlapping right now?
static func _touching(me: Body, o: Body) -> bool:
	var f := Vector2(me.forward.x, me.forward.z)
	var g := Vector2(o.forward.x, o.forward.z)
	var d := Vector2(o.pos.x - me.pos.x, o.pos.z - me.pos.z)
	return _boxes_overlap(d, f, f.orthogonal(), me.half_length, me.half_width, g, g.orthogonal(), o.half_length, o.half_width)


## Distance along my path at which my footprint first overlaps `o`'s (a rotated
## box, inflated by MARGIN), or -1 when it never does. Footprints are tested at
## every path sample and halfway between, so a quick-moving gap can't slip through.
static func _first_overlap(me: Body, o: Body, near: float) -> float:
	var path := me.path
	var o_fwd := Vector2(o.forward.x, o.forward.z)
	var o_side := o_fwd.orthogonal()
	var o_c := Vector2(o.pos.x, o.pos.z)
	var o_hl := o.half_length + MARGIN
	var o_hw := o.half_width + MARGIN
	for i: int in range(path.size() - 1):
		var a := Vector2(path[i].x, path[i].z)
		var b := Vector2(path[i + 1].x, path[i + 1].z)
		var seg := b - a
		if seg.length_squared() < 0.0001:
			continue
		var m_fwd := seg.normalized()
		var m_side := m_fwd.orthogonal()
		for half: int in range(2):
			var c := a + seg * (0.5 * half)
			var d := o_c - c
			if d.length_squared() > near * near:
				continue
			if _boxes_overlap(d, m_fwd, m_side, me.half_length, me.half_width, o_fwd, o_side, o_hl, o_hw):
				return (i + 0.5 * half) * me.path_step
	return -1.0


## Distance along my path at which my footprint would meet `o`'s *when I get
## there*: o is advanced along its own predicted path by the time I need to reach
## each sample, and widened by TIME_SLACK of its speed either way. -1 when our
## paths do not meet at the same moment.
static func _first_predicted_overlap(me: Body, o: Body, near: float) -> float:
	var path := me.path
	var plan_speed := maxf(me.speed, MIN_PLAN_SPEED)
	var o_hl := o.half_length + MARGIN + o.speed * TIME_SLACK
	var o_hw := o.half_width + MARGIN
	var reach := near + o.speed * TIME_SLACK
	for i: int in range(0, path.size() - 1, PLAN_STRIDE):
		var a := Vector2(path[i].x, path[i].z)
		var seg := Vector2(path[i + 1].x - path[i].x, path[i + 1].z - path[i].z)
		if seg.length_squared() < 0.0001:
			continue
		var s := i * me.path_step
		var q := _body_at(o, o.speed * (s / plan_speed))
		var d: Vector2 = q[0] - a
		if d.length_squared() > reach * reach:
			continue
		var m_fwd := seg.normalized()
		var o_fwd: Vector2 = q[1]
		if _boxes_overlap(d, m_fwd, m_fwd.orthogonal(), me.half_length, me.half_width, o_fwd, o_fwd.orthogonal(), o_hl, o_hw):
			return s
	return -1.0


## [ground position, flat heading] of `b` after travelling `dist` along its path.
static func _body_at(b: Body, dist: float) -> Array[Vector2]:
	var here := Vector2(b.pos.x, b.pos.z)
	var heading := Vector2(b.forward.x, b.forward.z)
	var n := b.path.size()
	if n < 2 or dist <= 0.0:
		return [here, heading]
	var f := clampf(dist / b.path_step, 0.0, n - 1.0)
	var i := mini(int(f), n - 2)
	var p0 := Vector2(b.path[i].x, b.path[i].z)
	var p1 := Vector2(b.path[i + 1].x, b.path[i + 1].z)
	var seg := p1 - p0
	if seg.length_squared() > 0.0001:
		heading = seg.normalized()
	return [p0.lerp(p1, f - i), heading]


## Separating-axis test for two boxes whose centres are `d` apart.
static func _boxes_overlap(d: Vector2, a_f: Vector2, a_s: Vector2, a_hl: float, a_hw: float, b_f: Vector2, b_s: Vector2, b_hl: float, b_hw: float) -> bool:
	for axis: Vector2 in [a_f, a_s, b_f, b_s]:
		var ra := absf(a_f.dot(axis)) * a_hl + absf(a_s.dot(axis)) * a_hw
		var rb := absf(b_f.dot(axis)) * b_hl + absf(b_s.dot(axis)) * b_hw
		if absf(d.dot(axis)) > ra + rb:
			return false
	return true


static func _path_point(me: Body, s: float) -> Vector3:
	var f := clampf(s / me.path_step, 0.0, me.path.size() - 1.0)
	var i := mini(int(f), me.path.size() - 2)
	return me.path[i].lerp(me.path[i + 1], f - i)
