shader_type spatial;

// Green land-cover polygons (parks, grass, farmland, ...) painted over the
// terrain. Same surface as terrain.gdshader, but without depth writes: these
// patches are coplanar with the ground and with each other, and are ordered by
// render_priority instead (see PolygonUtils.ground_render_priority).

render_mode cull_back, depth_draw_never, diffuse_burley, specular_schlick_ggx;

#include "terrain_surface.gdshaderinc"
