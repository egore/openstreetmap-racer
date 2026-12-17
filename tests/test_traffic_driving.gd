extends GdUnitTestSuite

## The control laws an AI car drives with.


func test_free_road_accelerates_then_levels_off_at_the_desired_speed() -> void:
	assert_float(TrafficDriving.idm_accel(0.0, 14.0, 2.0, INF, 0.0)).is_equal_approx(2.0, 0.01)
	assert_float(TrafficDriving.idm_accel(14.0, 14.0, 2.0, INF, 0.0)).is_equal_approx(0.0, 0.01)


func test_a_slower_desired_speed_is_a_gentle_lift_not_a_stop() -> void:
	var a := TrafficDriving.idm_accel(20.0, 8.0, 2.0, INF, 0.0)
	assert_float(a).is_greater_equal(-TrafficDriving.COMFORT_BRAKE)


func test_brakes_for_a_stopped_car_and_stops_short() -> void:
	# From 14 m/s, 20 m out, the car must be braking firmly...
	assert_float(TrafficDriving.idm_accel(14.0, 14.0, 2.0, 20.0, 0.0)).is_less(-2.0)
	# ...and at the minimum gap it still wants to be stopped.
	assert_float(TrafficDriving.idm_accel(0.0, 14.0, 2.0, 1.0, 0.0)).is_less(0.0)


func test_follows_a_leader_at_a_time_headway() -> void:
	# Matching speeds at a comfortable headway: about no acceleration.
	var v := 10.0
	var gap := TrafficDriving.MIN_GAP + v * TrafficDriving.HEADWAY
	assert_float(absf(TrafficDriving.idm_accel(v, 14.0, 2.0, gap, v))).is_less(0.8)


func test_never_asks_for_more_than_the_brakes_can_give() -> void:
	assert_float(TrafficDriving.idm_accel(30.0, 30.0, 2.0, 0.5, 0.0)).is_greater_equal(-TrafficDriving.MAX_BRAKE)


func test_pursuit_steers_toward_the_target_and_is_zero_when_aligned() -> void:
	assert_float(TrafficDriving.pursuit_steer(0.0, 2.6, 8.0)).is_equal_approx(0.0, 0.0001)
	assert_float(TrafficDriving.pursuit_steer(0.2, 2.6, 8.0)).is_greater(0.0)
	assert_float(TrafficDriving.pursuit_steer(-0.2, 2.6, 8.0)).is_less(0.0)


func test_grip_limits_the_wheel_angle_at_speed() -> void:
	assert_float(TrafficDriving.steer_limit(0.0, 2.6)).is_equal(TrafficDriving.MAX_STEER)
	assert_float(TrafficDriving.steer_limit(25.0, 2.6)).is_less(0.1)


func test_yaw_rate_follows_the_bicycle_model() -> void:
	# 10 m/s, 2.5 m wheelbase, 0.1 rad of lock: 10/2.5 * tan(0.1) rad/s.
	assert_float(TrafficDriving.yaw_rate(10.0, 2.5, 0.1)).is_equal_approx(4.0 * tan(0.1), 0.0001)


func test_corner_speed_drops_with_curvature_and_has_a_floor() -> void:
	assert_float(TrafficDriving.corner_speed(0.0)).is_equal(INF)
	assert_float(TrafficDriving.corner_speed(0.02)).is_greater(TrafficDriving.corner_speed(0.1))
	assert_float(TrafficDriving.corner_speed(5.0)).is_equal(TrafficDriving.CORNER_MIN_SPEED)


func test_required_decel_is_kinematics() -> void:
	# 10 -> 0 over 25 m needs v^2 / 2d = 2 m/s^2.
	assert_float(TrafficDriving.required_decel(10.0, 0.0, 25.0)).is_equal_approx(2.0, 0.001)
	assert_float(TrafficDriving.required_decel(5.0, 8.0, 10.0)).is_equal(0.0)
