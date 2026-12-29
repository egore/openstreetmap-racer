class_name RoadCentreline
extends RefCounted

## The line a road actually runs along, as opposed to the polyline its OSM nodes
## draw.
##
## OSM stores a road as straight segments between nodes. Drawn literally, every
## node is a kink, and a corner mapped with a single node turns on the spot.
## Here every interior bend is rounded off with a circular arc that leaves the
## incoming segment and joins the outgoing one tangentially. An arc turns at a
## constant rate, so a car holds one steering angle through it; a quadratic
## Bézier between the same two points would be 1/cos(turn / 2) times tighter at
## its apex (41% on a right angle), and traffic would brake for that.
##
## The curve cuts INSIDE the corner rather than passing through the node. That
## is deliberate: a mapper puts the node on the corner, and the real road turns
## on a radius inside it, so a curve forced through the node would bulge out of
## the corner onto the verge. Where nodes are dense the fillets meet at the
## segment midpoints and the polyline becomes one smooth curve (the limit of
## Chaikin's corner cutting, which TrafficLane uses for the same reason).
##
## Some nodes must stay exactly where they are: junction nodes, because the
## junction solver builds its arms from them and the traffic graph connects
## roads there, and the two ends of the way, where it meets whatever continues
## it. Those are pinned and keep their sharp corner.
##
## Every consumer of a road's shape — the junction solver, the ribbon builder,
## the marking spec and the traffic graph — builds from this one line, so they
## cannot disagree about where the road is.

## Turning radius the rounding aims for, in metres. A bend is rounded on this
## radius unless the neighbouring segments or MAX_DEVIATION allow less.
const TARGET_RADIUS := 60.0

## How far the rounded road may pull away from the node it rounds, in metres.
## This is what keeps a corner mapped with a single node from being cut so
## deep that the road leaves its own carriageway and runs into the buildings
## on the inside of the corner.
const MAX_DEVIATION := 1.5

## Bends gentler than this are left alone.
const MIN_TURN := deg_to_rad(1.0)

## Angle of turn per sample along a rounded bend.
const SAMPLE_TURN := deg_to_rad(6.0)

## The rounded centreline.
var points := PackedVector3Array()
## Distance along the centreline (in XZ) at each point.
var along := PackedFloat32Array()
## For each entry of the way's node_ids, the index into `points` that stands for
## that node, or -1 when the node is missing from the dataset. A pinned node is
## exactly that point; a rounded one is the middle of its bend.
var node_point := PackedInt32Array()


## The centreline of an OSM way. `pinned` is a set (node id -> anything) of the
## interior nodes that must not be rounded, normally the junctions.
static func of_way(
		way: OSMParser.OSMWay, nodes: Dictionary,
		pinned: Dictionary) -> RoadCentreline:
	var raw := PackedVector3Array()
	var keep := PackedByteArray()
	var present := PackedInt32Array()
	for k: int in range(way.node_ids.size()):
		var nid: int = way.node_ids[k]
		if not nodes.has(nid):
			present.append(-1)
			continue
		present.append(raw.size())
		raw.append(nodes[nid].local_pos)
		keep.append(1 if pinned.has(nid) else 0)

	var line := RoadCentreline.new()
	var index := PackedInt32Array()
	line.points = round_corners(raw, keep, index)
	line.node_point.resize(present.size())
	for k: int in range(present.size()):
		line.node_point[k] = index[present[k]] if present[k] >= 0 else -1
	line.along = cumulative_along(line.points)
	return line


## Distance along the centreline to the point standing for node_ids[k], or -1
## when that node is missing.
func along_at_node(k: int) -> float:
	var p := node_point[k]
	return along[p] if p >= 0 else -1.0


## The centreline between two nodes of the way, both included.
func between_nodes(from_k: int, to_k: int) -> PackedVector3Array:
	return points.slice(node_point[from_k], node_point[to_k] + 1)


## Round every interior corner of `raw` whose `keep` flag is 0. The two ends are
## always kept. `index` receives, for each input point, the index of the output
## point that stands for it.
static func round_corners(
		raw: PackedVector3Array, keep: PackedByteArray,
		index: PackedInt32Array) -> PackedVector3Array:
	var n := raw.size()
	index.resize(n)
	var out := PackedVector3Array()
	if n == 0:
		return out
	out.append(raw[0])
	index[0] = 0
	for i: int in range(1, n - 1):
		if keep[i] != 0:
			out.append(raw[i])
			index[i] = out.size() - 1
			continue
		var bend := _bend(raw[i - 1], raw[i], raw[i + 1])
		if bend.is_empty():
			if not _same_xz(raw[i], out[out.size() - 1]):
				out.append(raw[i])
			index[i] = out.size() - 1
			continue
		for k: int in range(bend.size()):
			if k == 0 and _same_xz(bend[0], out[out.size() - 1]):
				continue
			out.append(bend[k])
			if k == bend.size() / 2:
				index[i] = out.size() - 1
	if n > 1:
		if not _same_xz(raw[n - 1], out[out.size() - 1]) or out.size() == 1:
			out.append(raw[n - 1])
		index[n - 1] = out.size() - 1
	return out


## The rounded bend at `node`, from its start on the incoming segment to its end
## on the outgoing one, or empty when the corner is left as it is.
static func _bend(before: Vector3, node: Vector3, after: Vector3) -> PackedVector3Array:
	var incoming := Vector2(node.x - before.x, node.z - before.z)
	var outgoing := Vector2(after.x - node.x, after.z - node.z)
	var len_in := incoming.length()
	var len_out := outgoing.length()
	if len_in < 0.01 or len_out < 0.01:
		return PackedVector3Array()
	var turn := absf(incoming.angle_to(outgoing))
	if turn < MIN_TURN or turn > PI - 0.01:
		return PackedVector3Array()

	# The legs run along each segment from the node to where the arc starts and
	# ends. Half a segment at most, so two neighbouring bends can meet but never
	# overlap. The arc's middle sits leg * tan(turn / 4) from the node.
	var leg := minf(TARGET_RADIUS * tan(turn * 0.5), 0.5 * minf(len_in, len_out))
	leg = minf(leg, MAX_DEVIATION / tan(turn * 0.25))
	var start := node.lerp(before, leg / len_in)
	var finish := node.lerp(after, leg / len_out)
	var signed_turn := incoming.angle_to(outgoing)
	var radius := leg / tan(turn * 0.5)
	var from := Vector2(start.x, start.z)
	var centre := from + incoming.normalized().rotated(signf(signed_turn) * PI * 0.5) * radius
	var spoke := from - centre
	var steps := maxi(2, ceili(turn / SAMPLE_TURN))
	if steps % 2 == 1:
		steps += 1
	var bend := PackedVector3Array()
	for s: int in range(steps + 1):
		var t := float(s) / float(steps)
		var u := 1.0 - t
		var p := centre + spoke.rotated(signed_turn * t)
		# Height follows the same blend the corner's legs would give.
		var y := start.y * (u * u) + node.y * (2.0 * u * t) + finish.y * (t * t)
		bend.append(Vector3(p.x, y, p.y))
	# Land exactly on the tangent points so the straights join without a seam.
	bend[0] = start
	bend[steps] = finish
	return bend


static func cumulative_along(line: PackedVector3Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(line.size())
	var acc := 0.0
	for i: int in range(line.size()):
		if i > 0:
			acc += Vector2(line[i].x - line[i - 1].x, line[i].z - line[i - 1].z).length()
		out[i] = acc
	return out


static func _same_xz(a: Vector3, b: Vector3) -> bool:
	return Vector2(a.x - b.x, a.z - b.z).length_squared() < 0.000001
