extends GdUnitTestSuite

## AI cars on a hill. The route a car follows is the road's OSM nodes joined by
## straight lines, but the ground under them is a terrain mesh, so on a long run
## between two nodes the route cuts through a rise. The car has to ride the ground,
## not the route: placed or driven along the route it ends up inside the terrain,
## the collider throws it out, and that reads as a hit - over and over, so the car
## never gets over the hill.

const TrafficCarScene := preload("res://scenes/traffic_car.tscn")

const _CELL := 6.25
const _HILL_START := 60.0
const _HILL_LENGTH := 40.0
const _HILL_HEIGHT := 2.0
const _ROAD_LENGTH := 200.0

var _ground_bodies: Array[Node] = []


## Height of the terrain mesh: the hill sampled at the grid vertices and joined by
## straight lines, as the real terrain is.
func _ground_height(x: float, _z: float) -> float:
	var cell := floorf(x / _CELL)
	return lerpf(_hill(cell * _CELL), _hill((cell + 1.0) * _CELL), x / _CELL - cell)


func _hill(x: float) -> float:
	var u := clampf((x - _HILL_START) / _HILL_LENGTH, 0.0, 1.0)
	return _HILL_HEIGHT * pow(sin(PI * u), 2.0)


func _terrain() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for gz in range(8):
		for gx in range(int(_ROAD_LENGTH / _CELL) + 2):
			var x0 := gx * _CELL
			var x1 := x0 + _CELL
			var z0 := (gz - 4) * _CELL
			var z1 := z0 + _CELL
			var a := Vector3(x0, _hill(x0), z0)
			var b := Vector3(x1, _hill(x1), z0)
			var c := Vector3(x0, _hill(x0), z1)
			var d := Vector3(x1, _hill(x1), z1)
			for v: Vector3 in [a, d, c, a, b, d]:
				st.add_vertex(v)
	st.generate_normals()
	var shape := st.commit().create_trimesh_shape()
	shape.backface_collision = true
	var body := StaticBody3D.new()
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)
	add_child(body)
	auto_free(body)


## Two nodes, far apart, on flat ground: the straight chord through the hill.
func _chord_route() -> PackedVector3Array:
	return PackedVector3Array([Vector3(0, 0, 0), Vector3(_ROAD_LENGTH, 0, 0)])


func _car_on_hill(start: float, detailed: bool) -> TrafficCar:
	var car: TrafficCar = TrafficCarScene.instantiate()
	add_child(car)
	auto_free(car)
	car.cruise_speed = 8.0
	car.ground_sampler = _ground_height
	car.set_route(_chord_route(), start)
	if detailed:
		car.set_detailed(true)
	return car


func test_a_cheap_car_sits_on_the_ground_not_on_the_route() -> void:
	var car := _car_on_hill(_HILL_START + _HILL_LENGTH * 0.5, false)
	var ground := _ground_height(car.global_position.x, 0.0)
	assert_float(ground).override_failure_message("the hill should be under the car").is_greater(1.0)
	assert_float(car.global_position.y - car._ride_height).is_between(ground - 0.01, ground + 0.1)


func test_a_cheap_car_pitches_with_the_slope() -> void:
	var car := _car_on_hill(_HILL_START + _HILL_LENGTH * 0.25, false)
	var forward := -car.global_transform.basis.z
	assert_float(forward.y).override_failure_message("a car on the way up the hill points up").is_greater(0.1)


func test_a_detailed_car_drives_over_the_hill_without_being_hit() -> void:
	_terrain()
	var car := _car_on_hill(_HILL_START - 15.0, true)
	var worst_height_error := 0.0
	var crashed_at := INF
	for i in range(int(11.0 * 60.0)):
		await get_tree().physics_frame
		if car.is_crashed():
			crashed_at = minf(crashed_at, car.global_position.x)
		var x := car.global_position.x
		if x > _HILL_START - 10.0 and x < _HILL_START + _HILL_LENGTH + 10.0:
			var ride := car.global_position.y - car._ride_height - _ground_height(x, 0.0)
			worst_height_error = maxf(worst_height_error, absf(ride))
	assert_float(crashed_at).override_failure_message("the car was hit at x=%.1f" % crashed_at).is_equal(INF)
	assert_float(car.global_position.x).override_failure_message(
		"the car should be well past the hill").is_greater(_HILL_START + _HILL_LENGTH + 10.0)
	assert_float(worst_height_error).override_failure_message(
		"the car should ride on the terrain over the whole hill").is_less(0.25)


func test_a_detailed_car_stopped_on_the_hill_is_not_a_crash_when_it_sets_off_again() -> void:
	_terrain()
	var car := _car_on_hill(_HILL_START + _HILL_LENGTH * 0.4, true)
	for i in range(30):
		await get_tree().physics_frame
		car.set_constraint(0.0, 0.0, true)
	var stopped_at := car.global_position
	for i in range(60):
		await get_tree().physics_frame
		car.set_constraint(0.0, 0.0, true)
	assert_float(car.global_position.distance_to(stopped_at)).override_failure_message(
		"a held car should stay put").is_less(0.5)
	assert_bool(car.is_crashed()).is_false()
	car.set_constraint(INF, 0.0, false)
	var crashed_at := INF
	for i in range(240):
		await get_tree().physics_frame
		if car.is_crashed():
			crashed_at = minf(crashed_at, car.global_position.x)
	assert_float(crashed_at).override_failure_message("crashed pulling away at x=%.1f" % crashed_at).is_equal(INF)
	assert_float(car.global_position.x).is_greater(stopped_at.x + 10.0)


func test_without_a_terrain_the_car_rides_its_route() -> void:
	var car: TrafficCar = TrafficCarScene.instantiate()
	add_child(car)
	auto_free(car)
	car.set_route(PackedVector3Array([Vector3(0, 1, 0), Vector3(100, 1, 0)]), 50.0)
	assert_float(car.global_position.y).is_equal_approx(1.0 + car._ride_height, 0.01)


# ─── Bridges ─────────────────────────────────────────────────────────────────

## A deck at 5 m over flat ground: the route runs along it.
func _deck_car(with_deck_sampler: bool) -> TrafficCar:
	var car: TrafficCar = TrafficCarScene.instantiate()
	add_child(car)
	auto_free(car)
	car.cruise_speed = 8.0
	car.ground_sampler = func(_x: float, _z: float) -> float: return 0.0
	if with_deck_sampler:
		car.deck_sampler = func(_x: float, _z: float, route_y: float) -> float:
			return 5.0 if absf(route_y - 5.0) < 1.2 else NAN
	car.set_route(PackedVector3Array([Vector3(0, 5, 0), Vector3(_ROAD_LENGTH, 5, 0)]), 50.0)
	return car


func test_a_car_on_a_bridge_rides_the_deck_not_the_ground_below() -> void:
	var car := _deck_car(true)
	assert_float(car.global_position.y - car._ride_height).is_between(4.9, 5.2)


func test_without_the_deck_the_car_would_sit_on_the_ground() -> void:
	var car := _deck_car(false)
	assert_float(car.global_position.y - car._ride_height).is_less(0.2)
