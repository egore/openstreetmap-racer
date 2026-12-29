class_name OSMVegetationPlacer
extends RefCounted

## Trees and shrubs: natural=tree and natural=shrub nodes, natural=tree_row ways,
## natural=shrubbery beds and forests (natural=wood, landuse=forest). Scrub keeps
## PolygonUtils' cheap balls.
##
## plan() is pure data and runs on the tile-streaming worker. build() turns the
## plan into one MultiMesh per model and one StaticBody3D carrying a trunk
## collider per street tree, on the main thread. Forest trees have no colliders
## and are built by ForestTrees, as impostors with full models only up close.

const RoadProfileScript := preload("res://scripts/road_profile.gd")

## Trunk radii from openclou's tree scenes; birch has none there, so it borrows
## a slim trunk close to the poplar's.
const SPECIES := {
	"oak": {
		"trunk": 0.36,
		"models": [
			"res://scenes/models/tree-oak_1.blend",
			"res://scenes/models/tree-oak_2.blend",
			"res://scenes/models/tree-oak_3.blend",
		],
	},
	"birch": {
		"trunk": 0.2,
		"models": [
			"res://scenes/models/tree-birch_1.blend",
			"res://scenes/models/tree-birch_2.blend",
			"res://scenes/models/tree-birch_3.blend",
		],
	},
	"poplar": {
		"trunk": 0.23,
		"models": [
			"res://scenes/models/tree-poplar_1.blend",
			"res://scenes/models/tree-poplar_2.blend",
			"res://scenes/models/tree-poplar_3.blend",
		],
	},
	"pine": {
		"trunk": 0.25,
		"models": [
			"res://scenes/models/tree-pine_1.blend",
			"res://scenes/models/tree-pine_2.blend",
			"res://scenes/models/tree-pine_3.blend",
		],
	},
	"shrub": {
		"trunk": 0.0,
		"models": [
			"res://scenes/models/shrub-1.blend",
			"res://scenes/models/shrub-2.blend",
			"res://scenes/models/shrub-3.blend",
		],
	},
}

const BROADLEAVED: Array[String] = ["oak", "birch", "poplar"]
const NEEDLELEAVED: Array[String] = ["pine"]
const ANY_TREE: Array[String] = ["oak", "birch", "poplar", "pine"]
## Poplars line streets and fields; they're rare in woodland.
const FOREST_BROADLEAVED: Array[String] = ["oak", "birch"]
const FOREST_MIXED: Array[String] = ["oak", "birch", "pine"]

## OSM genus (Latin, lower case) -> the closest model we have.
const GENUS := {
	"quercus": "oak", "fagus": "oak", "carpinus": "oak", "castanea": "oak",
	"acer": "oak", "tilia": "oak", "aesculus": "oak", "platanus": "oak",
	"fraxinus": "oak", "ulmus": "oak", "juglans": "oak", "robinia": "oak",
	"betula": "birch", "alnus": "birch", "sorbus": "birch", "prunus": "birch",
	"malus": "birch", "pyrus": "birch", "salix": "birch", "crataegus": "birch",
	"populus": "poplar",
	"pinus": "pine", "picea": "pine", "abies": "pine", "larix": "pine",
	"pseudotsuga": "pine", "taxus": "pine", "thuja": "pine", "cedrus": "pine",
}

## Gap between the trees of a natural=tree_row that maps no trees of its own.
const TREE_ROW_SPACING := 9.0
## Shrubs per m² in a natural=shrubbery bed, and a cap for huge beds.
const SHRUBBERY_DENSITY := 0.12
const MAX_SHRUBS_PER_AREA := 200
## Forest trees per m², about one per 20 m².
const FOREST_DENSITY := 0.05
## A forest tree this close to a carriageway edge is left out, not moved: roads
## through woods are cut through them.
const FOREST_ROAD_CLEARANCE := 1.0
## How far beyond the carriageway edge a trunk (or a shrub's centre) must stand.
## OSM street trees are often mapped a metre into the road; without this they
## would block lanes, and with trunk colliders, traffic.
const TREE_KERB_CLEARANCE := 0.75
const SHRUB_KERB_CLEARANCE := 1.0
## A plant still on a road after this many pushes is dropped.
const MAX_PUSHES := 4
## Tagged heights scale the model, within reason.
const MIN_HEIGHT_SCALE := 0.6
const MAX_HEIGHT_SCALE := 1.8
## Untagged plants vary this much in size, so a row of one model isn't uniform.
const SIZE_JITTER := 0.15
const TRUNK_HEIGHT := 3.5
const _ROAD_CELL := 32.0


class Plant:
	var model: String
	var position: Vector3
	var yaw: float
	## Tagged height in metres, or 0 for the model's own height.
	var height: float = 0.0
	## Size factor applied when height is 0.
	var jitter: float = 1.0
	## Collider radius at model scale; 0 for no collider.
	var trunk_radius: float = 0.0
	## Part of a forest: drawn by ForestTrees, never collides.
	var forest: bool = false


## Whether a way is planted here rather than rendered as an area.
static func is_tree_row(way: OSMParser.OSMWay) -> bool:
	return way.tags.get("natural", "") == "tree_row"


## Plan every plant in one tile.
##
## `nodes`      – the tile's tagged standalone nodes.
## `ways`       – the tile's ways (tree rows and shrubbery are picked out).
## `way_nodes`  – id -> OSMNode resolving those ways.
## `roads`      – road ways around the tile (the junction halo), to keep clear of.
## `road_nodes` – id -> OSMNode resolving the roads.
## `pins`       – junction node ids, so the road shape matches the drawn one.
## `clip_rect`  – [min_x, max_x, min_z, max_z]; tree rows and beds crossing
##                several tiles only plant inside this one.
## `hp`         – nullable; when ready, plants stand on the terrain mesh.
## `relations`  – the tile's relations (forest multipolygons are picked out).
## `way_index`  – id -> OSMWay resolving the relations' members.
static func plan(
		nodes: Array, ways: Array, way_nodes: Dictionary,
		roads: Array, road_nodes: Dictionary, pins: Dictionary,
		clip_rect: Array, hp: HeightProvider,
		relations: Array = [], way_index: Dictionary = {}) -> Array[Plant]:
	var plants: Array[Plant] = []
	for node: OSMParser.OSMNode in nodes:
		var natural: String = node.tags.get("natural", "")
		if natural == "tree":
			plants.append(_tree(node.tags, node.id, 0, node.local_pos))
		elif natural == "shrub":
			plants.append(_shrub(node.id, 0, node.local_pos))
	# A forest ring that is also part of a forest multipolygon is planted once,
	# with the relation, which knows its holes.
	var in_forest_relation := {}
	for rel: OSMParser.OSMRelation in relations:
		if PolygonUtils.is_forest(rel.tags):
			for member: Dictionary in rel.members:
				if member["type"] == "way":
					in_forest_relation[member["ref"]] = true
	for way: OSMParser.OSMWay in ways:
		if is_tree_row(way):
			_plant_row(way, way_nodes, clip_rect, plants)
		elif way.tags.get("natural", "") == "shrubbery" \
				and OSMWayHandler.is_closed_way(way):
			_plant_bed(way, way_nodes, clip_rect, plants)
		elif PolygonUtils.is_forest(way.tags) and OSMWayHandler.is_closed_way(way) \
				and not in_forest_relation.has(way.id):
			_plant_forest(way.id, way.tags, [way], [], way_nodes, clip_rect, plants)
	for rel: OSMParser.OSMRelation in relations:
		if PolygonUtils.is_forest(rel.tags) and rel.tags.get("type", "") == "multipolygon":
			var outers: Array = []
			var inners: Array = []
			for member: Dictionary in rel.members:
				if member["type"] != "way" or not way_index.has(member["ref"]):
					continue
				if member["role"] == "outer":
					outers.append(way_index[member["ref"]])
				elif member["role"] == "inner":
					inners.append(way_index[member["ref"]])
			_plant_forest(rel.id, rel.tags, outers, inners, way_nodes, clip_rect, plants)
	if plants.is_empty():
		return plants

	var index := _index_roads(roads, road_nodes, pins)
	var kept: Array[Plant] = []
	for plant: Plant in plants:
		if plant.forest:
			if _road_overlap(Vector2(plant.position.x, plant.position.z),
					FOREST_ROAD_CLEARANCE, index) > 0.0:
				continue
			if hp != null and hp.is_ready():
				plant.position.y = hp.sample_mesh_height(plant.position.x, plant.position.z)
			kept.append(plant)
			continue
		var clearance := TREE_KERB_CLEARANCE if plant.trunk_radius > 0.0 \
			else SHRUB_KERB_CLEARANCE
		var p: Variant = _clear_of_roads(plant.position, clearance, index)
		if p == null:
			continue
		plant.position = p
		if hp != null and hp.is_ready():
			plant.position.y = hp.sample_mesh_height(plant.position.x, plant.position.z)
		kept.append(plant)
	return kept


## The species a tree's tags call for: genus/species/taxon first, then
## leaf_type, else broadleaved (the commonest street tree by far).
static func species_for(tags: Dictionary, salt: int) -> String:
	for key: String in ["genus", "species", "taxon"]:
		var latin := str(tags.get(key, "")).strip_edges().to_lower()
		if latin.is_empty():
			continue
		var genus := latin.split(" ")[0]
		if GENUS.has(genus):
			return GENUS[genus]
	var pool := BROADLEAVED
	match str(tags.get("leaf_type", "")):
		"needleleaved":
			pool = NEEDLELEAVED
		"mixed", "leafless":
			pool = ANY_TREE
	return pool[_hash(salt, 1) % pool.size()]


static func _tree(tags: Dictionary, id: int, i: int, pos: Vector3) -> Plant:
	var plant := _plant(species_for(tags, id), id, i, pos)
	plant.height = _parse_height(str(tags.get("height", "")))
	return plant


static func _shrub(id: int, i: int, pos: Vector3) -> Plant:
	return _plant("shrub", id, i, pos)


static func _plant(species: String, id: int, i: int, pos: Vector3) -> Plant:
	var def: Dictionary = SPECIES[species]
	var models: Array = def["models"]
	var h := _hash(id, i)
	var plant := Plant.new()
	plant.model = models[h % models.size()]
	plant.position = pos
	plant.yaw = float((h >> 8) % 3600) / 3600.0 * TAU
	plant.jitter = 1.0 + SIZE_JITTER * (float((h >> 20) % 1001) / 500.0 - 1.0)
	plant.trunk_radius = def["trunk"]
	return plant


static func _hash(id: int, i: int) -> int:
	return hash(Vector2i(id & 0x7fffffff, (id >> 31) ^ (i * 7919))) & 0x7fffffff


## A tree row whose trees are mapped as nodes is planted by those nodes alone.
## Otherwise one species is spaced evenly along it, as rows usually are.
static func _plant_row(
		way: OSMParser.OSMWay, way_nodes: Dictionary, clip_rect: Array,
		plants: Array[Plant]) -> void:
	for nid: int in way.node_ids:
		if way_nodes.has(nid) and way_nodes[nid].tags.get("natural", "") == "tree":
			return
	var points := PolygonUtils.way_to_points(way.node_ids, way_nodes)
	if points.size() < 2:
		return
	var length := 0.0
	for k: int in range(points.size() - 1):
		length += points[k].distance_to(points[k + 1])
	var count := maxi(1, roundi(length / TREE_ROW_SPACING) + 1)
	var step := length / float(count - 1) if count > 1 else 0.0
	var species := species_for(way.tags, way.id)
	var height := _parse_height(str(way.tags.get("height", "")))
	var seg := 0
	var seg_start := 0.0
	for i: int in range(count):
		var along := step * float(i) if count > 1 else length * 0.5
		while seg < points.size() - 2 \
				and seg_start + points[seg].distance_to(points[seg + 1]) < along:
			seg_start += points[seg].distance_to(points[seg + 1])
			seg += 1
		var seg_len := points[seg].distance_to(points[seg + 1])
		var t := clampf((along - seg_start) / seg_len, 0.0, 1.0) if seg_len > 0.0 else 0.0
		var p := points[seg].lerp(points[seg + 1], t)
		if not _in_rect(p, clip_rect):
			continue
		var plant := _plant(species, way.id, i, p)
		plant.height = height
		plants.append(plant)


static func _plant_bed(
		way: OSMParser.OSMWay, way_nodes: Dictionary, clip_rect: Array,
		plants: Array[Plant]) -> void:
	var points := PolygonUtils.way_to_points(way.node_ids, way_nodes)
	if points.size() < 4:
		return
	var clip: Variant = clip_rect if clip_rect.size() >= 4 else null
	var spots := PolygonUtils._scatter_points_in_polygon(
		points, null, SHRUBBERY_DENSITY, clip)
	for i: int in range(mini(spots.size(), MAX_SHRUBS_PER_AREA)):
		var p := spots[i]
		p.y = points[0].y
		plants.append(_shrub(way.id, i, p))


## Scatter trees over a forest's outer rings, skipping its inner ones (clearings,
## lakes). The species follow the area's leaf_type.
static func _plant_forest(
		id: int, tags: Dictionary, outers: Array, inners: Array,
		way_nodes: Dictionary, clip_rect: Array, plants: Array[Plant]) -> void:
	var holes: Array[PackedVector2Array] = []
	for inner: OSMParser.OSMWay in inners:
		var ring := PackedVector2Array()
		for p: Vector3 in PolygonUtils.way_to_points(inner.node_ids, way_nodes):
			ring.append(Vector2(p.x, p.z))
		if ring.size() >= 3:
			holes.append(ring)
	var pool := FOREST_MIXED
	match str(tags.get("leaf_type", "")):
		"needleleaved":
			pool = NEEDLELEAVED
		"broadleaved":
			pool = FOREST_BROADLEAVED
	var clip: Variant = clip_rect if clip_rect.size() >= 4 else null
	var n := 0
	for outer: OSMParser.OSMWay in outers:
		var points := PolygonUtils.way_to_points(outer.node_ids, way_nodes)
		if points.size() < 4:
			continue
		for p: Vector3 in PolygonUtils._scatter_points_in_polygon(
				points, null, FOREST_DENSITY, clip):
			n += 1
			var in_hole := false
			for hole: PackedVector2Array in holes:
				if Geometry2D.is_point_in_polygon(Vector2(p.x, p.z), hole):
					in_hole = true
					break
			if in_hole:
				continue
			p.y = points[0].y
			var plant := _plant(pool[_hash(id, n) % pool.size()], id, n, p)
			plant.trunk_radius = 0.0
			plant.forest = true
			plants.append(plant)


static func _in_rect(p: Vector3, rect: Array) -> bool:
	if rect.size() < 4:
		return true
	return p.x >= rect[0] and p.x < rect[1] and p.z >= rect[2] and p.z < rect[3]


## Bucket the drivable carriageway segments (2D, with half-width) by grid cell.
static func _index_roads(
		roads: Array, road_nodes: Dictionary, pins: Dictionary) -> Dictionary:
	var index := {}
	for way: OSMParser.OSMWay in roads:
		if not RoadProfileScript.is_drivable(way) or RoadProfileScript.is_tunnel(way):
			continue
		var half := RoadProfileScript.width_for(way) * 0.5
		var pts := RoadCentreline.of_way(way, road_nodes, pins).points
		for k: int in range(pts.size() - 1):
			var a := Vector2(pts[k].x, pts[k].z)
			var b := Vector2(pts[k + 1].x, pts[k + 1].z)
			var seg := [a, b, half]
			var lo := (a.min(b) - Vector2.ONE * half) / _ROAD_CELL
			var hi := (a.max(b) + Vector2.ONE * half) / _ROAD_CELL
			for cx: int in range(floori(lo.x), floori(hi.x) + 1):
				for cz: int in range(floori(lo.y), floori(hi.y) + 1):
					var cell := Vector2i(cx, cz)
					if not index.has(cell):
						index[cell] = []
					index[cell].append(seg)
	return index


## Push a point out of any carriageway (plus clearance) it stands on, along the
## shortest way out. Returns null when the pushes don't free it, e.g. a tree
## mapped in the middle of a junction.
static func _clear_of_roads(pos: Vector3, clearance: float, index: Dictionary) -> Variant:
	var p := Vector2(pos.x, pos.z)
	for _push: int in range(MAX_PUSHES + 1):
		var out := [Vector2.ZERO]
		if _road_overlap(p, clearance, index, out) <= 0.0:
			return Vector3(p.x, pos.y, p.y)
		p += out[0] * 1.001
	return null


## How far a point lies inside the nearest carriageway grown by `clearance`
## (0 when clear). When `out` is given, its first element is set to the
## shortest move that clears that carriageway.
static func _road_overlap(
		p: Vector2, clearance: float, index: Dictionary, out: Array = []) -> float:
	var worst := 0.0
	var cell := Vector2i(floori(p.x / _ROAD_CELL), floori(p.y / _ROAD_CELL))
	for seg: Array in index.get(cell, []):
		var a: Vector2 = seg[0]
		var b: Vector2 = seg[1]
		var reach: float = float(seg[2]) + clearance
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d := p.distance_to(q)
		if reach - d <= worst:
			continue
		worst = reach - d
		if not out.is_empty():
			var away := p - q
			if away.length() < 0.001:
				away = (b - a).orthogonal()
			out[0] = q + away.normalized() * reach - p
	return worst


## Metres from an OSM height value ("12", "12 m", "40'", "40 ft"); 0 if unknown.
static func _parse_height(value: String) -> float:
	var s := value.strip_edges().to_lower()
	if s.is_empty():
		return 0.0
	if s.ends_with("'") or s.ends_with("ft"):
		return s.replace("ft", "").replace("'", "").strip_edges().to_float() * 0.3048
	if s.ends_with("m"):
		s = s.left(s.length() - 1).strip_edges()
	return s.to_float() if s.is_valid_float() else 0.0


# ─── Scene nodes (main thread) ──────────────────────────────────────────────

## path -> { "mesh": Mesh, "height": float }
static var _models: Dictionary = {}


## Build one tile's plants. Returns null when there are none.
static func build(plants: Array) -> Node3D:
	if plants.is_empty():
		return null
	var by_model := {}
	var forest: Array = []
	for plant: Plant in plants:
		if plant.forest:
			forest.append(plant)
			continue
		if not by_model.has(plant.model):
			by_model[plant.model] = []
		by_model[plant.model].append(plant)

	var root := Node3D.new()
	root.name = "Vegetation"
	var trunks := StaticBody3D.new()
	trunks.name = "TreeTrunks"
	for path: String in by_model:
		var model := _model(path)
		if model.is_empty():
			continue
		var group: Array = by_model[path]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = model["mesh"]
		mm.instance_count = group.size()
		for i: int in range(group.size()):
			var plant: Plant = group[i]
			var s := scale_for(plant)
			var basis := Basis(Vector3.UP, plant.yaw).scaled(Vector3.ONE * s)
			mm.set_instance_transform(i, Transform3D(basis, plant.position))
			if plant.trunk_radius > 0.0:
				trunks.add_child(_trunk(plant, s))
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "%s_x%d" % [path.get_file().get_basename(), group.size()]
		mmi.multimesh = mm
		root.add_child(mmi)
	if trunks.get_child_count() > 0:
		root.add_child(trunks)
	else:
		trunks.free()
	var woods := ForestTrees.build(ForestTrees.layout(forest))
	if woods != null:
		root.add_child(woods)
	if root.get_child_count() == 0:
		root.free()
		return null
	return root


## The factor a plant's model is drawn at: its tagged height over the model's,
## or its size jitter when untagged.
static func scale_for(plant: Plant) -> float:
	var model_height: float = _model(plant.model).get("height", 0.0)
	if plant.height > 0.0 and model_height > 0.0:
		return clampf(plant.height / model_height, MIN_HEIGHT_SCALE, MAX_HEIGHT_SCALE)
	return plant.jitter


static func _trunk(plant: Plant, s: float) -> CollisionShape3D:
	var shape := CylinderShape3D.new()
	shape.radius = plant.trunk_radius * s
	shape.height = TRUNK_HEIGHT * s
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position = plant.position + Vector3.UP * shape.height * 0.5
	return col


## The mesh of a model scene, or null if it has none.
static func model_mesh(path: String) -> Mesh:
	return _model(path).get("mesh", null)


static func _model(path: String) -> Dictionary:
	if _models.has(path):
		return _models[path]
	var entry := {}
	var scene := load(path) as PackedScene
	if scene != null:
		var inst := scene.instantiate()
		var mi := _first_mesh(inst)
		if mi != null and mi.mesh != null:
			entry = { "mesh": mi.mesh, "height": mi.mesh.get_aabb().end.y }
		inst.free()
	if entry.is_empty():
		push_warning("OSMVegetationPlacer: no mesh in %s" % path)
	_models[path] = entry
	return entry


static func _first_mesh(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node
	for child in node.get_children():
		var found := _first_mesh(child)
		if found != null:
			return found
	return null
