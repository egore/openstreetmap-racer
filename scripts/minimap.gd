class_name Minimap
extends Control

## Draws a 2D top-down city minimap centered on the player car.
## The car's forward direction always points upward on the minimap.
##
## The map is cheap to draw because almost none of it is done in script each
## frame. Features are cached in world space, batched into spatial chunks, and
## drawn under one transform that turns the map to the car's heading; the circle
## is cut out on the GPU by a clipping layer instead of intersecting every
## feature with it. (Projecting and clipping each point in GDScript used to cost
## about a third of the frame.)
##
## Holding the map key grows it to fill the screen: the control's rect is eased
## out to the whole HUD, its circle relaxes into a rectangle, and the view zooms
## out to FULL_REACH so a wide stretch of the city shows.

@export var map_radius: float = 200.0  ## World-space radius shown on the minimap (meters)
@export var car_node_path: NodePath
@export var tile_manager_node_path: NodePath

var _car: VehicleBody3D = null
var _tile_manager: OSMTileManager = null
var _data_ready: bool = false

## Features near the car, batched into square chunks so a frame draws a few dozen
## canvas commands rather than one per way. A chunk is
## { bounds: Rect2, b_points, b_indices, b_colors (buildings, triangulated),
##   water: { width: segment points }, minor / major: segment points (pairs) }.
var _chunks: Array = []
var _cache_center: Vector3 = Vector3.ZERO
var _has_cache: bool = false

# The cache is rebuilt on a worker thread: collecting a 600 m neighbourhood
# cold-parses tiles, which takes hundreds of ms and froze the frame when it ran
# in _process. The old cache keeps drawing until the new one is adopted.
var _rebuild_task: int = -1
var _rebuilt: Dictionary = {}
var _cache_radius: float = 0.0

# The chunks near enough to the car to matter, refreshed every VISIBLE_REFRESH
# metres so a frame only walks the few it can show.
const CHUNK_SIZE := 96.0
const VISIBLE_MARGIN := 40.0
const VISIBLE_REFRESH := 30.0
var _visible_chunks: Array = []
var _visible_center := Vector2(INF, INF)
var _visible_wide: bool = false

## World distance from the car to the farthest corner of the fullscreen map (m).
const FULL_REACH := 600.0
## Spare metres kept between what is drawn and the edge of the cached area, and
## how far the car may drive from the cache's centre before it is rebuilt.
const CACHE_MARGIN := 100.0
const EXPAND_TIME := 0.5
const COLLAPSE_TIME := 0.35

# A course to follow (sprint): the line to drive and its gates, of which the
# ones from _next_gate on are still to come. Empty in free drive.
var _route := PackedVector3Array()
var _route_xz := PackedVector2Array()
var _route_gates := PackedVector3Array()
var _next_gate: int = 0

# Layers, built in _ready. They draw behind this control's own drawing (rim,
# car, north arrow), in order: backdrop, then the map inside a circular mask.
var _backdrop: Layer
var _map_mask: Layer
var _map_content: Layer
var _backdrop_style := StyleBoxFlat.new()
var _shadow_style := StyleBoxFlat.new()
var _mask_style := StyleBoxFlat.new()
var _border_style := StyleBoxFlat.new()

# Fullscreen state: _expanded is what the player asks for, _open the linear
# progress towards it and _expansion that progress eased (0 = corner minimap,
# 1 = fullscreen), which is what the shape, zoom and layout follow.
var _expanded: bool = false
var _open: float = 0.0
var _expansion: float = 0.0
var _rest_offsets := Vector4.ZERO

const Units := preload("res://scripts/units.gd")

## Length of the scale bar: a round 100 m, or 500 ft with US units.
const SCALE_BAR_METRIC_M := 100.0
const SCALE_BAR_US_M := 152.4

# Colors
const BG_COLOR := Color(0.067, 0.098, 0.11, 0.95)
const ROAD_COLOR := Color("80918e")
const MAJOR_ROAD_COLOR := Color("ece9d9")
const BUILDING_FILL := Color("2b3a3e")
const WATERWAY_COLOR := Color("548d9c")
const CAR_COLOR := Color("d5f36b")
const BORDER_COLOR := Color("516163")
const NORTH_COLOR := Color("ff806b")
const NORTH_BORDER_COLOR := Color("f5f2e8")
const ROUTE_COLOR := Color("d5f36b")
const ROUTE_CASING := Color(0.02, 0.04, 0.05, 0.85)
const FINISH_COLOR := Color("f5f2e8")

const MAJOR_HIGHWAYS := ["motorway", "trunk", "primary", "secondary", "tertiary",
	"motorway_link", "trunk_link", "primary_link"]

# Minimap line widths per waterway type (wider features draw thicker).
const WATERWAY_WIDTHS := {
	"river": 3.0,
	"canal": 2.5,
	"stream": 1.5,
	"ditch": 1.0,
	"drain": 1.0,
}
const WATERWAY_DEFAULT_WIDTH := 1.5


## A full-size child control that hands its drawing to a callable, so the layers
## can share the minimap's data and helpers.
class Layer extends Control:
	var painter: Callable

	func _draw() -> void:
		painter.call(self)


func _ready() -> void:
	call_deferred("_resolve_nodes")
	_rest_offsets = Vector4(offset_left, offset_top, offset_right, offset_bottom)
	_backdrop_style.bg_color = BG_COLOR
	_shadow_style.bg_color = Color(0, 0, 0, 0.22)
	_mask_style.bg_color = Color.WHITE
	_border_style.draw_center = false
	_border_style.set_border_width_all(1)
	_border_style.border_color = BORDER_COLOR
	for style: StyleBoxFlat in [_backdrop_style, _shadow_style, _mask_style, _border_style]:
		style.anti_aliasing = true
		style.corner_detail = 20
	_backdrop = _make_layer(_paint_backdrop)
	_map_mask = _make_layer(_paint_mask)
	_map_mask.clip_children = CanvasItem.CLIP_CHILDREN_ONLY
	_map_content = _make_layer(_paint_content)
	_map_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_map_mask.add_child(_map_content)
	add_child(_backdrop)
	add_child(_map_mask)
	resized.connect(_on_resized)


func _make_layer(painter: Callable) -> Layer:
	var layer := Layer.new()
	layer.painter = painter
	layer.show_behind_parent = true
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	return layer


func _on_resized() -> void:
	_backdrop.queue_redraw()
	_map_mask.queue_redraw()


## Grow the map to fill the screen (true) or shrink it back to its corner.
func set_expanded(value: bool) -> void:
	_expanded = value


func is_expanded() -> bool:
	return _expanded


## 0 while the map sits in its corner, 1 once it fills the screen.
func get_expansion() -> float:
	return _expansion


## Back in the corner at once, for when the tree stops processing (pause).
func collapse_now() -> void:
	_expanded = false
	_open = 0.0
	if is_node_ready():
		_apply_expansion()


func _animate_expansion(delta: float) -> void:
	var target := 1.0 if _expanded else 0.0
	if _open == target and _expansion == target:
		return
	_open = move_toward(_open, target, delta / (EXPAND_TIME if _expanded else COLLAPSE_TIME))
	_apply_expansion()


## Lays the control out between its rest rect and the whole parent area.
func _apply_expansion() -> void:
	_expansion = ease(_open, -2.5)
	var area := get_parent_area_size()
	var full := Vector4(-anchor_left * area.x, -anchor_top * area.y,
		(1.0 - anchor_right) * area.x, (1.0 - anchor_bottom) * area.y)
	var rest := _rest_offsets
	offset_left = lerpf(rest.x, full.x, _expansion)
	offset_top = lerpf(rest.y, full.y, _expansion)
	offset_right = lerpf(rest.z, full.z, _expansion)
	offset_bottom = lerpf(rest.w, full.w, _expansion)
	if _backdrop != null:
		_backdrop.queue_redraw()
		_map_mask.queue_redraw()
	queue_redraw()


## Corner radius of the map's outline: half the short side (a circle) in the
## corner, none once it fills the screen.
func _corner_radius() -> float:
	return minf(size.x, size.y) / 2.0 * (1.0 - _expansion)


## World distance from the car to the farthest point shown: the radius in the
## corner, growing to FULL_REACH (geometrically, so the zoom feels even).
func _world_reach() -> float:
	var full := maxf(FULL_REACH, map_radius)
	return map_radius * pow(full / map_radius, _expansion)


## Pixels per metre. The farthest point of the outline (the rim of the circle,
## or a corner of the rectangle) always lands on _world_reach().
func _view_scale() -> float:
	var half := size / 2.0
	var r := _corner_radius()
	var px_reach := (half - Vector2(r, r)).length() + r
	return px_reach / _world_reach()


## Signed distance from the outline of a rounded box centred on the origin;
## negative inside.
static func _box_distance(p: Vector2, half: Vector2, radius: float) -> float:
	var q := p.abs() - half + Vector2(radius, radius)
	return Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length() + minf(maxf(q.x, q.y), 0.0) - radius


## How far the outline of the box is from its centre along a unit direction.
static func _rim_distance(direction: Vector2, half: Vector2, radius: float) -> float:
	var low := 0.0
	var high := half.length() + 1.0
	for _i in 24:
		var mid := (low + high) / 2.0
		if _box_distance(direction * mid, half, radius) < 0.0:
			low = mid
		else:
			high = mid
	return low


## Show a course on the map: the line to drive and its gates in order.
func set_route(points: PackedVector3Array, gates: PackedVector3Array) -> void:
	_route = points
	_route_xz = _to_xz(points)
	_route_gates = gates
	_next_gate = 0


## Gates before `index` have been passed and are no longer drawn.
func set_next_gate(index: int) -> void:
	_next_gate = index


func clear_route() -> void:
	_route = PackedVector3Array()
	_route_xz = PackedVector2Array()
	_route_gates = PackedVector3Array()
	_next_gate = 0


func has_route() -> bool:
	return not _route.is_empty()


func _resolve_nodes() -> void:
	if car_node_path:
		_car = get_node_or_null(car_node_path) as VehicleBody3D
	if tile_manager_node_path and _tile_manager == null:
		_tile_manager = get_node_or_null(tile_manager_node_path) as OSMTileManager
		if _tile_manager:
			# Pull readiness if data is already available, else wait for the signal.
			_data_ready = _tile_manager.is_data_ready()
			if not _data_ready and not _tile_manager.data_loaded.is_connected(_on_data_loaded):
				_tile_manager.data_loaded.connect(_on_data_loaded)


func _on_data_loaded(_osm_data: OSMParser.OSMData) -> void:
	_data_ready = true
	_has_cache = false  # force a rebuild on the next frame


func _process(delta: float) -> void:
	_animate_expansion(delta)
	if _car == null or not _data_ready:
		_resolve_nodes()
		return
	var car_pos := _car.global_position
	var car_xz := Vector2(car_pos.x, car_pos.z)
	var wide := _expanded or _open > 0.0
	var needed := maxf(FULL_REACH, map_radius) if wide else map_radius
	_adopt_finished_rebuild()
	if _rebuild_task == -1 and (not _has_cache \
			or car_pos.distance_to(_cache_center) > _cache_radius - needed - CACHE_MARGIN):
		var radius := maxf(map_radius * 3.0, needed + map_radius * 1.5 + CACHE_MARGIN)
		_rebuild_task = WorkerThreadPool.add_task(_rebuild_cache.bind(car_pos, radius))
	if _has_cache and (car_xz.distance_to(_visible_center) > VISIBLE_REFRESH or wide != _visible_wide):
		_refresh_visible(car_xz, wide)
	queue_redraw()
	if _map_content != null:
		_map_content.queue_redraw()


func _exit_tree() -> void:
	if _rebuild_task != -1:
		WorkerThreadPool.wait_for_task_completion(_rebuild_task)
		_rebuild_task = -1


func _adopt_finished_rebuild() -> void:
	if _rebuild_task == -1 or not WorkerThreadPool.is_task_completed(_rebuild_task):
		return
	WorkerThreadPool.wait_for_task_completion(_rebuild_task)
	_rebuild_task = -1
	if _rebuilt.is_empty():
		return
	_cache_center = _rebuilt["center"]
	_cache_radius = _rebuilt["radius"]
	_chunks = _rebuilt["chunks"]
	_rebuilt = {}
	_has_cache = true
	_visible_center = Vector2(INF, INF)


func _refresh_visible(car_xz: Vector2, wide: bool) -> void:
	_visible_center = car_xz
	_visible_wide = wide
	var reach := (maxf(FULL_REACH, map_radius) if wide else map_radius) + VISIBLE_MARGIN
	_visible_chunks = _chunks.filter(
		func(chunk: Dictionary) -> bool: return (chunk["bounds"] as Rect2).grow(reach).has_point(car_xz))


## Runs on a worker thread; hands its result over through _rebuilt.
func _rebuild_cache(center: Vector3, cache_radius: float) -> void:
	if _tile_manager == null:
		_rebuilt = {}
		return

	# Pull ways near the car from the same tile source the 3D world streams from,
	# so the minimap stays consistent with what's rendered (and, on the disk
	# streaming path, the whole country is never iterated). The radius leaves a
	# margin so features don't pop in at the minimap edge.
	var chunks := {}  # Vector2i -> chunk
	for entry: Dictionary in _tile_manager.collect_ways_near(center, cache_radius):
		var way: OSMParser.OSMWay = entry["way"]
		var flat := _to_xz(entry["points"])
		if flat.size() < 2:
			continue
		var bounds := _bounds_of(flat)
		var cell := Vector2i((bounds.get_center() / CHUNK_SIZE).floor())
		if not chunks.has(cell):
			chunks[cell] = _new_chunk(bounds)
		var chunk: Dictionary = chunks[cell]
		chunk["bounds"] = (chunk["bounds"] as Rect2).merge(bounds)
		if way.tags.has("highway"):
			var major: bool = way.tags.get("highway", "unclassified") in MAJOR_HIGHWAYS
			_append_segments(chunk["major" if major else "minor"], flat)
		elif WaterwayHandler.is_waterway(way):
			var width: float = WATERWAY_WIDTHS.get(way.tags.get("waterway", "stream"), WATERWAY_DEFAULT_WIDTH)
			if not chunk["water"].has(width):
				chunk["water"][width] = PackedVector2Array()
			_append_segments(chunk["water"][width], flat)
		elif way.tags.has("building"):
			# A rigid motion keeps a polygon's triangulation valid, so it is done
			# once here instead of every frame the building is on the map.
			var ring := flat
			if ring.size() > 3 and ring[0] == ring[ring.size() - 1]:
				ring = ring.slice(0, ring.size() - 1)
			var indices := Geometry2D.triangulate_polygon(ring)
			if indices.is_empty():
				continue
			_append_polygon(chunk["b_points"], chunk["b_indices"], ring, indices)
	for chunk: Dictionary in chunks.values():
		var colors := PackedColorArray()
		colors.resize((chunk["b_points"] as PackedVector2Array).size())
		colors.fill(BUILDING_FILL)
		chunk["b_colors"] = colors
	_rebuilt = {"center": center, "radius": cache_radius, "chunks": chunks.values()}


static func _new_chunk(bounds: Rect2) -> Dictionary:
	return {
		"bounds": bounds,
		"b_points": PackedVector2Array(),
		"b_indices": PackedInt32Array(),
		"water": {},
		"minor": PackedVector2Array(),
		"major": PackedVector2Array(),
	}


## Adds a triangulated polygon to a chunk's batched buildings. The arrays are
## taken as parameters because packed arrays are only shared by reference that
## way; appending to one pulled out of a dictionary would change a copy.
static func _append_polygon(points: PackedVector2Array, indices: PackedInt32Array,
		ring: PackedVector2Array, ring_indices: PackedInt32Array) -> void:
	var offset := points.size()
	for index: int in ring_indices:
		indices.append(index + offset)
	points.append_array(ring)


## Appends a polyline as separate segments (point pairs), the form draw_multiline
## takes, so a whole chunk's roads go out in one call.
static func _append_segments(out: PackedVector2Array, points: PackedVector2Array) -> void:
	for i: int in range(points.size() - 1):
		out.append(points[i])
		out.append(points[i + 1])


static func _to_xz(points: PackedVector3Array) -> PackedVector2Array:
	var flat := PackedVector2Array()
	flat.resize(points.size())
	for i: int in points.size():
		flat[i] = Vector2(points[i].x, points[i].z)
	return flat


static func _bounds_of(points: PackedVector2Array) -> Rect2:
	var bounds := Rect2(points[0], Vector2.ZERO)
	for p: Vector2 in points:
		bounds = bounds.expand(p)
	return bounds


## Maps world (x, z) to minimap pixels around the control's centre: the same
## projection as _world_to_minimap, as a transform so a whole layer can be drawn
## under it.
func _view_transform(car_pos: Vector3, car_angle: float, scale_factor: float, center: Vector2) -> Transform2D:
	var sin_a := sin(car_angle)
	var cos_a := cos(car_angle)
	var x_axis := Vector2(-cos_a, -sin_a) * scale_factor
	var y_axis := Vector2(sin_a, -cos_a) * scale_factor
	return Transform2D(x_axis, y_axis, center - (x_axis * car_pos.x + y_axis * car_pos.z))


func _paint_backdrop(layer: Control) -> void:
	var rect := Rect2(Vector2.ZERO, layer.size)
	var radius := _corner_radius()
	var rest := 1.0 - _expansion
	if rest > 0.0:
		_shadow_style.bg_color.a = 0.22 * rest
		_shadow_style.set_corner_radius_all(roundi(radius + 3.0))
		layer.draw_style_box(_shadow_style, Rect2(Vector2(0, 3), layer.size).grow(3))
	_backdrop_style.set_corner_radius_all(roundi(radius))
	_backdrop_style.bg_color.a = lerpf(BG_COLOR.a, 1.0, _expansion)
	layer.draw_style_box(_backdrop_style, rect)
	if rest > 0.0:
		layer.draw_arc(layer.size / 2.0, minf(layer.size.x, layer.size.y) / 4.0, 0, TAU, 64,
			Color(0.32, 0.38, 0.39, 0.25 * rest), 1, true)


## Only its alpha matters: the content layer is clipped to this shape.
func _paint_mask(layer: Control) -> void:
	_mask_style.set_corner_radius_all(roundi(_corner_radius()))
	layer.draw_style_box(_mask_style, Rect2(Vector2.ZERO, layer.size))


func _paint_content(layer: Control) -> void:
	if _car == null:
		return
	var scale_factor := _view_scale()
	var car_pos := _car.global_position
	var car_forward := _car.global_transform.basis.z
	var car_angle := atan2(car_forward.x, car_forward.z)
	var car_xz := Vector2(car_pos.x, car_pos.z)
	layer.draw_set_transform_matrix(_view_transform(car_pos, car_angle, scale_factor, size / 2.0))

	# Widths are in world units under this transform, so divide the scale back out.
	var px := 1.0 / scale_factor
	var canvas := layer.get_canvas_item()
	var reach := _world_reach()
	var near: Array = _visible_chunks.filter(
		func(chunk: Dictionary) -> bool: return (chunk["bounds"] as Rect2).grow(reach).has_point(car_xz))

	for chunk: Dictionary in near:
		if not (chunk["b_indices"] as PackedInt32Array).is_empty():
			RenderingServer.canvas_item_add_triangle_array(
				canvas, chunk["b_indices"], chunk["b_points"], chunk["b_colors"])
	for chunk: Dictionary in near:
		for width: float in chunk["water"]:
			layer.draw_multiline(chunk["water"][width], WATERWAY_COLOR, width * px, true)
	for chunk: Dictionary in near:
		if not (chunk["minor"] as PackedVector2Array).is_empty():
			layer.draw_multiline(chunk["minor"], ROAD_COLOR, 1.5 * px, true)
	for chunk: Dictionary in near:
		if not (chunk["major"] as PackedVector2Array).is_empty():
			layer.draw_multiline(chunk["major"], MAJOR_ROAD_COLOR, 2.5 * px, true)
	if _route_xz.size() >= 2:
		layer.draw_polyline(_route_xz, ROUTE_CASING, 6.0 * px, true)
		layer.draw_polyline(_route_xz, ROUTE_COLOR, 3.0 * px, true)


func _draw() -> void:
	if _car == null:
		return

	var center_pos := size / 2.0
	var half := center_pos
	var corner := _corner_radius()
	var scale_factor := _view_scale()
	var rest := 1.0 - _expansion

	var car_pos := _car.global_position

	# Car's forward direction in world space.
	# The car drives along its local +Z axis (car_controller.gd line 78).
	var car_forward := _car.global_transform.basis.z
	# atan2(x, z) gives the angle from +Z towards +X.
	var car_angle := atan2(car_forward.x, car_forward.z)

	# Set draw origin to center of the control
	draw_set_transform(center_pos)

	_draw_route_gates(car_pos, car_angle, scale_factor, half, corner)

	# Car indicator: triangle pointing up
	var grow := lerpf(1.0, 1.7, _expansion)
	draw_circle(Vector2.ZERO, 13 * grow, Color(0.835, 0.953, 0.42, 0.12))
	var tri_size := 7.0 * grow
	var tri := PackedVector2Array([
		Vector2(0, -tri_size * 1.4),
		Vector2(-tri_size * 0.7, tri_size * 0.7),
		Vector2(tri_size * 0.7, tri_size * 0.7),
	])
	draw_colored_polygon(tri, CAR_COLOR)

	# Border ring; it and its ticks belong to the corner map, so they fade out
	# as the map fills the screen.
	if rest > 0.0:
		var border := BORDER_COLOR
		border.a *= rest
		_border_style.border_color = border
		_border_style.set_corner_radius_all(roundi(corner))
		draw_style_box(_border_style, Rect2(-half, size))
		for i in range(36):
			var direction := Vector2.from_angle(TAU * float(i) / 36.0)
			var rim := _rim_distance(direction, half, corner)
			var length := 7.0 if i % 3 == 0 else 3.0
			draw_line(direction * (rim - length), direction * (rim - 2), border, 1, true)

	# North indicator: red arrow pointing toward true north, drawn near the
	# rim. The minimap rotates with the car, so north spins with the heading.
	# See _draw_north_arrow() / _world_to_minimap() for the direction math.
	_draw_north_arrow(car_angle, half, corner)

	_draw_scale_bar(scale_factor, half)

	draw_set_transform(Vector2.ZERO)


## A labelled bar of SCALE_BAR_* length along the bottom-left of the map, in the
## player's display units, so distances on the map can be judged at a glance.
func _draw_scale_bar(scale_factor: float, half: Vector2) -> void:
	var bar_m := SCALE_BAR_US_M if Units.is_us() else SCALE_BAR_METRIC_M
	var start := Vector2(-half.x + 12.0, half.y - 14.0)
	var end := start + Vector2(bar_m * scale_factor, 0.0)
	draw_line(start, end, BORDER_COLOR, 2.0, true)
	draw_string(ThemeDB.fallback_font, start + Vector2(0.0, -5.0),
		Units.format_short_m(bar_m), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, BORDER_COLOR)


## The gates still to come and, when the next gate is beyond the map's edge, a
## marker on the rim pointing at it. (The course line itself is part of the
## clipped map content.)
func _draw_route_gates(car_pos: Vector3, car_angle: float, scale_factor: float,
		half: Vector2, corner: float) -> void:
	if _route.is_empty():
		return
	var last := _route_gates.size() - 1
	for i: int in range(last, _next_gate - 1, -1):
		var p := _world_to_minimap(_route_gates[i], car_pos, car_angle, scale_factor)
		if _box_distance(p, half, corner) > -4.0:
			continue
		var color := FINISH_COLOR if i == last else ROUTE_COLOR
		if i == _next_gate:
			draw_circle(p, 7.0, ROUTE_CASING)
			draw_arc(p, 7.0, 0, TAU, 24, color, 2.5, true)
		else:
			draw_circle(p, 3.5, color)
	if _next_gate > last:
		return
	var next := _world_to_minimap(_route_gates[_next_gate], car_pos, car_angle, scale_factor)
	if _box_distance(next, half, corner) > -4.0:
		var dir := next.normalized()
		var rim := _rim_distance(dir, half, corner)
		var tip := dir * (rim - 3.0)
		var side := Vector2(-dir.y, dir.x) * 6.0
		var base := dir * (rim - 15.0)
		draw_colored_polygon(PackedVector2Array([tip, base + side, base - side]), ROUTE_COLOR)


## Returns the on-screen unit vector that points toward true north for a given
## car heading. Derived by mapping a world point due north of the car
## (dx=0, dz=-1) through _world_to_minimap():
##   sx = -(0*cos - (-1)*sin) = -sin(car_angle)
##   sy = -(0*sin + (-1)*cos) =  cos(car_angle)
## Kept as a pure static helper so the direction math can be unit-tested.
static func north_screen_direction(car_angle: float) -> Vector2:
	return Vector2(-sin(car_angle), cos(car_angle))


## Draws a red arrow near the rim pointing toward true north.
## Assumes draw_set_transform() has already placed the origin at the minimap
## center. Direction comes from north_screen_direction().
func _draw_north_arrow(car_angle: float, half: Vector2, corner: float) -> void:
	# Unit vector on screen pointing toward north.
	var north_dir := north_screen_direction(car_angle)
	# Perpendicular, used to fan out the arrowhead base.
	var side_dir := Vector2(-north_dir.y, north_dir.x)

	# The arrow tip pokes past the rim; the base sits inside it. The arrow is
	# drawn unclipped (unlike the map geometry) so it can spill over the border.
	# Fullscreen, the rim is the edge of the screen, so the arrow moves inside it.
	var tip_dist := _rim_distance(north_dir, half, corner) + lerpf(6.6, -24.0, _expansion)
	var arrow_len := 14.52
	var half_width := 7.26

	var tip := north_dir * tip_dist
	var base := north_dir * (tip_dist - arrow_len)
	var left := base + side_dir * half_width
	var right := base - side_dir * half_width

	var arrow := PackedVector2Array([tip, left, right])
	draw_colored_polygon(arrow, NORTH_COLOR)
	# White outline around the triangle (close the loop back to the tip).
	var outline := PackedVector2Array([tip, left, right, tip])
	draw_polyline(outline, NORTH_BORDER_COLOR, 1.5, true)


func _world_to_minimap(world_pos: Vector3, car_pos: Vector3, car_angle: float, scale_factor: float) -> Vector2:
	var dx := world_pos.x - car_pos.x
	var dz := world_pos.z - car_pos.z

	# Project offset onto car's local axes:
	#   car_forward in XZ = (sin(car_angle), cos(car_angle))  from basis.z
	#   car_right in XZ   = (cos(car_angle), -sin(car_angle))
	#
	# Screen mapping:
	#   screen X = -dot(offset, car_right)   (negated to match world handedness)
	#   screen Y = -dot(offset, car_forward) (ahead = screen up = -Y)

	var sin_a := sin(car_angle)
	var cos_a := cos(car_angle)
	var sx := -(dx * cos_a - dz * sin_a)
	var sy := -(dx * sin_a + dz * cos_a)

	return Vector2(sx, sy) * scale_factor
