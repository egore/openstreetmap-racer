extends GdUnitTestSuite

## ForestFader publishes the camera-to-car sight line that the tree shaders
## clear trees from.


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


func _fader(car: Node3D) -> ForestFader:
	var fader := ForestFader.new()
	add_child(auto_free(fader))
	fader.target_path = fader.get_path_to(car)
	fader._ready()
	fader.set_process(false)
	return fader


func test_sight_line_runs_from_the_camera_to_the_car() -> void:
	var car := _car(Vector3(4, 0, -10))
	_camera(Vector3(4, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.update()
	assert_vector(fader.eye).is_equal_approx(Vector3(4, 3, 20), Vector3.ONE * 0.001)
	assert_vector(fader.target).is_equal_approx(
		Vector3(4, fader.target_height, -10), Vector3.ONE * 0.001)


func test_orthogonal_camera_sights_along_its_own_axis() -> void:
	var car := _car(Vector3(0, 0, 0))
	var camera := _camera(Vector3(30, 40, 30), Vector3(10, 0, 10))
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	var fader := _fader(car)
	fader.update()
	var along := (fader.eye - fader.target).normalized()
	assert_vector(along).is_equal_approx(camera.global_basis.z, Vector3.ONE * 0.001)


func test_no_camera_leaves_an_empty_line() -> void:
	var car := _car(Vector3(1, 0, 1))
	var fader := _fader(car)
	fader._target = null
	fader.eye = Vector3(1, 2, 3)
	fader.update()
	assert_vector(fader.eye).is_equal(Vector3.ZERO)
	assert_vector(fader.target).is_equal(Vector3.ZERO)


func test_leaving_the_tree_clears_the_line() -> void:
	var car := _car(Vector3(4, 0, -10))
	_camera(Vector3(4, 3, 20), car.global_position)
	var fader := _fader(car)
	fader.update()
	remove_child(fader)
	assert_vector(fader.eye).is_equal(Vector3.ZERO)
	assert_vector(fader.target).is_equal(Vector3.ZERO)
