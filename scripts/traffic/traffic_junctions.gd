class_name TrafficJunctions
extends RefCounted

## Who may be inside which junction right now.
##
## Working out priority between every pair of cars at a junction (who is on whose
## right, who is turning across whom) is fragile: the rules overlap, two cars each
## decide the other has priority, and the result is a standoff or a crash. This
## replaces it with the thing real junction control does: a junction admits one
## *stream* of traffic at a time, in the order cars arrived.
##
## A car asks for a junction while it approaches it, waits at a line short of it
## until it is granted, and gives the junction up once it has driven out the far
## side. Cars from the same road (a queue going through) share a grant, and so do
## two straight-through streams passing in opposite directions; everything else
## takes turns. A request that has been waiting very long is let through anyway, so
## a stuck car can never freeze a junction for good.
##
## Pure bookkeeping: no scene tree, no physics.

## Frames (60/s) after which a waiting car is let through regardless (~30 s).
const MAX_WAIT_FRAMES := 1800
## Two opposing streams count as straight-through when they turn less than this (rad).
const STRAIGHT_TURN := 0.5


class Request:
	var car_id: int = 0
	var node: int = 0
	## Identifies the road + direction the car arrives on. Same key = same stream.
	var entry_key: int = 0
	var entry_dir: Vector2 = Vector2.ZERO
	## How much (rad) the car turns going through.
	var turn: float = 0.0
	var granted: bool = false
	var since: int = 0
	## Set while the car is physically committed to the junction (already inside).
	var inside: bool = false


## node id -> Array[Request], oldest first
var _queues: Dictionary = {}
## car id -> Request
var _by_car: Dictionary = {}


## Register (or fetch) a car's interest in a junction. Calling again for the same
## car and node returns the existing request, so it can be called every frame.
func request(car_id: int, node: int, entry_key: int, entry_dir: Vector2, turn: float, frame: int) -> Request:
	var existing: Request = _by_car.get(car_id)
	if existing != null:
		if existing.node == node and existing.entry_key == entry_key:
			return existing
		release(car_id)
	var r := Request.new()
	r.car_id = car_id
	r.node = node
	r.entry_key = entry_key
	r.entry_dir = entry_dir
	r.turn = turn
	r.since = frame
	var q: Array = _queues.get(node, [])
	q.append(r)
	_queues[node] = q
	_by_car[car_id] = r
	return r


func request_of(car_id: int) -> Request:
	return _by_car.get(car_id)


## Give a junction up (the car drove through, was recycled, or can no longer move).
func release(car_id: int) -> void:
	var r: Request = _by_car.get(car_id)
	if r == null:
		return
	_by_car.erase(car_id)
	var q: Array = _queues.get(r.node, [])
	q.erase(r)
	if q.is_empty():
		_queues.erase(r.node)


func request_count() -> int:
	return _by_car.size()


## Decide who is granted. A request is granted when it is compatible with every
## request ahead of it in the queue - those inside (granted) for safety, those still
## waiting so that nobody is overtaken by a car that arrived later.
func update(frame: int) -> void:
	for node: int in _queues:
		var q: Array = _queues[node]
		for i: int in range(q.size()):
			var r: Request = q[i]
			if r.granted:
				continue
			var ok := r.inside or frame - r.since > MAX_WAIT_FRAMES
			if not ok:
				ok = true
				for j: int in range(i):
					if not compatible(r, q[j]):
						ok = false
						break
			r.granted = ok


## Can these two share a junction at the same time?
static func compatible(a: Request, b: Request) -> bool:
	if a.entry_key == b.entry_key:
		return true
	return a.entry_dir.dot(b.entry_dir) < -0.8 and a.turn < STRAIGHT_TURN and b.turn < STRAIGHT_TURN
