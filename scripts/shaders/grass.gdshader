shader_type spatial;

// Instanced grass clumps around the camera (driven by GrassField).
//
// Each MultiMesh instance is one cell of a square grid centred on the camera.
// Nothing per instance is stored on the CPU: the vertex shader derives the
// cell's WORLD coordinates from INSTANCE_ID and the camera position, so a cell
// keeps the same jitter, rotation and size whichever instance draws it and the
// grass stays put while the grid slides along with the car.
//
// Where grass may grow comes from `mask_tex`, a top-down unshaded render of the
// static map (ground, roads, buildings). A clump only appears where the ground
// below it, and a ring around it, reads as green — so blades never poke through
// asphalt, pavements, water or footprints, whatever built them. The same sample
// gives the blades their colour, so they match the park or verge they grow in.
//
// Heights come from `height_tex`, the terrain mesh's grid vertices, and are
// interpolated with the mesh's own triangle split so clumps sit exactly on the
// ground the car drives on (see HeightProvider.sample_mesh_height).

render_mode cull_disabled, skip_vertex_transform, diffuse_burley, specular_schlick_ggx;

// Grid layout for this LOD.
uniform int grid_n = 160;
uniform float spacing = 0.3;
// Clumps shrink away between fade_start and radius; inner_* fades them in, so a
// far LOD can take over where the near one ends.
uniform float radius = 24.0;
uniform float fade_start = 16.0;
uniform float inner_radius = 0.0;
uniform float inner_fade_start = 0.0;
uniform vec3 field_center;

uniform float blade_height = 1.0;
uniform float blade_width = 1.0;

uniform sampler2D mask_tex : source_color, filter_linear, repeat_disable;
uniform vec2 mask_center;
uniform float mask_size = 128.0;
// Clumps need grass this far (metres) around them, so leaning blades at a verge
// stop short of the kerb instead of reaching over it.
uniform float mask_erode = 0.3;

uniform sampler2D height_tex : filter_nearest, repeat_disable;
uniform vec2 height_origin;
uniform int height_n = 2;
uniform float grid_step = 6.25;
uniform float ground_offset = -0.03;

uniform vec2 wind_direction = vec2(0.8, 0.6);
uniform float wind_strength = 0.12;
uniform float wind_speed = 1.6;

global uniform float wetness;

varying vec3 ground_col;
varying float tip;
varying vec3 world_n;

uvec2 pcg2d(uvec2 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * 1664525u;
	v.y += v.x * 1664525u;
	v = v ^ (v >> 16u);
	v.x += v.y * 1664525u;
	v.y += v.x * 1664525u;
	v = v ^ (v >> 16u);
	return v;
}

vec4 rand4(ivec2 cell) {
	uvec2 a = pcg2d(uvec2(cell));
	uvec2 b = pcg2d(a ^ uvec2(0x9e3779b9u, 0x85ebca6bu));
	return vec4(float(a.x & 0xffffu), float(a.x >> 16u),
		float(b.x & 0xffffu), float(b.y >> 16u)) / 65535.0;
}

// How green the static map looks from above at a world point: 0 for anything
// that isn't vegetation, ramping to 1 once green clearly leads red and blue.
float greenness(vec4 c) {
	float lead = c.g / max(max(c.r, c.b), 0.002);
	return step(0.5, c.a) * smoothstep(1.2, 1.4, lead) * step(0.015, c.g);
}

vec2 mask_uv(vec2 xz) {
	return (xz - mask_center) / mask_size + 0.5;
}

float ground_height(vec2 xz) {
	vec2 g = xz / grid_step - height_origin;
	vec2 cf = floor(g);
	vec2 f = g - cf;
	ivec2 c = clamp(ivec2(cf), ivec2(0), ivec2(height_n - 2));
	float h00 = texelFetch(height_tex, c, 0).r;
	float h10 = texelFetch(height_tex, c + ivec2(1, 0), 0).r;
	float h01 = texelFetch(height_tex, c + ivec2(0, 1), 0).r;
	float h11 = texelFetch(height_tex, c + ivec2(1, 1), 0).r;
	if (f.x >= f.y) {
		return h00 + f.x * (h10 - h00) + f.y * (h11 - h10);
	}
	return h00 + f.y * (h01 - h00) + f.x * (h11 - h01);
}

void vertex() {
	int half_n = grid_n / 2;
	ivec2 base = ivec2(floor(field_center.xz / spacing)) - ivec2(half_n);
	ivec2 cell = base + ivec2(INSTANCE_ID % grid_n, INSTANCE_ID / grid_n);
	vec4 r = rand4(cell);
	vec2 root = (vec2(cell) + r.xy) * spacing;

	float d = distance(root, field_center.xz);
	float s = 1.0 - smoothstep(fade_start, radius, d);
	if (inner_radius > 0.0) {
		s *= smoothstep(inner_fade_start, inner_radius, d);
	}

	vec4 here = texture(mask_tex, mask_uv(root));
	float g = greenness(here);
	if (s > 0.0 && g > 0.0) {
		float e = mask_erode;
		g = min(g, greenness(texture(mask_tex, mask_uv(root + vec2(e, 0.0)))));
		g = min(g, greenness(texture(mask_tex, mask_uv(root - vec2(e, 0.0)))));
		g = min(g, greenness(texture(mask_tex, mask_uv(root + vec2(0.0, e)))));
		g = min(g, greenness(texture(mask_tex, mask_uv(root - vec2(0.0, e)))));
	}
	s *= g;

	float ang = r.z * TAU;
	mat2 rot = mat2(vec2(cos(ang), sin(ang)), vec2(-sin(ang), cos(ang)));
	float h_scale = mix(0.65, 1.25, r.w) * blade_height * s;
	tip = UV.y;

	vec3 v = VERTEX;
	v.xz = rot * (v.xz * blade_width);
	v.y *= h_scale;
	v.xz *= max(s, 0.001);

	// Wind: a slow travelling wave plus a faster flutter, applied with the
	// square of the height so roots stay planted.
	float phase = dot(root, wind_direction) * 0.35 - TIME * wind_speed;
	float gust = sin(phase) * 0.6 + sin(phase * 2.7 + r.z * 6.0) * 0.4;
	vec2 sway = wind_direction * (gust * 0.5 + 0.5) * wind_strength * tip * tip * h_scale;
	v.xz += sway;
	v.y -= dot(sway, sway) * 1.5;

	vec3 world = vec3(root.x, ground_height(root) + ground_offset, root.y) + v;

	// Light the blades mostly like the ground they stand on, with a little of
	// their own facing for relief. Pure blade normals make a lawn speckle
	// black and white as clumps turn towards and away from the sun.
	vec3 blade_n = NORMAL;
	blade_n.xz = rot * blade_n.xz;
	world_n = normalize(mix(vec3(0.0, 1.0, 0.0), blade_n, 0.35));

	ground_col = here.rgb * mix(0.85, 1.12, r.x);

	VERTEX = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
	NORMAL = normalize((VIEW_MATRIX * vec4(world_n, 0.0)).xyz);
}

void fragment() {
	// Darker at the root (self-shadowed in the thatch), a touch brighter and
	// yellower at the sunlit tips.
	vec3 col = ground_col * mix(0.5, 1.05, tip);
	col = mix(col, col * vec3(1.12, 1.08, 0.82), smoothstep(0.6, 1.0, tip) * 0.6);
	// The map's greens are chosen to read from above; up close, at blade
	// level, they need taking down a notch to look like plants.
	col = mix(vec3(dot(col, vec3(0.2126, 0.7152, 0.0722))), col, 0.8);

	float wet = clamp(wetness, 0.0, 1.0);
	col *= 1.0 - 0.3 * wet;

	ALBEDO = col;
	ROUGHNESS = mix(0.85, 0.5, wet);
	SPECULAR = mix(0.25, 0.45, wet);
	BACKLIGHT = col * 0.5;
	NORMAL = normalize((VIEW_MATRIX * vec4(world_n, 0.0)).xyz);
}
