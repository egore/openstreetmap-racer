class_name TrafficDriving
extends RefCounted

## The control laws an AI car drives with, as pure functions of numbers.
##
##   * Longitudinal: the Intelligent Driver Model (IDM, Treiber et al.). One smooth
##     equation covers free-road acceleration to the desired speed, following a
##     leader at a time headway, and braking for a stopped obstacle - so a car
##     never needs a hand-written "too close" special case and cannot tailgate.
##   * Lateral: pure pursuit on a kinematic bicycle. The car steers its front
##     wheels toward a point on its lane a speed-dependent distance ahead, with the
##     wheel angle capped by tyre grip, which is what makes it follow the road the
##     way a car does instead of sliding sideways like a pushed box.
##   * Corners: speed is capped so lateral acceleration stays comfortable.

## Standstill distance kept to the car in front (m), bumper to bumper.
const MIN_GAP := 2.0
## Time headway to the car in front (s).
const HEADWAY := 1.3
## Gentle braking the IDM aims for, used in its "intelligent" braking term (m/s^2).
const COMFORT_BRAKE := 3.0
## Most the brakes can do (m/s^2). Beyond this the car just hits the thing.
const MAX_BRAKE := 8.0
## Sideways acceleration (m/s^2) the driver will tolerate in a corner.
const CORNER_LAT_ACCEL := 2.8
## Grip limit (m/s^2) that caps how much wheel angle can be used at speed.
const GRIP_LAT_ACCEL := 6.5
## Never slow below this for a corner alone (m/s): a hairpin is a crawl, not a stop.
const CORNER_MIN_SPEED := 2.6
## Biggest front wheel angle (rad) at standstill (~33 deg).
const MAX_STEER := 0.58


## IDM acceleration (m/s^2). `gap` is the bumper-to-bumper distance to the thing
## ahead (INF for a free road) and `lead_speed` its speed along our heading.
static func idm_accel(speed: float, desired: float, max_accel: float, gap: float, lead_speed: float) -> float:
	var free := 1.0 - pow(speed / maxf(desired, 0.1), 4.0)
	var interaction := 0.0
	if gap < INF:
		var closing := speed - lead_speed
		var wanted := MIN_GAP + maxf(0.0, speed * HEADWAY + speed * closing / (2.0 * sqrt(max_accel * COMFORT_BRAKE)))
		interaction = pow(wanted / maxf(gap, 0.1), 2.0)
	# Easing off for a lower desired speed is a gentle lift, not an emergency stop.
	var floor_accel := -COMFORT_BRAKE if interaction < 0.25 else -MAX_BRAKE
	return clampf(max_accel * (free - interaction), floor_accel, max_accel)


## Distance (m) ahead the steering aims at. Longer when faster so the car
## anticipates curves and doesn't oscillate; never so short that it twitches.
static func look_ahead(speed: float) -> float:
	return 3.0 + 0.55 * speed


## Front wheel angle (rad, positive = left) of pure pursuit toward a target that
## sits `alpha` radians off the heading (positive = left) at distance `look`.
static func pursuit_steer(alpha: float, wheelbase: float, look: float) -> float:
	return atan2(2.0 * wheelbase * sin(alpha), maxf(look, 0.5))


## Largest wheel angle the tyres can hold at `speed`.
static func steer_limit(speed: float, wheelbase: float) -> float:
	if speed < 0.5:
		return MAX_STEER
	return minf(MAX_STEER, atan(wheelbase * GRIP_LAT_ACCEL / (speed * speed)))


## Yaw rate (rad/s, positive = left) of a bicycle model at the given wheel angle.
static func yaw_rate(speed: float, wheelbase: float, steer: float) -> float:
	return speed / wheelbase * tan(steer)


## Fastest the driver will take a bend of curvature `kappa` (1/m).
static func corner_speed(kappa: float) -> float:
	if kappa < 0.0005:
		return INF
	return maxf(sqrt(CORNER_LAT_ACCEL / kappa), CORNER_MIN_SPEED)


## Constant deceleration (m/s^2, positive) needed to be going `target` after
## covering `dist`, or 0 when already slow enough.
static func required_decel(speed: float, target: float, dist: float) -> float:
	if speed <= target:
		return 0.0
	return (speed * speed - target * target) / (2.0 * maxf(dist, 0.5))
