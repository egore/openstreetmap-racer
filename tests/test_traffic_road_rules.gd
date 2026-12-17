extends GdUnitTestSuite

## Road-network rules traffic depends on: speed limits and which roads carry cars.


func test_speed_limit_comes_from_the_tag_or_the_road_class() -> void:
	assert_float(TrafficRoadNetwork.speed_limit_for({"maxspeed": "50"}, "residential")).is_equal_approx(50.0 / 3.6, 0.01)
	assert_float(TrafficRoadNetwork.speed_limit_for({"maxspeed": "30 mph"}, "primary")).is_equal_approx(30.0 * 1.609 / 3.6, 0.02)
	assert_float(TrafficRoadNetwork.speed_limit_for({}, "residential")).is_equal_approx(30.0 / 3.6, 0.01)
	assert_float(TrafficRoadNetwork.speed_limit_for({"maxspeed": "banana"}, "primary")).is_equal_approx(60.0 / 3.6, 0.01)
	assert_float(TrafficRoadNetwork.speed_limit_for({}, "motorway")).is_greater(TrafficRoadNetwork.speed_limit_for({}, "service"))


func test_two_way_alleys_carry_no_traffic_but_one_way_ones_do() -> void:
	var alley := TrafficRoadNetwork.Road.new()
	alley.width = 3.0
	assert_bool(TrafficRoadNetwork.carries_traffic(alley)).is_false()
	alley.one_way = true
	assert_bool(TrafficRoadNetwork.carries_traffic(alley)).is_true()
	var street := TrafficRoadNetwork.Road.new()
	street.width = 5.0
	assert_bool(TrafficRoadNetwork.carries_traffic(street)).is_true()
