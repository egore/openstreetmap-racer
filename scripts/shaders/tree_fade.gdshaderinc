// Shared by tree_near.gdshader and tree_impostor.gdshader, which swap a forest
// tree's model for its impostor between fade_start and fade_end metres from the
// player's camera. Both dither against the same pattern with complementary
// tests, so every pixel shows exactly one of the two.
//
// The distance is measured to `vegetation_camera`, set each frame by
// OSMTileManager, rather than to the rendering camera: in the shadow pass that
// is the sun, and the shadow would otherwise swap at a different place.
//
// The same two shaders also clear the sight line from the camera to the car:
// a tree standing on it is dithered away whole (tree_hidden), the forest
// counterpart of BuildingFader's cutaway. ForestFader sets sight_eye and
// sight_target.

global uniform vec3 vegetation_camera;
global uniform vec3 sight_eye;
global uniform vec3 sight_target;
uniform float fade_start = 37.0;
uniform float fade_end = 42.0;

// 0 near the model's range, 1 where only the impostor shows.
float tree_fade(vec3 origin) {
	return clamp((distance(origin, vegetation_camera) - fade_start)
		/ (fade_end - fade_start), 0.0, 1.0);
}

// Interleaved gradient noise: an even, screen-stable dither threshold in [0, 1).
float tree_dither(vec2 frag) {
	return fract(52.9829189 * fract(dot(frag, vec2(0.06711056, 0.00583715))));
}

// How far past the tree's crown the clearing fades out, in metres.
const float SIGHT_SOFT = 1.5;
// Space kept clear beside the sight line, so a car's flank is not brushed by
// foliage.
const float SIGHT_CAR_HALF_WIDTH = 1.0;
// Distance in front of the car, towards the camera, over which trees go from
// untouched to hidden. Trees level with the car stay: they frame the road.
const float SIGHT_RAMP = 3.0;

// 0 for a tree clear of the line between the camera and the car, 1 for one
// standing on it. `size` is the tree's height in metres, crown included, at
// its own scale. The crown is taken as a sphere around the middle of the tree.
float tree_hidden(vec3 origin, float size) {
	vec3 centre = origin + vec3(0.0, 0.5 * size, 0.0);
	vec3 line = sight_target - sight_eye;
	float len2 = dot(line, line);
	if (len2 < 1e-4) {
		return 0.0;
	}
	float t = clamp(dot(centre - sight_eye, line) / len2, 0.0, 1.0);
	float miss = distance(centre, sight_eye + line * t);
	float reach = 0.3 * size + SIGHT_CAR_HALF_WIDTH;
	float in_front = dot(centre - sight_target, -line) / sqrt(len2);
	return (1.0 - smoothstep(reach, reach + SIGHT_SOFT, miss))
		* smoothstep(0.0, SIGHT_RAMP, in_front);
}
