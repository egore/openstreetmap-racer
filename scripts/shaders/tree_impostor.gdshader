shader_type spatial;
render_mode skip_vertex_transform, cull_disabled;

// Distant forest tree: a camera-facing quad showing the tree as baked from the
// nearest of `views` directions around its trunk (tools/bake_tree_impostors.py),
// blended with the next one. Its normals are baked too, so the live sun lights
// it like the model. Inside `fade_start` the full model takes over; between the
// two distances both dither, complementary to tree_near.gdshader.
//
// INSTANCE_CUSTOM: r = model row in the atlas, g = frame size (m), b = the
// frame's padding below the trunk base (m). The instance basis carries the
// tree's yaw and scale.

#include "res://scripts/shaders/tree_fade.gdshaderinc"

uniform sampler2DArray albedo_atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2DArray normal_atlas : filter_linear_mipmap, repeat_disable;
uniform int views = 8;
uniform float alpha_cut = 0.5;
uniform float roughness = 0.9;

varying flat int layer0;
varying flat int layer1;
varying float blend;
// The instance's own x and z axes in world space, to rebuild each view's frame.
varying vec3 axis_x;
varying vec3 axis_z;
varying float angle0;
varying float fade;
varying float hidden;

void vertex() {
	vec3 origin = MODEL_MATRIX[3].xyz;
	float s = length(MODEL_MATRIX[0].xyz);
	axis_x = MODEL_MATRIX[0].xyz / s;
	axis_z = MODEL_MATRIX[2].xyz / s;
	fade = tree_fade(origin);

	// Face the viewer's axis, not its position: in the shadow pass the "camera"
	// is the sun, so the shadow is cast by the view seen from the sun.
	vec3 back = INV_VIEW_MATRIX[2].xyz;
	vec3 f = vec3(back.x, 0.0, back.z);
	f = length(f) > 1e-4 ? normalize(f) : vec3(0.0, 0.0, 1.0);
	vec3 r = vec3(f.z, 0.0, -f.x);

	float frame = INSTANCE_CUSTOM.g * s;
	float pad = INSTANCE_CUSTOM.b * s;
	hidden = tree_hidden(origin, frame);
	vec3 world = origin + r * (VERTEX.x * frame) + vec3(0.0, VERTEX.y * frame - pad, 0.0);

	float step_angle = TAU / float(views);
	float a = atan(dot(f, axis_x), dot(f, axis_z));
	float idx = a / step_angle;
	idx = idx < 0.0 ? idx + float(views) : idx;
	int k0 = int(floor(idx)) % views;
	blend = fract(idx);
	angle0 = float(k0) * step_angle;
	int row = int(INSTANCE_CUSTOM.r + 0.5);
	layer0 = row * views + k0;
	layer1 = row * views + (k0 + 1) % views;

	// Nothing to draw where the model shows instead, or where the tree blocks
	// the car from the camera; collapse the quad.
	if (fade <= 0.0 || hidden >= 1.0) {
		world = origin;
	}
	VERTEX = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
	NORMAL = mat3(VIEW_MATRIX) * f;
}

vec3 view_normal(vec3 encoded, float angle) {
	vec3 n = encoded * 2.0 - 1.0;
	vec3 out_dir = axis_x * sin(angle) + axis_z * cos(angle);
	vec3 right = axis_x * cos(angle) - axis_z * sin(angle);
	return right * n.x + vec3(0.0, n.y, 0.0) + out_dir * n.z;
}

void fragment() {
	float threshold = tree_dither(FRAGCOORD.xy);
	if ((fade < 1.0 && threshold >= fade) || threshold < hidden) {
		discard;
	}
	vec4 a0 = texture(albedo_atlas, vec3(UV, float(layer0)));
	vec4 a1 = texture(albedo_atlas, vec3(UV, float(layer1)));
	vec4 albedo = mix(a0, a1, blend);
	if (albedo.a < alpha_cut) {
		discard;
	}
	vec3 n0 = view_normal(texture(normal_atlas, vec3(UV, float(layer0))).rgb, angle0);
	vec3 n1 = view_normal(texture(normal_atlas, vec3(UV, float(layer1))).rgb,
		angle0 + TAU / float(views));
	ALBEDO = albedo.rgb;
	ROUGHNESS = roughness;
	NORMAL = normalize(mat3(VIEW_MATRIX) * normalize(mix(n0, n1, blend)));
}
