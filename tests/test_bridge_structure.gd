extends GdUnitTestSuite

## BridgeStructure: what is built under and beside a raised road, and the bodies
## that make it solid.

const BridgeStructure := preload("res://scripts/bridge_structure.gd")

const SKIN := 0.02


## A straight deck along +Z, `length` metres long with a station every 8 m,
## `width` wide, at `height` above flat ground. The edges carry the surface
## height (skin included), as the ribbon builder's do.
func _deck(length: float, width: float, height: float, lift: float = -1.0) -> Dictionary:
	var left: Array = []
	var right: Array = []
	var lifts := PackedFloat32Array()
	var n := ceili(length / 8.0) + 1
	for i: int in range(n):
		var z := length * float(i) / float(n - 1)
		left.append(Vector3(-width * 0.5, height + SKIN, z))
		right.append(Vector3(width * 0.5, height + SKIN, z))
		lifts.append(height if lift < 0.0 else lift)
	return {"left": left, "right": right, "lift": lifts}


func _shape_count(root: Node3D) -> int:
	var body := root.get_node_or_null("Collision")
	return body.get_child_count() if body != null else 0


func _bounds(shape: ConvexPolygonShape3D) -> AABB:
	var box := AABB(shape.points[0], Vector3.ZERO)
	for p: Vector3 in shape.points:
		box = box.expand(p)
	return box


func _structure(deck: Dictionary, kind: int, style: int = BridgeStructure.STYLE_ROAD) -> Node3D:
	return BridgeStructure.build([deck], kind, Callable(), style)


func test_a_flush_deck_needs_no_structure() -> void:
	assert_object(_structure(_deck(100.0, 8.0, 0.0), BridgeStructure.KIND_BRIDGE)).is_null()


func test_a_raised_deck_is_solid() -> void:
	var s := _structure(_deck(100.0, 8.0, 3.0), BridgeStructure.KIND_BRIDGE)
	assert_object(s).is_not_null()
	assert_int(_shape_count(s)).is_greater(0)
	s.free()


func test_the_deck_collider_reaches_the_surface_and_is_thin() -> void:
	var s := _structure(_deck(40.0, 8.0, 6.0), BridgeStructure.KIND_BRIDGE)
	var found := false
	for col: Node in s.get_node("Collision").get_children():
		var box := _bounds((col as CollisionShape3D).shape as ConvexPolygonShape3D)
		# The deck slab: as wide as the deck, topped at the surface, not a column.
		if absf(box.size.x - 8.0) < 0.1 and box.size.y < 1.2:
			assert_float(box.end.y).is_equal_approx(6.0 + SKIN, 0.001)
			found = true
	s.free()
	assert_bool(found).override_failure_message("no deck slab found").is_true()


func test_parapets_keep_the_car_on_a_high_deck() -> void:
	var with_walls := _structure(_deck(40.0, 8.0, 6.0), BridgeStructure.KIND_BRIDGE)
	var count_with := _shape_count(with_walls)
	with_walls.free()
	var low := _structure(_deck(40.0, 8.0, 6.0, 0.3), BridgeStructure.KIND_BRIDGE)
	var count_low := _shape_count(low)
	low.free()
	# Above PARAPET_MIN_LIFT each segment gets a wall each side; below it, none.
	assert_int(count_with).is_greater(count_low)


func test_a_waterway_deck_has_no_parapets() -> void:
	var road := _structure(_deck(40.0, 8.0, 6.0), BridgeStructure.KIND_BRIDGE, BridgeStructure.STYLE_ROAD)
	var water := _structure(_deck(40.0, 8.0, 6.0), BridgeStructure.KIND_BRIDGE, BridgeStructure.STYLE_WATER)
	var road_shapes := _shape_count(road)
	var water_shapes := _shape_count(water)
	road.free()
	water.free()
	assert_int(water_shapes).is_less(road_shapes)


func test_piers_stand_under_a_high_deck() -> void:
	# 100 m of deck 6 m up: a pier is a tall narrow column from the ground to the
	# underside, so there is a collider much taller than a slab or a wall.
	var s := _structure(_deck(100.0, 8.0, 6.0), BridgeStructure.KIND_BRIDGE)
	var columns := 0
	for col: Node in s.get_node("Collision").get_children():
		var box := _bounds((col as CollisionShape3D).shape as ConvexPolygonShape3D)
		if box.size.y > 4.0 and box.size.x < 4.0:
			columns += 1
			assert_float(box.position.y).is_less(0.0)   # footed below the ground
	s.free()
	assert_int(columns).is_greater(0)


func test_a_low_deck_has_no_piers() -> void:
	var s := _structure(_deck(100.0, 8.0, 1.0), BridgeStructure.KIND_BRIDGE)
	for col: Node in s.get_node("Collision").get_children():
		var box := _bounds((col as CollisionShape3D).shape as ConvexPolygonShape3D)
		assert_float(box.size.y).override_failure_message("a pier under a low deck").is_less(2.0)
	s.free()


func test_an_embankment_is_solid_down_to_the_ground() -> void:
	# A ramp is filled, not a slab on stilts: the car must not be able to drive in
	# underneath it.
	var s := _structure(_deck(40.0, 8.0, 3.0), BridgeStructure.KIND_EMBANKMENT)
	var deepest := INF
	for col: Node in s.get_node("Collision").get_children():
		var box := _bounds((col as CollisionShape3D).shape as ConvexPolygonShape3D)
		if absf(box.size.x - 8.0) < 0.1:
			deepest = minf(deepest, box.position.y)
	s.free()
	assert_float(deepest).override_failure_message("embankment does not reach the ground").is_less(0.0)


func test_the_mesh_has_geometry() -> void:
	var s := _structure(_deck(40.0, 8.0, 3.0), BridgeStructure.KIND_BRIDGE)
	var body := s.get_node_or_null("Body") as MeshInstance3D
	var ok := body != null and body.mesh.get_surface_count() > 0
	s.free()
	assert_bool(ok).is_true()


func test_a_skyway_has_a_body_but_nothing_to_hit() -> void:
	var s := _structure(_deck(30.0, 3.0, 6.0), BridgeStructure.KIND_SKYWAY)
	assert_object(s).is_not_null()
	assert_object(s.get_node_or_null("Body")) \
		.override_failure_message("the deck slab is drawn").is_not_null()
	assert_int(_shape_count(s)) \
		.override_failure_message("no collider: cars pass underneath").is_equal(0)
	s.free()
