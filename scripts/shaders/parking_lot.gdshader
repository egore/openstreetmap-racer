shader_type spatial;

// Surface car park: asphalt with painted parking stalls.
//
// The lot is a ground layer like any other area polygon: coplanar with the
// terrain and the landcover around it, so it writes no depth and is ordered by
// render_priority (PolygonUtils.ground_render_priority), set on the material.
//
// The stalls are laid out in the lot's own frame, not the world's: rows run
// along `row_axis` (the lot's longest edge) from `row_origin` (a corner on that
// edge). Across the rows the pattern repeats every two stall depths plus an
// aisle: a row of stalls, a second row backing onto it, then the aisle.
render_mode cull_back, depth_draw_never, diffuse_burley, specular_schlick_ggx;

uniform vec4 base_color : source_color = vec4(0.32, 0.32, 0.33, 1.0);
uniform vec3 line_color : source_color = vec3(0.86, 0.86, 0.82);

// Lot frame in world XZ: unit direction the rows run along, and their origin.
uniform vec2 row_axis = vec2(1.0, 0.0);
uniform vec2 row_origin = vec2(0.0, 0.0);

// Stall geometry in metres.
uniform float stall_width = 2.5;
uniform float stall_depth = 5.0;
uniform float aisle_width = 6.0;
uniform float line_width = 0.12;

// Global wetness 0..1, as for the roads (WeatherController).
global uniform float wetness;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
			mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

// Coverage (0..1) of a line `half_width` either side of 0 at distance `d`,
// antialiased over one screen pixel.
float line_at(float d, float half_width) {
	float aa = max(fwidth(d), 0.001);
	return 1.0 - smoothstep(half_width - aa, half_width + aa, abs(d));
}

void fragment() {
	vec2 rel = world_pos.xz - row_origin;
	vec2 across_axis = vec2(-row_axis.y, row_axis.x);
	float along = dot(rel, row_axis);
	float across = dot(rel, across_axis);

	float period = 2.0 * stall_depth + aisle_width;
	float in_period = mod(across, period);
	float half_line = line_width * 0.5;

	// Separators between neighbouring stalls, only within the two stall rows.
	float in_rows = step(in_period, 2.0 * stall_depth);
	float to_separator = along - stall_width * round(along / stall_width);
	float separators = line_at(to_separator, half_line) * in_rows;
	// The line where the two rows back onto each other.
	float back = line_at(in_period - stall_depth, half_line);
	float paint = max(separators, back);

	// Asphalt grain and worn patches, so a big lot is not a flat grey sheet.
	float grain = value_noise(world_pos.xz * 6.0) * 0.6 + value_noise(world_pos.xz * 0.35) * 0.4;
	vec3 asphalt = base_color.rgb * (0.88 + 0.24 * grain);
	// Paint is worn too.
	float wear = smoothstep(0.25, 0.75, value_noise(world_pos.xz * 1.7));
	vec3 color = mix(asphalt, line_color, paint * mix(0.55, 0.9, wear));

	// Wet asphalt goes darker and glossy.
	ALBEDO = color * (1.0 - 0.35 * wetness);
	ROUGHNESS = mix(0.9 + 0.06 * grain, 0.25, wetness);
	SPECULAR = 0.5;
}
