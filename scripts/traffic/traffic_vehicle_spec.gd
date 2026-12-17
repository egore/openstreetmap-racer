class_name TrafficVehicleSpec
extends RefCounted

## What one AI vehicle is: its kind, real-world size, weight, how it drives and
## what colour it is. The catalogue of kinds also holds the *silhouette* each one
## is modelled from (consumed by TrafficVehicleMesh), so adding a vehicle type is
## one more entry here.
##
## Pure data + a weighted random pick - no scene tree - so which vehicles show up
## on which roads is unit-testable.
##
## Silhouette fields (all heights in metres above the road, `u` = fraction of the
## length measured from the FRONT bumper):
##   hull     [u, top height, width scale] stations of the lower body, nose to tail
##   cabin    [u, height] top line of the glasshouse, from the windscreen base to
##            the bottom of the rear window; first and last sit on `belt`
##   windows  [u0, u1] side-window spans along the glasshouse
##   axles    u positions of the wheel axles
##   belt     height of the glasshouse base (the "shoulder line")
##   clear    ground clearance under the body
##   gb       glasshouse half width at the belt, as a fraction of the body's
##   inset    glasshouse half width at the roof relative to the belt (tumblehome)

enum Kind { CITY, HATCHBACK, SEDAN, SUV, COUPE, VAN, TRUCK, BUS }

const CATALOGUE := {
	Kind.CITY: {
		"name": "city car", "length": 3.55, "width": 1.66, "height": 1.50, "wheelbase": 2.30,
		"wheel": 0.28, "mass": 950.0, "accel": 1.9, "speed": 0.95, "weight": 12.0, "min_road": 0.0,
		"clear": 0.16, "belt": 0.90, "gb": 0.90, "inset": 0.86,
		"hull": [[0.0, 0.60, 0.88], [0.03, 0.68, 0.97], [0.20, 0.80, 1.0], [0.26, 0.90, 1.0],
			[0.93, 0.92, 1.0], [0.975, 0.84, 0.98], [1.0, 0.70, 0.90]],
		"cabin": [[0.26, 0.90], [0.37, 1.50], [0.79, 1.50], [0.95, 0.92]],
		"windows": [[0.31, 0.55], [0.58, 0.83]],
		"windscreen": true, "rear_window": true,
		"axles": [0.17],
	},
	Kind.HATCHBACK: {
		"name": "hatchback", "length": 4.05, "width": 1.78, "height": 1.47, "wheelbase": 2.62,
		"wheel": 0.31, "mass": 1200.0, "accel": 2.2, "speed": 1.0, "weight": 28.0, "min_road": 0.0,
		"clear": 0.16, "belt": 0.95, "gb": 0.90, "inset": 0.86,
		"hull": [[0.0, 0.64, 0.88], [0.03, 0.74, 0.97], [0.22, 0.84, 1.0], [0.30, 0.95, 1.0],
			[0.93, 0.96, 1.0], [0.975, 0.90, 0.98], [1.0, 0.76, 0.90]],
		"cabin": [[0.30, 0.95], [0.43, 1.47], [0.76, 1.47], [0.955, 0.97]],
		"windows": [[0.34, 0.57], [0.60, 0.77]],
		"windscreen": true, "rear_window": true,
		"axles": [0.16],
	},
	Kind.SEDAN: {
		"name": "saloon", "length": 4.65, "width": 1.82, "height": 1.44, "wheelbase": 2.78,
		"wheel": 0.32, "mass": 1450.0, "accel": 2.4, "speed": 1.02, "weight": 22.0, "min_road": 0.0,
		"clear": 0.15, "belt": 0.93, "gb": 0.90, "inset": 0.84,
		"hull": [[0.0, 0.62, 0.88], [0.03, 0.72, 0.97], [0.25, 0.82, 1.0], [0.32, 0.93, 1.0],
			[0.76, 0.93, 1.0], [0.80, 0.98, 1.0], [0.97, 1.0, 0.99], [1.0, 0.82, 0.90]],
		"cabin": [[0.32, 0.93], [0.44, 1.44], [0.66, 1.44], [0.79, 0.98]],
		"windows": [[0.37, 0.54], [0.57, 0.70]],
		"windscreen": true, "rear_window": true,
		"axles": [0.18],
	},
	Kind.SUV: {
		"name": "SUV", "length": 4.55, "width": 1.90, "height": 1.70, "wheelbase": 2.72,
		"wheel": 0.36, "mass": 1750.0, "accel": 2.3, "speed": 1.0, "weight": 17.0, "min_road": 4.8,
		"clear": 0.22, "belt": 1.08, "gb": 0.90, "inset": 0.88,
		"hull": [[0.0, 0.80, 0.90], [0.03, 0.92, 0.97], [0.22, 1.0, 1.0], [0.28, 1.08, 1.0],
			[0.93, 1.10, 1.0], [0.975, 1.05, 0.98], [1.0, 0.90, 0.92]],
		"cabin": [[0.28, 1.08], [0.40, 1.70], [0.80, 1.70], [0.965, 1.12]],
		"windows": [[0.33, 0.56], [0.59, 0.80]],
		"windscreen": true, "rear_window": true,
		"axles": [0.18],
	},
	Kind.COUPE: {
		"name": "coupe", "length": 4.35, "width": 1.88, "height": 1.22, "wheelbase": 2.60,
		"wheel": 0.32, "mass": 1350.0, "accel": 3.4, "speed": 1.12, "weight": 5.0, "min_road": 4.8,
		"clear": 0.11, "belt": 0.76, "gb": 0.92, "inset": 0.80,
		"hull": [[0.0, 0.46, 0.88], [0.03, 0.56, 0.97], [0.25, 0.64, 1.0], [0.36, 0.76, 1.0],
			[0.88, 0.80, 1.0], [0.975, 0.84, 0.99], [1.0, 0.70, 0.90]],
		"cabin": [[0.36, 0.76], [0.50, 1.22], [0.66, 1.22], [0.90, 0.82]],
		"windows": [[0.40, 0.64]],
		"windscreen": true, "rear_window": true,
		"axles": [0.17],
	},
	Kind.VAN: {
		"name": "van", "length": 5.15, "width": 1.98, "height": 2.05, "wheelbase": 3.20,
		"wheel": 0.34, "mass": 2200.0, "accel": 1.7, "speed": 0.92, "weight": 9.0, "min_road": 5.0,
		"clear": 0.20, "belt": 1.00, "gb": 0.97, "inset": 0.94, "win_top": 0.12,
		"hull": [[0.0, 0.74, 0.90], [0.03, 0.84, 0.97], [0.13, 0.92, 1.0], [0.18, 1.0, 1.0],
			[0.98, 1.0, 1.0], [1.0, 0.90, 0.94]],
		"cabin": [[0.17, 1.0], [0.30, 2.05], [0.985, 2.05], [0.985, 1.0]],
		"windows": [[0.22, 0.33]],
		"windscreen": true, "rear_window": false,
		"axles": [0.15],
	},
	Kind.TRUCK: {
		"name": "box truck", "length": 6.60, "width": 2.30, "height": 3.00, "wheelbase": 3.90,
		"wheel": 0.46, "mass": 5500.0, "accel": 1.2, "speed": 0.85, "weight": 4.0, "min_road": 6.5,
		"clear": 0.38, "belt": 1.55, "gb": 0.98, "inset": 0.97, "win_top": 0.14,
		"hull": [[0.0, 1.05, 0.90], [0.03, 1.22, 0.97], [0.13, 1.32, 1.0], [0.17, 1.55, 1.0],
			[1.0, 1.55, 1.0]],
		"cabin": [[0.11, 1.55], [0.17, 2.45], [0.25, 2.45], [0.255, 3.0], [0.995, 3.0], [0.995, 1.55]],
		"windows": [[0.145, 0.235]],
		"windscreen": true, "rear_window": false,
		"axles": [0.12],
		"rear_axles": [0.78, 0.86],
	},
	Kind.BUS: {
		"name": "city bus", "length": 11.5, "width": 2.50, "height": 3.15, "wheelbase": 5.60,
		"wheel": 0.50, "mass": 11000.0, "accel": 1.0, "speed": 0.9, "weight": 2.0, "min_road": 7.0,
		"clear": 0.30, "belt": 1.05, "gb": 0.98, "inset": 0.96, "win_top": 0.22, "win_bottom": 0.10,
		"hull": [[0.0, 0.80, 0.92], [0.015, 1.0, 0.98], [0.985, 1.05, 1.0], [1.0, 0.95, 0.94]],
		"cabin": [[0.012, 1.05], [0.022, 3.15], [0.985, 3.15], [0.985, 1.05]],
		"windows": [[0.06, 0.16], [0.19, 0.29], [0.32, 0.42], [0.45, 0.55], [0.58, 0.68],
			[0.71, 0.81], [0.84, 0.94]],
		"windscreen": true, "rear_window": true,
		"axles": [0.12],
		"rear_axles": [0.72],
	},
}

## Body colours with relative weights: mostly the muted whites, silvers and
## greys real traffic is, with a few saturated ones so a street has some life.
const PALETTE: Array = [
	[Color(0.92, 0.92, 0.90), 22.0],
	[Color(0.72, 0.74, 0.77), 18.0],
	[Color(0.22, 0.23, 0.25), 16.0],
	[Color(0.06, 0.06, 0.07), 12.0],
	[Color(0.10, 0.22, 0.46), 7.0],
	[Color(0.62, 0.06, 0.07), 6.0],
	[Color(0.10, 0.33, 0.22), 4.0],
	[Color(0.70, 0.62, 0.46), 4.0],
	[Color(0.88, 0.70, 0.10), 3.0],
	[Color(0.90, 0.42, 0.08), 3.0],
	[Color(0.30, 0.50, 0.70), 3.0],
]
const BUS_COLORS: Array = [Color(0.85, 0.15, 0.12), Color(0.12, 0.35, 0.65), Color(0.95, 0.75, 0.10), Color(0.15, 0.55, 0.35)]
const COMMERCIAL_COLORS: Array = [Color(0.93, 0.93, 0.92), Color(0.93, 0.93, 0.92), Color(0.12, 0.30, 0.62), Color(0.80, 0.12, 0.10), Color(0.95, 0.78, 0.12)]

var kind: int = Kind.HATCHBACK
var length: float = 4.0
var width: float = 1.8
var height: float = 1.5
var wheelbase: float = 2.6
var wheel_radius: float = 0.31
var mass: float = 1200.0
## Comfortable acceleration (m/s^2).
var max_accel: float = 2.2
## Share of the road's speed limit this vehicle cruises at (type x driver).
var speed_factor: float = 1.0
var color: Color = Color.WHITE
## Uniform size jitter applied to the model, so two hatchbacks are never identical.
var variation: float = 1.0
var min_road_width: float = 0.0


## A random vehicle that fits a road `road_width` metres wide: bigger vehicles are
## only offered where they would not fill the carriageway.
static func random(rng: RandomNumberGenerator, road_width: float = 6.0) -> TrafficVehicleSpec:
	var kinds: Array[int] = []
	var weights: Array[float] = []
	for k: int in CATALOGUE:
		var d: Dictionary = CATALOGUE[k]
		if road_width >= float(d["min_road"]):
			kinds.append(k)
			weights.append(float(d["weight"]))
	var pick := _weighted(rng, weights)
	return from_kind(kinds[pick], rng)


static func from_kind(k: int, rng: RandomNumberGenerator) -> TrafficVehicleSpec:
	var d: Dictionary = CATALOGUE[k]
	var s := TrafficVehicleSpec.new()
	s.kind = k
	s.variation = rng.randf_range(0.96, 1.05)
	s.length = float(d["length"]) * s.variation
	s.width = float(d["width"]) * s.variation
	s.height = float(d["height"]) * s.variation
	s.wheelbase = float(d["wheelbase"]) * s.variation
	s.wheel_radius = float(d["wheel"]) * s.variation
	s.mass = float(d["mass"])
	s.max_accel = float(d["accel"])
	s.speed_factor = float(d["speed"]) * rng.randf_range(0.88, 1.08)
	s.min_road_width = float(d["min_road"])
	s.color = _color_for(k, rng)
	return s


static func profile(k: int) -> Dictionary:
	return CATALOGUE[k]


static func _color_for(k: int, rng: RandomNumberGenerator) -> Color:
	match k:
		Kind.BUS:
			return BUS_COLORS[rng.randi() % BUS_COLORS.size()]
		Kind.TRUCK, Kind.VAN:
			if rng.randf() < 0.7:
				return COMMERCIAL_COLORS[rng.randi() % COMMERCIAL_COLORS.size()]
	var weights: Array[float] = []
	for entry: Array in PALETTE:
		weights.append(float(entry[1]))
	var c: Color = PALETTE[_weighted(rng, weights)][0]
	# A touch of per-car variation so a street of "white" cars isn't one colour.
	return c.lightened(rng.randf_range(-0.05, 0.05))


static func _weighted(rng: RandomNumberGenerator, weights: Array[float]) -> int:
	var total := 0.0
	for w: float in weights:
		total += w
	var r := rng.randf() * total
	for i: int in range(weights.size()):
		r -= weights[i]
		if r <= 0.0:
			return i
	return weights.size() - 1
