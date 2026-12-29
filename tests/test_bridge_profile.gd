extends GdUnitTestSuite

## BridgeProfile: the lowest deck line that is anchored at both ends, never
## steeper than the grade limit, and as high as the grade lets it be over what it
## crosses.

const BridgeProfile := preload("res://scripts/bridge_profile.gd")


func _stations(length: float, step: float) -> PackedFloat32Array:
	var n := maxi(2, ceili(length / step) + 1)
	var out := PackedFloat32Array()
	for i: int in range(n):
		out.append(length * float(i) / float(n - 1))
	return out


func _filled(n: int, value: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n)
	out.fill(value)
	return out


func _solve(length: float, ground: float, clearance: float, pins: Dictionary = {}) -> BridgeProfile:
	var st := _stations(length, 8.0)
	return BridgeProfile.solve(
		st, _filled(st.size(), ground), _filled(st.size(), clearance),
		ground, ground, pins)


func _max_grade(p: BridgeProfile) -> float:
	var worst := 0.0
	for i: int in range(p.stations.size() - 1):
		var run := p.stations[i + 1] - p.stations[i]
		worst = maxf(worst, absf(p.heights[i + 1] - p.heights[i]) / run)
	return worst


func test_both_ends_sit_on_the_ground() -> void:
	var p := _solve(200.0, 3.0, 5.0)
	assert_float(p.height_at(0.0)).is_equal_approx(3.0, 0.001)
	assert_float(p.height_at(200.0)).is_equal_approx(3.0, 0.001)


func test_a_short_bridge_barely_rises() -> void:
	# 12 m at 6 % can climb 0.36 m from each end; asking for 5 m must not turn it
	# into a hump nobody could drive over.
	var p := _solve(12.0, 0.0, 5.0)
	assert_float(p.peak()) \
		.override_failure_message("a 12 m bridge cannot climb 5 m") \
		.is_less(0.5)


func test_a_long_bridge_reaches_the_clearance() -> void:
	var p := _solve(400.0, 0.0, 5.0)
	assert_float(p.height_at(200.0)).is_greater_equal(4.99)


func test_the_deck_never_exceeds_the_grade_limit() -> void:
	var p := _solve(400.0, 0.0, 5.0)
	# Smoothing may not steepen a ramp beyond the limit.
	assert_float(_max_grade(p)).is_less_equal(BridgeProfile.MAX_GRADE + 0.001)


func test_the_deck_is_the_lowest_line_that_clears() -> void:
	# No higher than needed: over flat ground the plateau is exactly the clearance.
	var p := _solve(400.0, 0.0, 5.0)
	assert_float(p.peak()).is_less_equal(5.0 + 0.001)


func test_the_deck_stays_above_the_ground_it_can_clear() -> void:
	# A dyke rising in the middle of a long bridge: the deck rides over it.
	var st := _stations(400.0, 8.0)
	var ground := PackedFloat32Array()
	for s: float in st:
		ground.append(8.0 * exp(-pow((s - 200.0) / 60.0, 2.0)))
	var p := BridgeProfile.solve(st, ground, _filled(st.size(), 1.0), 0.0, 0.0)
	for i: int in range(st.size()):
		assert_float(p.heights[i]) \
			.override_failure_message("deck below ground+1 m at station %d" % i) \
			.is_greater_equal(minf(ground[i] + 1.0, 0.06 * minf(st[i], 400.0 - st[i])) - 0.001)


func test_clearance_applies_only_where_asked() -> void:
	# A road crossed at the middle of a 300 m bridge: 5 m there, but the rest of
	# the deck only has to clear the ground.
	var st := _stations(300.0, 8.0)
	var clearance := _filled(st.size(), 0.5)
	for i: int in range(st.size()):
		if absf(st[i] - 150.0) < 10.0:
			clearance[i] = 5.0
	var p := BridgeProfile.solve(st, _filled(st.size(), 0.0), clearance, 0.0, 0.0)
	assert_float(p.height_at(150.0)).is_greater_equal(4.99)
	assert_float(p.height_at(60.0)).is_less(4.0)


func test_raised_ends_follow_their_anchors() -> void:
	# An approach ramp lifts the end of the bridge; the deck must start there.
	var st := _stations(60.0, 8.0)
	var p := BridgeProfile.solve(
		st, _filled(st.size(), 0.0), _filled(st.size(), 4.0), 3.0, 3.0)
	assert_float(p.height_at(0.0)).is_equal_approx(3.0, 0.001)
	assert_float(p.height_at(60.0)).is_equal_approx(3.0, 0.001)
	assert_float(p.height_at(30.0)).is_greater_equal(3.0)


func test_a_pin_holds_the_deck_on_the_ground() -> void:
	# A junction mid-bridge: its cap is draped on the terrain, so the deck must be
	# at ground height there however much clearance the rest asks for.
	var st := _stations(400.0, 8.0)
	var mid := st.size() / 2
	var p := BridgeProfile.solve(
		st, _filled(st.size(), 2.0), _filled(st.size(), 5.0), 2.0, 2.0, {mid: 2.0})
	assert_float(p.heights[mid]).is_equal_approx(2.0, 0.001)


func test_height_interpolates_between_stations() -> void:
	var p := BridgeProfile.new()
	p.stations = PackedFloat32Array([0.0, 10.0, 20.0])
	p.heights = PackedFloat32Array([0.0, 1.0, 1.0])
	assert_float(p.height_at(5.0)).is_equal_approx(0.5, 0.001)
	assert_float(p.height_at(-3.0)).is_equal_approx(0.0, 0.001)
	assert_float(p.height_at(99.0)).is_equal_approx(1.0, 0.001)
	assert_float(p.grade_at(5.0)).is_equal_approx(0.1, 0.001)


func test_degenerate_inputs_do_not_crash() -> void:
	var empty := BridgeProfile.solve(
		PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array(), 0.0, 0.0)
	assert_float(empty.height_at(3.0)).is_equal(0.0)
	var one := BridgeProfile.solve(
		PackedFloat32Array([0.0]), PackedFloat32Array([0.0]),
		PackedFloat32Array([1.0]), 2.0, 2.0)
	assert_float(one.height_at(0.0)).is_equal(2.0)


func test_a_deck_between_high_banks_does_not_sag_to_the_river() -> void:
	# 20 m bluffs either side of a river valley: the deck runs straight across
	# instead of dipping down until it only just clears the water.
	var st := _stations(300.0, 8.0)
	var ground := PackedFloat32Array()
	for s: float in st:
		ground.append(20.0 if s < 30.0 or s > 270.0 else 0.0)
	var p := BridgeProfile.solve(st, ground, _filled(st.size(), 3.0), 20.0, 20.0)
	for i: int in range(st.size()):
		assert_float(p.heights[i]) \
			.override_failure_message("deck sags below its banks at station %d" % i) \
			.is_greater_equal(20.0 - 0.001)


func test_a_deck_between_uneven_banks_runs_straight() -> void:
	var st := _stations(300.0, 8.0)
	var p := BridgeProfile.solve(
		st, _filled(st.size(), 0.0), _filled(st.size(), 1.0), 18.0, 12.0)
	assert_float(p.height_at(150.0)).is_equal_approx(15.0, 0.05)
	assert_float(_max_grade(p)).is_less_equal(BridgeProfile.MAX_GRADE + 0.001)


func test_a_pin_splits_the_chord() -> void:
	# A junction mid-deck holds it on the ground; each half runs straight from its
	# bank to the junction rather than staying up at bank height.
	var st := _stations(400.0, 8.0)
	var mid := st.size() / 2
	var p := BridgeProfile.solve(
		st, _filled(st.size(), 0.0), _filled(st.size(), 0.5), 10.0, 10.0, {mid: 0.0})
	assert_float(p.heights[mid]).is_equal_approx(0.0, 0.001)
	assert_float(p.height_at(100.0)).is_between(4.0, 6.0)
