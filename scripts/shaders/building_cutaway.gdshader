shader_type spatial;
render_mode unshaded, depth_draw_never, shadows_disabled;

// Stands in for a building's own materials while it hides the car from the
// camera. It leaves a faint shell, traces the footprint at street level so the
// player can still see what they would hit, and clears a hole around the car.

uniform vec3 car_center = vec3(0.0);
uniform vec4 tint : source_color = vec4(0.31, 0.46, 0.62, 1.0);
uniform float clear_inner = 2.5;
uniform float clear_outer = 5.0;
uniform float shell_alpha = 0.06;
uniform float edge_alpha = 0.5;

varying float height;
varying float wall;

void vertex() {
	// The meshes sit at their building's origin, which is the terrain height.
	height = (MODEL_MATRIX * vec4(VERTEX, 1.0)).y - MODEL_MATRIX[3].y;
	wall = 1.0 - abs((MODEL_NORMAL_MATRIX * NORMAL).y);
}

void fragment() {
	// Only upright faces mark the footprint. A slab would cover the whole lot.
	float edge = wall * (1.0 - smoothstep(0.10, 0.20, abs(height - 0.1)));
	vec3 target = (VIEW_MATRIX * vec4(car_center, 1.0)).xyz;
	// Perspective rays fan out from the eye; orthogonal ones run parallel to -Z.
	bool orthogonal = PROJECTION_MATRIX[3][3] > 0.5;
	float clearance = orthogonal
		? length(VERTEX.xy - target.xy)
		: length(cross(normalize(VERTEX), target));
	// Stacked walls and roof tiles would otherwise add up over the car.
	ALBEDO = tint.rgb;
	ALPHA = mix(shell_alpha, edge_alpha, edge) * smoothstep(clear_inner, clear_outer, clearance);
}
