extends GdUnitTestSuite

## BuildingSurfaceUV keeps a CPU copy of every building surface and re-projects
## their UVs. A builder may hand it a surface with no triangles at all (the
## half-hipped roof's gable patches, when the hips take the whole end): that
## must give an empty mesh, not arrays of nulls that crash the next stage.

const BuildingSurfaceUVScript := preload("res://scripts/building_surface_uv.gd")


func _empty_tool() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_material(StandardMaterial3D.new())
	return st


func test_an_empty_surface_commits_to_an_empty_mesh() -> void:
	var mi: MeshInstance3D = auto_free(MeshInstance3D.new())
	var mesh := BuildingSurfaceUVScript.commit(_empty_tool(), mi)
	assert_int(mesh.get_surface_count()).is_equal(0)
	assert_array(mi.get_meta(BuildingSurfaceUVScript.CPU_SURFACES_META)) \
		.override_failure_message("no surface is remembered for an empty tool").is_empty()
	assert_int(BuildingSurfaceUVScript.faces_of(mi).size()).is_equal(0)


func test_projecting_an_empty_surface_is_harmless() -> void:
	var root: Node3D = auto_free(Node3D.new())
	var mi := MeshInstance3D.new()
	mi.name = "Gables"
	mi.mesh = BuildingSurfaceUVScript.commit(_empty_tool(), mi)
	root.add_child(mi)
	BuildingSurfaceUVScript.apply(root, Vector3.ZERO, Vector3.RIGHT)
	assert_int(mi.mesh.get_surface_count()).is_equal(0)
	assert_array(mi.get_meta(BuildingSurfaceUVScript.CPU_SURFACES_META)).is_empty()


func test_degenerate_triangles_leave_no_surface() -> void:
	# Every triangle collapses to a line: nothing is left to keep.
	var st := _empty_tool()
	for p: Vector3 in [Vector3.ZERO, Vector3(1, 0, 0), Vector3(2, 0, 0)]:
		st.add_vertex(p)
	var root: Node3D = auto_free(Node3D.new())
	var mi := MeshInstance3D.new()
	mi.mesh = BuildingSurfaceUVScript.commit(st, mi)
	root.add_child(mi)
	BuildingSurfaceUVScript.apply(root, Vector3.ZERO, Vector3.RIGHT)
	assert_int(mi.mesh.get_surface_count()).is_equal(0)
	assert_int(BuildingSurfaceUVScript.faces_of(mi).size()).is_equal(0)


func test_a_half_hipped_building_builds_cleanly() -> void:
	var data := OSMParser.OSMData.new()
	var corners := [Vector3(0, 0, 0), Vector3(12, 0, 0), Vector3(12, 0, 8), Vector3(0, 0, 8)]
	for i: int in corners.size():
		var node := OSMParser.OSMNode.new()
		node.id = i + 1
		node.local_pos = corners[i]
		data.nodes[node.id] = node
	var way := OSMParser.OSMWay.new()
	way.id = 5150
	way.node_ids = [1, 2, 3, 4, 1] as Array[int]
	way.tags = {"building": "house", "building:levels": "2", "roof:shape": "half-hipped", "roof:height": "3.5"}
	var building: Node3D = auto_free(OSMBuildingBuilder.new().build_building_from_way(way, data))
	assert_object(building).is_not_null()
	var roof := building.get_node_or_null("Roof") as MeshInstance3D
	assert_object(roof).is_not_null()
	assert_int(roof.mesh.get_surface_count()).is_equal(1)
