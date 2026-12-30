shader_type spatial;

// Procedural asphalt surface for OSM roads.
//
// All detail is faked through lighting only: the geometry stays a flat,
// terrain-draped ribbon (collision-safe, no seams between segments), while
// value-noise drives albedo speckle, roughness variation, and a perturbed
// world-space normal that reads as a bumpy, grainy asphalt surface.
//
// Noise is sampled in WORLD-SPACE XZ (not UVs) so the pattern is seamless
// across adjacent road quads and keeps a constant real-world scale regardless
// of road width, orientation, or how the ribbon was triangulated. The road's
// per-highway-type tint is injected via the `base_color` uniform so all roads
// share this one shader while keeping their distinct colors.

// depth_draw_never: roads are kept FULL-LENGTH and overlap at junctions (the
// Mapnik model — connected roads share a common surface rather than being
// trimmed apart, so there are no gaps). Coplanar overlapping asphalt would
// z-fight if each quad wrote depth, so roads do not write depth at all; the
// depth TEST still runs (terrain/buildings written earlier still occlude them),
// but road-on-road overlap is resolved purely by draw order. RoadMaterialFactory
// sets render_priority per highway class so the bigger road always paints last
// (on top), mirroring Mapnik's "all casings, then all fills" layering.
render_mode cull_back, diffuse_burley, specular_schlick_ggx, depth_draw_never;

// Per-road tint (set from ROAD_COLORS by RoadMaterialFactory).
uniform vec4 base_color : source_color = vec4(0.5, 0.5, 0.5, 1.0);

// Global wetness 0..1 (dry..soaked), driven by WeatherController via a global
// shader uniform so every road — streamed in or not — responds at once without
// the CPU touching each material. Wet asphalt goes darker and much glossier so
// SSR reflects the sky and lights, plus the bump is smoothed (a water film fills
// the surface grain). See WeatherController and terrain.gdshader.
global uniform float wetness;

// Size of one noise "tile" in meters. Smaller = finer grain.
uniform float grain_scale : hint_range(0.005, 0.1) = 0.02;
// Size of the larger blotchy patches (oil stains, wear) in meters.
uniform float patch_scale : hint_range(1.0, 40.0) = 8.0;

// How much the albedo darkens/lightens with the grain (0 = flat color).
// Kept low so the dark asphalt base stays cohesive (large swings on a dark
// base read as blotchy / washed-out and clamp at black).
uniform float albedo_variation : hint_range(0.0, 1.0) = 0.025;
// Base roughness and how much the noise modulates it. Asphalt is rough.
uniform float roughness_base : hint_range(0.0, 1.0) = 0.92;
uniform float roughness_variation : hint_range(0.0, 0.5) = 0.04;

// Strength of the faked bump (normal perturbation). 0 = perfectly smooth.
uniform float bump_strength : hint_range(0.0, 2.0) = 0.12;

// --- Lane markings ----------------------------------------------------------
// Painted markings are derived from OSM lane tags (see RoadLaneSpec) and drawn
// procedurally from the ribbon UVs: UV.x = metres travelled ALONG the road,
// UV.y = fraction ACROSS the road (0 = left edge, 1 = right edge). This keeps
// the lines glued to the carriageway on curves and needs no marking geometry.

// Master switch: 0 disables all markings (unpaved/soft ways).
uniform float markings_enabled : hint_range(0.0, 1.0) = 0.0;
// Carriageway width in metres (edge to edge), so line widths stay real-world.
uniform float road_width : hint_range(0.5, 60.0) = 5.0;
// Total number of lanes and how many run in the forward (UV +x) direction.
uniform float lane_count : hint_range(1.0, 16.0) = 2.0;
uniform float forward_lanes : hint_range(0.0, 16.0) = 1.0;
// 1.0 when the road is one-way (no centre line), else 0.0.
uniform float one_way : hint_range(0.0, 1.0) = 0.0;
// Lane boundary, counted from the left edge (0), where the direction of travel
// changes; -1 when there is none. Forward lanes sit on the right in right-hand
// traffic, so this is not simply `forward_lanes`.
uniform float divider_index : hint_range(-1.0, 16.0) = 1.0;
// Paint colour and geometry (metres) of the markings.
uniform vec3 marking_color : source_color = vec3(0.85, 0.82, 0.62);
uniform float line_width : hint_range(0.02, 0.6) = 0.12;
uniform float dash_length : hint_range(0.2, 8.0) = 3.0;
uniform float dash_gap : hint_range(0.2, 8.0) = 5.0;
// How far the markings fade out approaching a road end (metres). Lets junction
// trimming hide markings right at the mouth of an intersection.
uniform float end_fade : hint_range(0.0, 8.0) = 1.5;
// Total road length in metres (UV.x runs 0..road_length). 0 disables end fade.
uniform float road_length : hint_range(0.0, 100000.0) = 0.0;

// --- Transverse markings (crossings / stop / give-way) ----------------------
// Unlike the lane lines above (which run ALONG the road), these sit at a single
// point along it and span ACROSS the carriageway: zebra crossings, stop bars and
// give-way lines. Each comes from an OSM node placed on the way (see
// RoadMarkingSpec); we pass the metres-along position of each and a kind code so
// the shader paints the right band. MAX_TRANSVERSE_MARKINGS must match
// RoadMarkingSpec.MAX_MARKINGS.
const int MAX_TRANSVERSE_MARKINGS = 8;
// How many entries of the arrays below are valid (0 disables them entirely).
uniform int transverse_count = 0;
// Metres-along-road (UV.x space) of each transverse marking.
uniform float transverse_along[MAX_TRANSVERSE_MARKINGS];
// Kind of each marking: 1 = zebra, 2 = stop bar, 3 = give-way (dashed),
// 4 = shark's teeth (see RoadMarkingSpec.Kind). Anything else is skipped.
uniform float transverse_kind[MAX_TRANSVERSE_MARKINGS];
// Which way each marking faces: +1 when the yielding traffic drives toward
// increasing UV.x, -1 toward decreasing. Only the oriented kinds (shark's
// teeth) use it — everything else is symmetric about its centre.
uniform float transverse_facing[MAX_TRANSVERSE_MARKINGS];

// --- Tapers -------------------------------------------------------------------
// Where a road changes width into its neighbour (a lane added or dropped) the
// carriageway flares along an S-curve over the first/last few metres of the way;
// see RoadTransition, whose geometry this mirrors. Each taper is described by
//   _a = (length, width of the narrow neighbour, its lane count, its divider)
//   _b = (lanes added on the left, lanes added on the right, 0, 0)
// A length of 0 means the road keeps its width to that end.
uniform vec4 taper_start_a = vec4(0.0);
uniform vec4 taper_start_b = vec4(0.0);
uniform vec4 taper_end_a = vec4(0.0);
uniform vec4 taper_end_b = vec4(0.0);

// World-space XZ position of the fragment, passed from the vertex stage.
varying vec3 world_pos;

// Coverage of a painted line centred at `center` (in metres across the road),
// evaluated at across-position `pos_m`, using a half-texel-antialiased edge.
float line_coverage(float pos_m, float center, float half_w, float aa) {
	float d = abs(pos_m - center);
	return 1.0 - smoothstep(half_w - aa, half_w + aa, d);
}

// --- Shark's teeth (haaientanden) -------------------------------------------
// Dutch/Belgian give-way marking: a row of solid triangles across the
// carriageway whose apexes point back at the driver who must yield. Per NL RVV
// 1990 the teeth are ~0.5 m base by ~0.5 m tall with ~0.5 m gaps.
const float TOOTH_BASE = 0.5;    // metres across the road
const float TOOTH_HEIGHT = 0.5;  // metres along the road
const float TOOTH_PERIOD = 1.0;  // base + gap

// Coverage of the shark's-teeth row centred `centre` metres along the road.
//
// `facing` is the direction the YIELDING traffic travels (+1 toward increasing
// `along`). The apex must point back at that driver, so the triangle tapers
// toward SMALLER signed distance: base at the far edge, point at the near one.
// Multiplying the along-offset by `facing` puts the row into the driver's own
// frame, after which the shape is written once and works from either approach.
float shark_teeth_coverage(
		float centre, float facing, float along, float across,
		float span, float along_aa, float across_aa) {
	// Signed depth into the row from the driver's point of view, normalised so
	// 0 = apex (nearest the driver) and 1 = base (furthest).
	float u = ((along - centre) * facing + TOOTH_HEIGHT * 0.5) / TOOTH_HEIGHT;
	if (u < -along_aa || u > 1.0 + along_aa) {
		return 0.0;
	}
	// A triangle's half-width grows linearly from the apex to the base.
	float half_w_here = TOOTH_BASE * 0.5 * clamp(u, 0.0, 1.0);
	// Position within this tooth's slot, measured from the slot's centre.
	float phase = fract((across + span) / TOOTH_PERIOD) * TOOTH_PERIOD;
	float offset = abs(phase - TOOTH_PERIOD * 0.5);
	// Antialias the sloped sides across BOTH axes: near the apex the triangle is
	// narrower than a pixel, and a pure across-axis smoothstep leaves the tip
	// aliasing into a ragged spike.
	float aa = across_aa + along_aa * (TOOTH_BASE / TOOTH_HEIGHT) * 0.5;
	float tooth = 1.0 - smoothstep(half_w_here - aa, half_w_here + aa, offset);
	// Clip the row to the along-road extent so it does not bleed past its ends.
	float ends = (1.0 - smoothstep(1.0 - along_aa, 1.0 + along_aa, u))
		* smoothstep(-along_aa, along_aa, u);
	return tooth * ends;
}

// Coverage of one transverse marking of `kind`, evaluated at (`along`, `across`)
// in metres. `centre` is the marking's metres-along position; `half_w` is half
// the carriageway width so bands can be sized/insets relative to the road. The
// `along_aa`/`across_aa` are the screen-projected antialias widths of each axis.
// `facing` orients the asymmetric kinds (see shark_teeth_coverage).
//
// Bands are drawn as a function of the along-road distance to `centre`, so they
// stay perpendicular to travel and follow the road on curves for free (the UV
// frame already rotates with the ribbon).
float transverse_coverage(
		float kind, float centre, float facing, float along, float across,
		float half_w, float along_aa, float across_aa) {
	float da = abs(along - centre);          // metres along, from the band centre
	// Keep every band a little inside the kerbs so it reads as on-carriageway.
	float span = max(half_w - 0.15, 0.05);
	float edge = 1.0 - smoothstep(span - across_aa, span + across_aa, abs(across));
	if (edge <= 0.0) {
		return 0.0;
	}

	if (kind < 1.5) {
		// Zebra: broad band of stripes running ALONG the road (the classic
		// "piano key" look), so the painted bars are parallel to traffic.
		float band_half = 1.5;               // ~3 m deep crossing
		if (da > band_half + along_aa) {
			return 0.0;
		}
		float band = 1.0 - smoothstep(band_half - along_aa, band_half + along_aa, da);
		// Stripe across the carriageway: ~0.5 m painted, ~0.5 m gap.
		float stripe_period = 1.0;
		float stripe_phase = fract((across + span) / stripe_period);
		float stripe = step(stripe_phase, 0.5);
		return band * edge * stripe;
	} else if (kind < 2.5) {
		// Stop bar: a single solid transverse line ~0.4 m deep.
		float bar_half = 0.2;
		float bar = 1.0 - smoothstep(bar_half - along_aa, bar_half + along_aa, da);
		return bar * edge;
	} else if (kind < 3.5) {
		// Give-way: a dashed transverse line (short dashes across the road).
		float bar_half = 0.15;
		float bar = 1.0 - smoothstep(bar_half - along_aa, bar_half + along_aa, da);
		float dash_period = 0.9;
		float dash_phase = fract((across + span) / dash_period);
		float dash = step(dash_phase, 0.55);
		return bar * edge * dash;
	} else {
		// Shark's teeth: triangles pointing at the yielding driver (NL/BE).
		// The early-out above already rejected fragments outside the
		// carriageway; the row's own along-extent is handled internally since
		// it is asymmetric about `centre`.
		return shark_teeth_coverage(
			centre, facing, along, across, span, along_aa, across_aa) * edge;
	}
}

// Progress through a taper (0 = as narrow as the neighbour, 1 = full width) at
// `along` metres from the start of the way, and the taper that applies. The
// smoothstep is RoadTransition.smooth().
float taper_progress(float along, out vec4 ta, out vec4 tb) {
	ta = vec4(0.0);
	tb = vec4(0.0);
	if (taper_start_a.x > 0.01 && along < taper_start_a.x) {
		ta = taper_start_a;
		tb = taper_start_b;
		return smoothstep(0.0, 1.0, along / ta.x);
	}
	float to_end = road_length - along;
	if (taper_end_a.x > 0.01 && road_length > 0.01 && to_end < taper_end_a.x) {
		ta = taper_end_a;
		tb = taper_end_b;
		return smoothstep(0.0, 1.0, to_end / ta.x);
	}
	return 1.0;
}

// Position (metres across, from the centreline) of lane boundary `k` of a road
// `lanes` wide with half-width `half_w`. Boundaries 0 and `lanes` are the edge
// lines, drawn just inside the kerb; the rest are evenly spaced.
float boundary_position(int k, int lanes, float half_w, float inset) {
	if (k <= 0) {
		return -(half_w - inset);
	}
	if (k >= lanes) {
		return half_w - inset;
	}
	return -half_w + float(k) * (2.0 * half_w) / float(lanes);
}

// --- Value noise (cheap, tileable-free in world space) ----------------------

// Deterministic pseudo-random in [0,1) from a 2D integer cell.
//
// The classic `fract(sin(dot(...)))` / `fract(p.x * p.y)` hashes correlate
// strongly along axis lines, which on a large flat road ribbon lines the noise
// cells up into big diagonal streaks (the "very large noise pattern"). This is
// an integer bit-mix that decorrelates neighbouring
// cells in every direction, so no coherent large-scale structure emerges.
float hash(vec2 p) {
	uvec2 cell = uvec2(ivec2(p));
	uint h = cell.x * 1597334677u ^ cell.y * 3812015801u;
	h = (h ^ (h >> 16u)) * 2246822519u;
	h = (h ^ (h >> 13u)) * 3266489917u;
	h ^= h >> 16u;
	return float(h >> 8u) / 16777216.0;
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	// Quintic (C2-continuous) interpolation — softer than smoothstep and hides
	// the grid better, so cell boundaries don't read as faint square tiling.
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = hash(i + vec2(0.0, 0.0));
	float b = hash(i + vec2(1.0, 0.0));
	float c = hash(i + vec2(0.0, 1.0));
	float d = hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Fractal (fBm) noise: several octaves of value noise summed at halving
// amplitude and (roughly) doubling frequency. Each octave is rotated by an
// irrational angle so the lobes of successive octaves don't stack on the same
// axis — this is what actually kills the directional "large pattern" and gives
// an even, isotropic grain. Four octaves are enough for asphalt while staying
// cheap.
float fbm(vec2 p, float footprint) {
	// ~40 degree rotation reused per octave to break axis alignment.
	const mat2 rot = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80));
	float sum = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
		// Average away subpixel octaves rather than letting them shimmer.
		float visibility = 1.0 - smoothstep(0.25, 1.0, footprint);
		float sample_value = 0.5;
		if (visibility > 0.0) {
			sample_value = mix(0.5, value_noise(p), visibility);
		}
		sum += amp * sample_value;
		p = rot * p * 2.0 + 17.3;
		footprint *= 2.0;
		amp *= 0.5;
	}
	// Normalise 0.5+0.25+0.125+0.0625 = 0.9375 back to ~[0,1].
	return sum / 0.9375;
}

void vertex() {
	// Capture world-space position so the fragment stage can sample noise in
	// meters regardless of the mesh's local coordinates.
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	// Integer hashing keeps centimetre cells decorrelated without wrap seams.
	vec2 grain_uv = world_pos.xz / grain_scale;
	vec2 patch_uv = world_pos.xz / patch_scale;

	float footprint = max(length(dFdx(grain_uv)), length(dFdy(grain_uv)));
	float grain = fbm(grain_uv, footprint);
	float patch = value_noise(patch_uv);

	// Albedo: tint, darkened/lightened by grain, with subtle large blotches.
	float lum = (grain - 0.5) * albedo_variation + (patch - 0.5) * albedo_variation * 0.25;
	vec3 col = clamp(base_color.rgb + vec3(lum), vec3(0.0), vec3(1.0));
	ALBEDO = col;

	// Roughness: rough overall, slightly polished where patches are darker
	// (mimics oily/worn tire-track sheen).
	float rough = clamp(roughness_base - (patch - 0.5) * roughness_variation * 2.0, 0.0, 1.0);
	float spec = 0.4;

	// Wet asphalt: darken the albedo (water soaks the surface dark), collapse the
	// roughness toward a near-mirror so SSR paints the sky/lights onto the road,
	// and lift specular. The `patch` term is reused so the wettest sheen pools in
	// the low (darker) spots, reading as shallow puddles rather than a flat gloss.
	float wet = clamp(wetness, 0.0, 1.0);
	if (wet > 0.001) {
		float puddle = wet * (0.6 + 0.4 * (1.0 - patch)); // wetter in the dips
		ALBEDO = col * (1.0 - 0.45 * wet);
		rough = mix(rough, 0.08, puddle);
		spec = mix(spec, 0.85, wet);
	}

	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = spec;

	// Faked bump: derive a gradient of the grain noise in world XZ and tilt the
	// normal accordingly. Surface geometry is untouched (flat, collision-safe).
	// A water film smooths the surface, so fade the bump out as it gets wet.
	float bump = bump_strength * (1.0 - 0.85 * wet);
	float hx = fbm(grain_uv + vec2(0.5, 0.0), footprint)
		- fbm(grain_uv - vec2(0.5, 0.0), footprint);
	float hz = fbm(grain_uv + vec2(0.0, 0.5), footprint)
		- fbm(grain_uv - vec2(0.0, 0.5), footprint);
	// Perturb in tangent space (Godot's NORMAL_MAP expects a [0,1] tangent normal).
	vec3 n = normalize(vec3(-hx * bump, -hz * bump, 1.0));
	NORMAL_MAP = n * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 1.0;

	// Where along a taper we are decides how wide the carriageway is here, so
	// every marking below is placed against the LOCAL half-width. UV.y is the
	// fraction across that local width.
	vec4 taper_a;
	vec4 taper_b;
	float taper_s = taper_progress(UV.x, taper_a, taper_b);
	bool tapered = taper_a.x > 0.01;
	float body_half_w = road_width * 0.5;
	float narrow_half_w = tapered ? taper_a.y * 0.5 : body_half_w;
	float local_half_w = mix(narrow_half_w, body_half_w, taper_s);
	float local_across = (UV.y - 0.5) * 2.0 * local_half_w;

	// --- Painted lane markings ---------------------------------------------
	if (markings_enabled > 0.5 && road_width > 0.01) {
		// Position across the road in metres (0 at centre, ±half_w at edges).
		float across = local_across;
		float along = UV.x;                          // metres travelled

		// Antialias width ~= half a screen-projected metre of the across axis.
		float aa = fwidth(across) * 0.75 + 0.0005;
		float half_line = line_width * 0.5;

		float paint = 0.0;   // accumulated marking coverage 0..1

		// Dashed cadence along the road (shared by every same-direction divider).
		float period = max(dash_length + dash_gap, 0.001);
		float dash_phase = fract(along / period) * period;
		float dash_aa = fwidth(along) + 0.01;
		float dash_on = 1.0 - smoothstep(dash_length - dash_aa, dash_length + dash_aa, dash_phase);

		// Lane boundaries 0..lane_count: the two edge lines (solid, just inside
		// each kerb so they read as the carriageway boundary) and the evenly
		// spaced dividers between them.
		float edge_inset = min(half_line + 0.10, narrow_half_w);
		int lanes_i = max(int(lane_count + 0.5), 1);
		int div_i = int(floor(divider_index + 0.5));
		bool two_way = one_way < 0.5 && div_i > 0 && div_i < lanes_i;

		// Through a taper the lines of the narrow neighbour slide to their place
		// in the full-width layout. Lane k of the neighbour is lane k + added-left
		// here; a line with no counterpart (the edge of a lane that is being
		// added) starts out on the neighbour's edge line and opens away from it.
		int narrow_lanes = tapered ? max(int(taper_a.z + 0.5), 1) : lanes_i;
		int narrow_div = tapered ? int(floor(taper_a.w + 0.5)) : -1;
		int added_left = tapered ? int(taper_b.x + 0.5) : 0;

		for (int j = 0; j <= lanes_i; j++) {
			float pos = boundary_position(j, lanes_i, body_half_w, edge_inset);
			bool edge_line = (j == 0 || j == lanes_i);
			bool dir_line = two_way && j == div_i;
			if (tapered) {
				int k = j - added_left;
				float narrow_pos = boundary_position(
					clamp(k, 0, narrow_lanes), narrow_lanes, narrow_half_w, edge_inset);
				pos = mix(narrow_pos, pos, taper_s);
				if (taper_s < 0.5) {
					// The marking keeps the neighbour's meaning until half way:
					// its edge line turns into a dashed divider only once the
					// new lane is wide enough to drive in.
					edge_line = (k <= 0 || k >= narrow_lanes);
					dir_line = (narrow_div > 0 && k == narrow_div);
				}
			}
			float cov = line_coverage(across, pos, half_line, aa);
			if (cov <= 0.0) {
				continue;
			}
			if (edge_line) {
				paint = max(paint, cov);
			} else if (dir_line) {
				// Direction divider: solid centre line (double look via a small
				// twin stroke) — always painted, never dashed.
				float dbl = max(
					line_coverage(across, pos - half_line * 1.6, half_line * 0.7, aa),
					line_coverage(across, pos + half_line * 1.6, half_line * 0.7, aa));
				paint = max(paint, dbl);
			} else {
				// Same-direction lane divider: dashed.
				paint = max(paint, cov * dash_on);
			}
		}

		// Fade markings out near either end of the road so a trimmed junction
		// mouth doesn't show paint running into the cross street.
		float fade = 1.0;
		if (road_length > 0.01 && end_fade > 0.001) {
			float d_end = min(along, road_length - along);
			fade = clamp(d_end / end_fade, 0.0, 1.0);
		}
		paint *= fade;

		ALBEDO = mix(ALBEDO, marking_color, clamp(paint, 0.0, 1.0));
		// Fresh paint is smoother/brighter than the surrounding asphalt.
		ROUGHNESS = mix(ROUGHNESS, 0.55, clamp(paint, 0.0, 1.0));
	}

	// --- Transverse markings (crossings / stop / give-way) -----------------
	// Painted independently of `markings_enabled`: a crossing or stop bar is
	// drawn from OSM nodes on the way and should appear even on undivided roads
	// that carry no lane lines, as long as the carriageway width is known.
	if (transverse_count > 0 && road_width > 0.01) {
		float half_w = local_half_w;
		float across = local_across;
		float along = UV.x;
		float across_aa = fwidth(across) * 0.75 + 0.0005;
		float along_aa = fwidth(along) * 0.75 + 0.0005;

		float tpaint = 0.0;
		for (int i = 0; i < MAX_TRANSVERSE_MARKINGS; i++) {
			if (i >= transverse_count) {
				break;
			}
			tpaint = max(tpaint, transverse_coverage(
				transverse_kind[i], transverse_along[i], transverse_facing[i],
				along, across, half_w, along_aa, across_aa));
		}

		ALBEDO = mix(ALBEDO, marking_color, clamp(tpaint, 0.0, 1.0));
		ROUGHNESS = mix(ROUGHNESS, 0.55, clamp(tpaint, 0.0, 1.0));
	}
}
