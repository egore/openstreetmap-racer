extends GdUnitTestSuite

## The vehicle catalogue and the models built from it.


func _rng(seed_value: int = 1) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = seed_value
	return r


func test_traffic_has_vehicles_of_clearly_different_sizes() -> void:
	var rng := _rng()
	var shortest := INF
	var longest := 0.0
	for i in range(300):
		var s := TrafficVehicleSpec.random(rng, 9.0)
		shortest = minf(shortest, s.length)
		longest = maxf(longest, s.length)
	assert_float(shortest).is_less(4.0)
	assert_float(longest).is_greater(6.0)


func test_every_kind_is_picked_on_a_wide_road() -> void:
	var rng := _rng()
	var seen := {}
	for i in range(3000):
		seen[TrafficVehicleSpec.random(rng, 9.0).kind] = true
	assert_int(seen.size()).is_equal(TrafficVehicleSpec.CATALOGUE.size())


func test_big_vehicles_stay_off_narrow_roads() -> void:
	var rng := _rng()
	for i in range(500):
		var s := TrafficVehicleSpec.random(rng, 5.0)
		assert_bool(s.kind != TrafficVehicleSpec.Kind.BUS and s.kind != TrafficVehicleSpec.Kind.TRUCK).is_true()
		assert_float(s.width).is_less(2.1)


func test_two_cars_of_one_kind_are_not_identical() -> void:
	var rng := _rng()
	var a := TrafficVehicleSpec.from_kind(TrafficVehicleSpec.Kind.HATCHBACK, rng)
	var b := TrafficVehicleSpec.from_kind(TrafficVehicleSpec.Kind.HATCHBACK, rng)
	assert_bool(is_equal_approx(a.length, b.length) and a.color == b.color).is_false()


func test_every_kind_builds_a_mesh_with_all_five_surfaces() -> void:
	for k: int in TrafficVehicleSpec.CATALOGUE:
		var mesh := TrafficVehicleMesh.mesh_for(k)
		assert_int(mesh.get_surface_count()).is_equal(5)
		var box := mesh.get_aabb()
		var d: Dictionary = TrafficVehicleSpec.CATALOGUE[k]
		assert_float(box.size.z).is_equal_approx(float(d["length"]), 0.3)
		assert_float(box.size.y).is_equal_approx(float(d["height"]), 0.15)
		assert_float(box.size.x).is_between(float(d["width"]) * 0.95, float(d["width"]) * 1.12)


func test_the_mesh_is_built_once_per_kind() -> void:
	var a := TrafficVehicleMesh.mesh_for(TrafficVehicleSpec.Kind.SEDAN)
	assert_object(TrafficVehicleMesh.mesh_for(TrafficVehicleSpec.Kind.SEDAN)).is_same(a)
