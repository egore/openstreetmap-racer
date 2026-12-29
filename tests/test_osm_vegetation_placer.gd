extends GdUnitTestSuite

## OSMVegetationPlacer plants street trees and shrubs. What matters: the tags pick
## the species, trees never stand on a carriageway (they have trunk colliders),
## tree rows are planted only where their trees aren't mapped one by one, and
## the scene is batched per model with one collider per tree and none per shrub.

const OSMParser := preload("res://scripts/osm_parser.gd")
const RoadProfile := preload("res://scripts/road_profile.gd")
const Placer := preload("res://scripts/osm_vegetation_placer.gd")


func _node(id: int, x: float, z: float, tags: Dictionary = {}) -> OSMParser.OSMNode:
	var n := OSMParser.OSMNode.new()
	n.id = id
	n.local_pos = Vector3(x, 0.0, z)
	n.tags = tags
	return n


func _way(id: int, node_ids: Array, tags: Dictionary) -> OSMParser.OSMWay:
	var w := OSMParser.OSMWay.new()
	w.id = id
	var ids: Array[int] = []
	for n: int in node_ids:
		ids.append(n)
	w.node_ids = ids
	w.tags = tags
	return w


func _plan(nodes: Array, ways: Array = [], way_nodes: Dictionary = {},
		roads: Array = [], road_nodes: Dictionary = {}) -> Array:
	return Placer.plan(nodes, ways, way_nodes, roads, road_nodes, {}, [], null)


## A straight residential street along x = 0..100 at z = 0.
func _street() -> Array:
	var nodes := {900: _node(900, 0, 0), 901: _node(901, 100, 0)}
	return [[_way(90, [900, 901], {"highway": "residential"})], nodes]


func _species(plant: Placer.Plant) -> String:
	return plant.model.get_file().get_basename().split("-")[1].split("_")[0] \
		if plant.model.get_file().begins_with("tree-") else "shrub"


func test_leaf_type_and_genus_pick_the_model() -> void:
	assert_str(Placer.species_for({"leaf_type": "needleleaved"}, 1)).is_equal("pine")
	assert_str(Placer.species_for({"genus": "Betula"}, 1)).is_equal("birch")
	assert_str(Placer.species_for({"species": "Quercus robur"}, 1)).is_equal("oak")
	assert_str(Placer.species_for({"genus": "Populus", "leaf_type": "needleleaved"}, 1)) \
		.is_equal("poplar")
	for id: int in range(50):
		assert_array(Placer.BROADLEAVED).contains([Placer.species_for({}, id)])


func test_shrubs_have_no_collider_and_trees_do() -> void:
	var plants := _plan([
		_node(1, 0, 0, {"natural": "tree"}),
		_node(2, 10, 0, {"natural": "shrub"}),
		_node(3, 20, 0, {"amenity": "bench"}),
	])
	assert_int(plants.size()).is_equal(2)
	assert_float(plants[0].trunk_radius).is_greater(0.0)
	assert_str(_species(plants[1])).is_equal("shrub")
	assert_float(plants[1].trunk_radius).is_equal(0.0)


func test_planting_is_the_same_every_time() -> void:
	var a: Placer.Plant = _plan([_node(77, 5, 5, {"natural": "tree"})])[0]
	var b: Placer.Plant = _plan([_node(77, 5, 5, {"natural": "tree"})])[0]
	assert_str(a.model).is_equal(b.model)
	assert_float(a.yaw).is_equal(b.yaw)
	assert_float(a.jitter).is_equal(b.jitter)


func test_a_tree_mapped_on_the_road_is_moved_beside_it() -> void:
	# Street trees are often mapped a metre into the carriageway. With a trunk
	# collider left there, cars and traffic would hit it in their lane.
	var street := _street()
	var half := RoadProfile.width_for(street[0][0]) * 0.5
	var plants := _plan([_node(1, 50, half - 1.0, {"natural": "tree"})],
		[], {}, street[0], street[1])
	assert_int(plants.size()).is_equal(1)
	assert_float(plants[0].position.x).is_equal_approx(50.0, 0.001)
	assert_float(plants[0].position.z) \
		.is_greater_equal(half + Placer.TREE_KERB_CLEARANCE - 0.001)
	assert_float(plants[0].position.z).is_less(half + Placer.TREE_KERB_CLEARANCE + 0.05)


func test_a_tree_clear_of_the_road_stays_put() -> void:
	var street := _street()
	var plants := _plan([_node(1, 50, 9.0, {"natural": "tree"})],
		[], {}, street[0], street[1])
	assert_vector(plants[0].position).is_equal(Vector3(50, 0, 9))


func test_a_tree_between_two_close_roads_is_dropped() -> void:
	var nodes := {
		900: _node(900, 0, 0), 901: _node(901, 100, 0),
		902: _node(902, 0, 6), 903: _node(903, 100, 6),
	}
	var roads := [
		_way(90, [900, 901], {"highway": "residential"}),
		_way(91, [902, 903], {"highway": "residential"}),
	]
	assert_array(_plan([_node(1, 50, 3, {"natural": "tree"})], [], {}, roads, nodes)) \
		.is_empty()


func test_an_unmapped_tree_row_is_planted_evenly() -> void:
	var nodes := {1: _node(1, 0, 20), 2: _node(2, 90, 20)}
	var row := _way(5, [1, 2], {"natural": "tree_row", "leaf_type": "needleleaved"})
	var plants := _plan([], [row], nodes)
	assert_int(plants.size()).is_equal(11)
	for i: int in range(plants.size()):
		assert_float(plants[i].position.x).is_equal_approx(9.0 * i, 0.001)
		assert_str(_species(plants[i])).is_equal("pine")


func test_a_tree_row_with_mapped_trees_adds_none() -> void:
	var nodes := {
		1: _node(1, 0, 20, {"natural": "tree"}), 2: _node(2, 45, 20),
		3: _node(3, 90, 20, {"natural": "tree"}),
	}
	var row := _way(5, [1, 2, 3], {"natural": "tree_row"})
	assert_array(_plan([], [row], nodes)).is_empty()


func test_a_tree_row_is_only_planted_inside_its_tile() -> void:
	var nodes := {1: _node(1, 0, 20), 2: _node(2, 90, 20)}
	var row := _way(5, [1, 2], {"natural": "tree_row"})
	var plants := Placer.plan([], [row], nodes, [], {}, {}, [40.0, 240.0, 0.0, 200.0], null)
	assert_int(plants.size()).is_equal(6)
	for plant: Placer.Plant in plants:
		assert_float(plant.position.x).is_greater_equal(40.0)


func test_a_shrubbery_bed_is_planted_with_shrubs() -> void:
	var nodes := {
		1: _node(1, 0, 0), 2: _node(2, 20, 0), 3: _node(3, 20, 20), 4: _node(4, 0, 20),
	}
	var bed := _way(5, [1, 2, 3, 4, 1], {"natural": "shrubbery"})
	var plants := _plan([], [bed], nodes)
	assert_int(plants.size()).is_greater(10)
	for plant: Placer.Plant in plants:
		assert_str(_species(plant)).is_equal("shrub")


func test_a_tree_row_is_not_an_area() -> void:
	var row := _way(5, [1, 2], {"natural": "tree_row"})
	assert_bool(AreaHandler.is_area(row)).is_false()


func test_build_batches_per_model_with_one_trunk_per_tree() -> void:
	var plants := _plan([
		_node(1, 0, 0, {"natural": "tree", "leaf_type": "needleleaved"}),
		_node(2, 10, 0, {"natural": "tree", "leaf_type": "needleleaved"}),
		_node(3, 20, 0, {"natural": "tree", "leaf_type": "needleleaved"}),
		_node(4, 30, 0, {"natural": "shrub"}),
	])
	var root := auto_free(Placer.build(plants)) as Node3D
	assert_object(root).is_not_null()
	var instances := 0
	var models := {}
	for plant: Placer.Plant in plants:
		models[plant.model] = true
	var trunks: StaticBody3D = null
	for child in root.get_children():
		if child is MultiMeshInstance3D:
			instances += (child as MultiMeshInstance3D).multimesh.instance_count
		elif child is StaticBody3D:
			trunks = child
	assert_int(root.get_child_count()).is_equal(models.size() + 1)
	assert_int(instances).is_equal(4)
	assert_object(trunks).is_not_null()
	assert_int(trunks.get_child_count()).is_equal(3)


func test_a_tagged_height_scales_the_tree() -> void:
	var plants := _plan([_node(1, 0, 0, {"natural": "tree", "genus": "Quercus", "height": "10"})])
	var model := auto_free((load(plants[0].model) as PackedScene).instantiate()) as Node
	var mesh: Mesh = (model.get_child(0) as MeshInstance3D).mesh
	assert_float(mesh.get_aabb().end.y * Placer.scale_for(plants[0])) \
		.is_equal_approx(10.0, 0.01)
	var root := auto_free(Placer.build(plants)) as Node3D
	var trunk := root.get_node("TreeTrunks").get_child(0) as CollisionShape3D
	assert_float((trunk.shape as CylinderShape3D).height) \
		.is_equal_approx(Placer.TRUNK_HEIGHT * Placer.scale_for(plants[0]), 0.001)
	assert_float((trunk.shape as CylinderShape3D).height) \
		.is_greater(Placer.TRUNK_HEIGHT)


# ─── Forests ─────────────────────────────────────────────────────────────────

func _square(first_id: int, x0: float, z0: float, side: float) -> Dictionary:
	return {
		first_id: _node(first_id, x0, z0),
		first_id + 1: _node(first_id + 1, x0 + side, z0),
		first_id + 2: _node(first_id + 2, x0 + side, z0 + side),
		first_id + 3: _node(first_id + 3, x0, z0 + side),
	}


func _ring(id: int, first_id: int, tags: Dictionary) -> OSMParser.OSMWay:
	return _way(id, [first_id, first_id + 1, first_id + 2, first_id + 3, first_id], tags)


func test_a_forest_is_planted_without_colliders() -> void:
	var nodes := _square(1, 0, 0, 60)
	var wood := _ring(5, 1, {"natural": "wood", "leaf_type": "needleleaved"})
	var plants := _plan([], [wood], nodes)
	# 3600 m² at one tree per 20 m².
	assert_int(plants.size()).is_between(140, 220)
	for plant: Placer.Plant in plants:
		assert_bool(plant.forest).is_true()
		assert_float(plant.trunk_radius).is_equal(0.0)
		assert_str(_species(plant)).is_equal("pine")


func test_a_road_through_a_forest_has_no_trees_on_it() -> void:
	var nodes := _square(1, 0, -30, 60)
	var street := _street()
	nodes.merge(street[1])
	var half := RoadProfile.width_for(street[0][0]) * 0.5
	var wood := _ring(5, 1, {"landuse": "forest"})
	var plants := _plan([], [wood], nodes, street[0], street[1])
	assert_int(plants.size()).is_greater(100)
	for plant: Placer.Plant in plants:
		assert_float(absf(plant.position.z)) \
			.is_greater_equal(half + Placer.FOREST_ROAD_CLEARANCE)


func test_a_forest_multipolygon_leaves_its_clearing_empty() -> void:
	var nodes := _square(1, 0, 0, 80)
	nodes.merge(_square(11, 20, 20, 40))
	var outer := _ring(5, 1, {})
	var inner := _ring(6, 11, {})
	var rel := OSMParser.OSMRelation.new()
	rel.id = 9
	rel.tags = {"type": "multipolygon", "landuse": "forest"}
	rel.members = [
		{"type": "way", "ref": 5, "role": "outer"},
		{"type": "way", "ref": 6, "role": "inner"},
	]
	var plants := Placer.plan([], [outer, inner], nodes, [], {}, {}, [], null,
		[rel], {5: outer, 6: inner})
	assert_int(plants.size()).is_greater(150)
	for plant: Placer.Plant in plants:
		var p := plant.position
		assert_bool(p.x > 20 and p.x < 60 and p.z > 20 and p.z < 60) \
			.override_failure_message("tree at (%.1f, %.1f) in the clearing" % [p.x, p.z]) \
			.is_false()


func test_a_forest_ring_in_a_forest_relation_is_planted_once() -> void:
	var nodes := _square(1, 0, 0, 60)
	var ring := _ring(5, 1, {"landuse": "forest"})
	var rel := OSMParser.OSMRelation.new()
	rel.id = 9
	rel.tags = {"type": "multipolygon", "landuse": "forest"}
	rel.members = [{"type": "way", "ref": 5, "role": "outer"}]
	var alone := _plan([], [ring], nodes)
	var both := Placer.plan([], [ring], nodes, [], {}, {}, [], null, [rel], {5: ring})
	assert_int(both.size()).is_equal(alone.size())


func test_every_tree_model_has_an_impostor() -> void:
	for species: String in Placer.SPECIES:
		if species == "shrub":
			continue
		for model: String in Placer.SPECIES[species]["models"]:
			assert_int(ForestTrees.row_of(model)) \
				.override_failure_message("%s has no impostor" % model) \
				.is_greater_equal(0)


func test_impostor_frames_match_the_models() -> void:
	# A model changed without re-running tools/bake_tree_impostors.py would
	# draw its impostor at the wrong size.
	var info: Resource = load(ForestTrees.ATLAS_INFO)
	var models: PackedStringArray = info.get_meta("models")
	var frames: PackedFloat32Array = info.get_meta("frame")
	for i: int in range(models.size()):
		var mesh := Placer.model_mesh(models[i])
		var radius := 0.0
		var height := 0.0
		for s: int in range(mesh.get_surface_count()):
			for v: Vector3 in mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array:
				radius = maxf(radius, Vector2(v.x, v.z).length())
				height = maxf(height, v.y)
		assert_float(frames[i]).override_failure_message(models[i]) \
			.is_equal_approx(maxf(2.0 * radius, height) * 1.06, 0.02)


func test_forest_build_has_one_impostor_batch_and_near_chunks() -> void:
	var nodes := _square(1, 0, 0, 100)
	var plants := _plan([], [_ring(5, 1, {"natural": "wood"})], nodes)
	var root := auto_free(Placer.build(plants)) as Node3D
	var forest := root.get_node("Forest")
	var impostors := 0
	var near := 0
	for child in forest.get_children():
		var mmi := child as MultiMeshInstance3D
		if mmi.name.begins_with("Impostors"):
			impostors += 1
			assert_int(mmi.multimesh.instance_count).is_equal(plants.size())
		else:
			assert_float(mmi.visibility_range_end).is_greater(ForestTrees.NEAR_FADE_END)
			near += mmi.multimesh.instance_count
	assert_int(impostors).is_equal(1)
	assert_int(near).is_equal(plants.size())
	assert_object(root.get_node_or_null("TreeTrunks")).is_null()
