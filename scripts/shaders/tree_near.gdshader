shader_type spatial;
render_mode cull_disabled;

// A forest tree's full model near the player. It dithers out between fade_start
// and fade_end as tree_impostor.gdshader dithers in, and collapses beyond, so
// the trees of a nearby chunk past the fade cost vertices but no pixels. A tree
// on the sight line from the camera to the car dithers away too.
// Otherwise the same plain colour material as the imported model.

#include "res://scripts/shaders/tree_fade.gdshaderinc"

uniform vec4 albedo : source_color = vec4(1.0);
uniform float roughness = 0.9;
uniform float metallic = 0.0;
uniform float specular = 0.5;
// The model's height in metres at scale 1, for tree_hidden.
uniform float tree_size = 10.0;

varying float fade;
varying float hidden;

void vertex() {
	fade = tree_fade(MODEL_MATRIX[3].xyz);
	hidden = tree_hidden(MODEL_MATRIX[3].xyz, tree_size * length(MODEL_MATRIX[0].xyz));
	if (fade >= 1.0 || hidden >= 1.0) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	float threshold = tree_dither(FRAGCOORD.xy);
	if ((fade > 0.0 && threshold < fade) || threshold < hidden) {
		discard;
	}
	ALBEDO = albedo.rgb;
	ROUGHNESS = roughness;
	METALLIC = metallic;
	SPECULAR = specular;
}
