shader_type spatial;

// Procedural vegetated ground for the terrain mesh. The surface itself lives in
// terrain_surface.gdshaderinc, shared with the land-cover overlay shader.

render_mode cull_back, diffuse_burley, specular_schlick_ggx;

#include "terrain_surface.gdshaderinc"
