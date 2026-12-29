extends GdUnitTestSuite

## BuildingFader hides a building behind a ghost shell only while it stands
## between the active camera and the car.

const TopDownCameraScript := preload("res://scripts/top_down_camera.gd")


func _rectangle(origin: Vector3, size: Vector2) -> PackedVector3Array:
	var points := PackedVector3Array()
	for p: Vector3 in [Vector3.ZERO, Vector3(size.x, 0, 0), Vector3(size.x, 0, size.y), Vector3(0, 0, size.y), Vector3.ZERO]:
		points.append(origin + p)
	return points


## A 10 m x 8 m building spanning x 0..10, z 0..8, 12 m tall.
func _building(origin := Vector3.ZERO) -> Node3D:
	var tags := {"building": "yes", "height": "12", "roof:shape": "flat"}
	var building := OSMBuildingBuilder.new().build_building_from_polygon(
		_rectangle(origin, Vector2(10, 8)), tags, 7)
	add_child(auto_free(building))
	return building


func _fader(car: Node3D) -> BuildingFader:
	var fader := BuildingFader.new()
	add_child(auto_free(fader))
	fader.target_path = fader.get_path_to(car)
	fader._ready()
	fader.set_process(false)
	return fader


func _car(at: Vector3) -> Node3D:
	var car := Node3D.new()
	add_child(auto_free(car))
	car.global_position = at
	return car


func _camera(at: Vector3, looking_at: Vector3) -> Camera3D:
	var camera := Camera3D.new()
	add_child(auto_free(camera))
	camera.look_at_from_position(at, looking_at)
	camera.current = true
	return camera


func test_buildings_join_the_group_when_built() -> void:
	var building := _building()
	assert_bool(building.is_in_group(BuildingFader.GROUP)).is_true()


func test_building_between_camera_and_car_fades_then_returns() -> void:
	var building := _building()
	var walls := building.get_node("Walls") as MeshInstance3D
	var original := walls.material_override
	var car := _car(Vector3(5, 0, -10))
	var camera := _camera(Vector3(5, 3, 20), car.global_position)
	var fader := _fader(car)

	fader.scan()
	assert_bool(fader.is_faded(walls)).is_true()
	assert_object(walls.material_override.shader).is_same(BuildingFader.CUTAWAY_SHADER)

	camera.global_position = Vector3(5, 3, -30)
	camera.look_at(car.global_position)
	fader.scan()
	assert_bool(fader.is_faded(walls)).is_false()
	assert_object(walls.material_override).is_same(original)


func test_building_beside_the_sightline_stays_solid() -> void:
	var building := _building(Vector3(30, 0, 0))
	var walls := building.get_node("Walls") as MeshInstance3D
	var car := _car(Vector3(5, 0, -10))
	_camera(Vector3(5, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.scan()
	assert_bool(fader.is_faded(walls)).is_false()


func test_camera_inside_a_building_fades_it() -> void:
	var building := _building()
	var walls := building.get_node("Walls") as MeshInstance3D
	var car := _car(Vector3(5, 0, -10))
	_camera(Vector3(5, 3, 4), car.global_position)
	var fader := _fader(car)
	fader.scan()
	assert_bool(fader.is_faded(walls)).is_true()


func test_every_mesh_of_a_faded_building_is_covered() -> void:
	var building := _building()
	var car := _car(Vector3(5, 0, -10))
	_camera(Vector3(5, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.scan()
	var meshes := building.find_children("*", "MeshInstance3D", true, false)
	assert_array(meshes).is_not_empty()
	for mesh: MeshInstance3D in meshes:
		assert_object(mesh.material_override).is_same(fader._material)


func test_orthogonal_camera_sights_along_the_cars_own_ray() -> void:
	var building := _building()
	var walls := building.get_node("Walls") as MeshInstance3D
	var car := _car(Vector3(5, 0, 40))
	var camera: Camera3D = TopDownCameraScript.new()
	add_child(auto_free(camera))
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 40.0
	camera.global_basis = TopDownCameraScript.desired_basis(0.0, 35.264)
	var centre := car.global_position + Vector3.UP * 0.7
	# Follow smoothing leaves the camera off to one side of the car, so the
	# segment from its position would miss a roof that is over the car.
	camera.global_position = centre + camera.global_basis.z * 120.0 + camera.global_basis.x * 60.0
	camera.set_process(false)
	camera.current = true
	var fader := _fader(car)
	assert_vector(BuildingFader.eye_position(camera, centre)).is_equal_approx(
		centre + camera.global_basis.z * 120.0, Vector3.ONE * 0.01)

	# Where the car's ray passes 5 m above the ground.
	var on_ray := centre + camera.global_basis.z * (4.3 / sin(deg_to_rad(35.264)))
	building.global_position = Vector3(on_ray.x - 5, 0, on_ray.z - 4)
	fader.scan()
	assert_bool(fader.is_faded(walls)).is_true()


func test_faded_buildings_are_restored_when_the_fader_leaves() -> void:
	var building := _building()
	var walls := building.get_node("Walls") as MeshInstance3D
	var original := walls.material_override
	var car := _car(Vector3(5, 0, -10))
	_camera(Vector3(5, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.scan()
	assert_object(walls.material_override).is_not_same(original)
	fader.restore_all()
	assert_object(walls.material_override).is_same(original)


func test_a_freed_building_is_forgotten() -> void:
	var building := _building()
	var car := _car(Vector3(5, 0, -10))
	_camera(Vector3(5, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.scan()
	assert_int(fader._views.size()).is_equal(1)
	building.free()
	fader.scan()
	assert_int(fader._views.size()).is_equal(0)
