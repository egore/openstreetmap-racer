class_name ParkingHandler
extends OSMWayHandler

## amenity=parking ways → flat colored polygon, draped onto terrain when a DEM
## is present (PolygonUtils).
##
## Parking is matched before the generic AreaHandler so its dedicated naming and
## slightly raised y-offset (0.015 vs 0.01) are preserved.
##
## Not every car park is a lot on the ground. A multi-storey one mapped without a
## building of its own is raised as a building (with walls, roof and collider)
## of its building:levels, DEFAULT_LEVELS when untagged. An underground one
## cannot be seen from the street and is skipped.
##
## A paved surface lot is painted with parking stalls (parking_lot.gdshader),
## laid out along its longest edge so the rows line up with the lot rather than
## with the world axes. The material keeps the ground layering of the flat fill
## (no depth writes, the lot's render_priority), so the lot still paints over
## the landcover around it and never flickers against it.

const ParkingLotShader: Shader = preload("res://scripts/shaders/parking_lot.gdshader")

## Storeys of a multi-storey car park that does not say how many it has.
const DEFAULT_LEVELS := 4

## surface=* values painted with stalls; untagged lots count as asphalt. Gravel,
## grass and other soft lots keep the plain fill.
const PAVED_SURFACES := ["asphalt", "paved", "concrete", "concrete:plates", "paving_stones"]

## Lots smaller than two stalls get no markings.
const MIN_STRIPED_AREA := 25.0

func handler_name() -> String:
	return "parking"


static func is_parking(way: OSMParser.OSMWay) -> bool:
	return way.tags.get("amenity", "") == "parking"


func matches(way: OSMParser.OSMWay, _ctx: OSMTileContext) -> bool:
	return is_parking(way)


func build(way: OSMParser.OSMWay, ctx: OSMTileContext) -> Node3D:
	var points := PolygonUtils.way_to_points(way.node_ids, ctx.osm_data.nodes)
	match String(way.tags.get("parking", "surface")):
		"underground":
			return null
		"multi-storey":
			if ctx.building_builder != null:
				return _build_multi_storey(way, points, ctx)
	var color := PolygonUtils.get_area_color(way.tags)
	# Parking ranks high in the ground layer stack (paints over landcover) and
	# still gets the smaller-patch tiebreak — see PolygonUtils.ground_render_priority.
	var priority := roundi(PolygonUtils.ground_render_priority(
		way.tags, PolygonUtils.polygon_area_xz(points)))
	var mesh_instance: MeshInstance3D
	if ctx.has_terrain:
		mesh_instance = PolygonUtils.build_terrain_draped_mesh(
			points, color, ctx.osm_data.height_provider, ctx.grid_step, 0.015, ctx.tile_clip, priority)
	else:
		mesh_instance = PolygonUtils.build_flat_polygon_mesh(points, color, 0.015, true, priority)
	if mesh_instance != null:
		mesh_instance.name = "Parking_%d" % way.id
		if has_stalls(way, points):
			mesh_instance.material_override = stall_material(points, priority)
	return mesh_instance


## True for a paved surface lot big enough to paint stalls on.
static func has_stalls(way: OSMParser.OSMWay, points: PackedVector3Array) -> bool:
	if String(way.tags.get("parking", "surface")) != "surface":
		return false
	if String(way.tags.get("surface", "asphalt")) not in PAVED_SURFACES:
		return false
	return PolygonUtils.polygon_area_xz(points) >= MIN_STRIPED_AREA


## The frame the stalls are laid out in: rows along the polygon's longest edge
## ("axis", a unit XZ direction), starting at that edge's first corner
## ("origin", XZ).
static func stall_frame(points: PackedVector3Array) -> Dictionary:
	var best_len := -1.0
	var axis := Vector2.RIGHT
	var origin := Vector2.ZERO
	for i: int in range(points.size() - 1):
		var a := Vector2(points[i].x, points[i].z)
		var b := Vector2(points[i + 1].x, points[i + 1].z)
		var edge_len := a.distance_to(b)
		if edge_len > best_len:
			best_len = edge_len
			axis = (b - a) / edge_len if edge_len > 0.0 else Vector2.RIGHT
			origin = a
	return {"axis": axis, "origin": origin}


## A striped asphalt material for one lot, layered like the ground fills.
static func stall_material(points: PackedVector3Array, render_priority: int) -> ShaderMaterial:
	var frame := stall_frame(points)
	var mat := ShaderMaterial.new()
	mat.shader = ParkingLotShader
	mat.set_shader_parameter("row_axis", frame["axis"])
	mat.set_shader_parameter("row_origin", frame["origin"])
	mat.render_priority = clampi(render_priority, -128, 127)
	return mat


## The car park as a building=parking of its levels, so it gets the same walls,
## roof, terrain footing and collider as any mapped building.
func _build_multi_storey(
		way: OSMParser.OSMWay, points: PackedVector3Array, ctx: OSMTileContext) -> Node3D:
	var tags := way.tags.duplicate()
	tags["building"] = "parking"
	if String(tags.get("building:levels", "")).to_int() <= 0:
		tags["building:levels"] = str(DEFAULT_LEVELS)
	var building := ctx.building_builder.build_building_from_polygon(
		points, tags, way.id, BuildingNeighborhood.for_data(ctx.osm_data))
	if building != null:
		building.name = "Parking_%d" % way.id
	return building
