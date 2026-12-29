extends GdUnitTestSuite

## Unit tests for GrassField's CPU side: which geometry reaches the grass mask,
## the clump mesh the blades are drawn from, and the instance grid layout. The
## blade placement itself happens in grass.gdshader and is checked visually with
## tools/grass_shots.gd.

const GrassFieldScript := preload("res://scripts/grass_field.gd")


func test_mark_ground_adds_mask_layer_to_geometry() -> void:
	var root := Node3D.new()
	var mesh := MeshInstance3D.new()
	var nested := Node3D.new()
	var deep := MultiMeshInstance3D.new()
	root.add_child(mesh)
	root.add_child(nested)
	nested.add_child(deep)

	GrassFieldScript.mark_ground(root)

	for gi: GeometryInstance3D in [mesh, deep]:
		assert_int(gi.layers & GrassFieldScript.MASK_LAYER) \
			.override_failure_message("%s is on the mask layer" % gi.get_class()) \
			.is_equal(GrassFieldScript.MASK_LAYER)
		assert_int(gi.layers & 1) \
			.override_failure_message("normal cameras still see %s" % gi.get_class()) \
			.is_equal(1)
	root.free()


func test_mark_ground_skips_labels() -> void:
	# Labels billboard towards the mask camera too and would stamp text into it.
	var root := Node3D.new()
	var label := Label3D.new()
	root.add_child(label)
	GrassFieldScript.mark_ground(root)
	assert_int(label.layers & GrassFieldScript.MASK_LAYER).is_equal(0)
	root.free()


func test_grass_and_mask_layers_are_disjoint() -> void:
	# The grass must stay out of the mask, or blades leaning over a kerb would
	# paint it green and let the grass creep onto the road.
	assert_int(GrassFieldScript.MASK_LAYER & GrassFieldScript.GRASS_LAYER).is_equal(0)
	assert_int(GrassFieldScript.GRASS_LAYER & 1).is_equal(0)


func test_clump_mesh_blades_rise_from_the_ground() -> void:
	var mesh := GrassFieldScript.build_clump_mesh(5)
	var arrays := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	# Three segments per blade: two quads plus a tip triangle, 15 vertices.
	assert_int(verts.size()).is_equal(5 * 15)

	var aabb := mesh.get_aabb()
	assert_float(aabb.position.y).override_failure_message("roots on the ground") \
		.is_equal_approx(0.0, 0.001)
	assert_float(aabb.end.y).override_failure_message("grass, not a meadow of reeds") \
		.is_between(0.2, 0.45)
	assert_float(maxf(aabb.size.x, aabb.size.z)).override_failure_message("a compact clump") \
		.is_less(0.7)

	# UV.y is the height ramp the shader colours and sways by.
	for i: int in range(verts.size()):
		assert_bool(uvs[i].y >= 0.0 and uvs[i].y <= 1.0).is_true()
		if is_zero_approx(verts[i].y):
			assert_float(uvs[i].y).is_equal_approx(0.0, 0.001)


func test_clump_mesh_is_deterministic() -> void:
	var a := GrassFieldScript.build_clump_mesh(4).surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var b := GrassFieldScript.build_clump_mesh(4).surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	assert_bool(a == b).override_failure_message("same clump every run").is_true()


func test_grid_covers_radius_with_even_size() -> void:
	for case: Array in [[22.0, 0.26], [54.0, 0.6], [10.0, 0.3]]:
		var n := GrassFieldScript.grid_size(case[0], case[1])
		assert_int(n % 2).is_equal(0)
		assert_float(float(n) * case[1]).is_greater_equal(case[0] * 2.0)


func test_set_enabled_hides_and_shows_both_fields() -> void:
	var field: GrassFieldScript = auto_free(GrassFieldScript.new())
	add_child(field)
	field.set_enabled(false)
	assert_bool(field._near.visible or field._far.visible).is_false()
	field.set_enabled(true)
	assert_bool(field._near.visible and field._far.visible).is_true()


func test_far_field_fits_inside_mask() -> void:
	# The shader can only grow grass where the mask has been rendered. The mask
	# re-centres in MASK_SNAP steps, so the camera can sit up to half a step
	# (on both axes) off its centre.
	var field := GrassFieldScript.new()
	var worst_offset := sqrt(2.0) * GrassFieldScript.MASK_SNAP * 0.5
	var reach := field.far_radius + field.far_spacing + worst_offset + 0.5
	assert_float(reach).is_less(GrassFieldScript.MASK_SIZE * 0.5)
	# Whole mask texels per step, so re-centring never shifts the raster.
	var texels := GrassFieldScript.MASK_SNAP / (GrassFieldScript.MASK_SIZE / GrassFieldScript.MASK_RESOLUTION)
	assert_float(texels).is_equal(roundf(texels))
	field.free()
