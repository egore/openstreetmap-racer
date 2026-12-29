// Shared by tree_near.gdshader and tree_impostor.gdshader, which swap a forest
// tree's model for its impostor between fade_start and fade_end metres from the
// player's camera. Both dither against the same pattern with complementary
// tests, so every pixel shows exactly one of the two.
//
// The distance is measured to `vegetation_camera`, set each frame by
// OSMTileManager, rather than to the rendering camera: in the shadow pass that
// is the sun, and the shadow would otherwise swap at a different place.

global uniform vec3 vegetation_camera;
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
