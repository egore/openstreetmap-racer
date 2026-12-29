// Procedural PBR detail for vegetated ground, shared by the terrain mesh
// (terrain.gdshader) and the green land-cover polygons painted over it
// (terrain_overlay.gdshader). Only the render modes differ between the two.
//
// Everything is sampled in WORLD XZ, so the pattern tiles seamlessly across
// tile boundaries and continues unbroken from the terrain into a park polygon.
//
// Three noise scales: broad meadow patches blend two tints, mid-scale clumps
// add a dry/lush hue shift, and a fine blade grain lightens/darkens on top and
// drives a soft micro-normal so low sun rakes across it. The base tint arrives
// in `base_color` so each land-cover class keeps its own colour.

uniform vec4 base_color : source_color = vec4(0.33, 0.50, 0.24, 1.0);
// Secondary tint mixed in over large patches (darker, lusher grass).
uniform vec4 patch_color : source_color = vec4(0.25, 0.42, 0.19, 1.0);
// Tint pulled in over mid-scale clumps: sun-bleached, drier grass.
uniform vec4 dry_color : source_color = vec4(0.52, 0.55, 0.30, 1.0);

// Large patch scale, mid clump scale and fine blade-grain scale (metres).
uniform float patch_scale : hint_range(2.0, 60.0) = 14.0;
uniform float clump_scale : hint_range(0.5, 10.0) = 2.6;
uniform float grain_scale : hint_range(0.05, 2.0) = 0.4;

uniform float dry_amount : hint_range(0.0, 1.0) = 0.35;
uniform float albedo_variation : hint_range(0.0, 0.8) = 0.16;
uniform float roughness_base : hint_range(0.0, 1.0) = 0.95;
uniform float bump_strength : hint_range(0.0, 2.0) = 0.5;

// Global wetness 0..1, shared with the asphalt shader (set by WeatherController).
// Wet ground darkens and gains a damp sheen, but far less mirror-like than a
// road — grass and soil scatter, they don't pool into a reflective film.
global uniform float wetness;

varying vec3 world_pos;
varying vec3 world_normal;

float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = hash(i + vec2(0.0, 0.0));
	float b = hash(i + vec2(1.0, 0.0));
	float c = hash(i + vec2(0.0, 1.0));
	float d = hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
	const mat2 rot = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80));
	float sum = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
		sum += amp * value_noise(p);
		p = rot * p * 2.0 + 17.3;
		amp *= 0.5;
	}
	return sum / 0.9375;
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	// Patch noise (metres-scale meadow variation) can use the wide window, but
	// the fine grain must be sampled from a tightly-wrapped coordinate or its
	// input grows into the thousands and the hash degrades into coarse blocks.
	vec2 patch_wrapped = mod(world_pos.xz, 1024.0);
	vec2 grain_wrapped = mod(world_pos.xz, 64.0);
	float patch = value_noise(patch_wrapped / patch_scale);
	float clump = fbm(mod(world_pos.xz, 256.0) / clump_scale);
	float grain = fbm(grain_wrapped / grain_scale);

	// Broad patchiness selects between the two tints relative to the caller's
	// base colour, so a park keeps its own hue rather than snapping to ours.
	vec3 patch_tint = base_color.rgb * (patch_color.rgb / vec3(0.33, 0.50, 0.24));
	vec3 col = mix(base_color.rgb, patch_tint, clamp(patch, 0.0, 1.0));
	// Clumps of drier grass: only the brighter end of the clump noise.
	float dry = smoothstep(0.55, 0.85, clump) * dry_amount;
	col = mix(col, dry_color.rgb * (base_color.rgb / vec3(0.33, 0.50, 0.24)), dry * 0.5);
	col = clamp(col + vec3((grain - 0.5) * albedo_variation), vec3(0.0), vec3(1.0));

	// Grass is rough; slightly rougher in the darker (shadier) patches.
	float rough = clamp(roughness_base - (patch - 0.5) * 0.06, 0.0, 1.0);
	float spec = 0.3;

	// Wet ground: darken and add a modest damp sheen. Capped well short of the
	// road's near-mirror so the grass reads as wet, not glazed.
	float wet = clamp(wetness, 0.0, 1.0);
	if (wet > 0.001) {
		col *= (1.0 - 0.35 * wet);
		rough = mix(rough, 0.45, wet);
		spec = mix(spec, 0.55, wet);
	}

	ALBEDO = col;
	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = spec;

	// Soft micro-normal from the blade grain. The ground mesh has no UVs/tangents
	// (it is a plane or a DEM grid with generated normals), so we tilt the
	// geometric normal directly using a tangent frame built from world X/Z.
	float e = 0.5 * grain_scale;
	float hx = fbm((grain_wrapped + vec2(e, 0.0)) / grain_scale)
		- fbm((grain_wrapped - vec2(e, 0.0)) / grain_scale);
	float hz = fbm((grain_wrapped + vec2(0.0, e)) / grain_scale)
		- fbm((grain_wrapped - vec2(0.0, e)) / grain_scale);
	vec3 N = normalize(world_normal);
	vec3 ax = vec3(1.0, 0.0, 0.0);
	vec3 Tu = ax - N * dot(N, ax);
	if (length(Tu) < 0.001) {
		Tu = vec3(0.0, 0.0, 1.0);
	}
	Tu = normalize(Tu);
	vec3 Tv = normalize(cross(N, Tu));
	NORMAL = normalize((VIEW_MATRIX * vec4(N - (Tu * hx + Tv * hz) * bump_strength, 0.0)).xyz);
}
