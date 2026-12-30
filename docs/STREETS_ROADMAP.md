# Streets Roadmap — toward GTA-grade roads

Tracks the road/intersection rendering system: what shipped in v1, what is
deliberately deferred, and what we learned building it. Companion to
`MAKE_IT_FORZA.md`, which covers the surface/lighting side of the same goal.

## Where we started

Every OSM way was drawn as a full-length miter-joined ribbon that simply
**overlapped** other ways where they met — the Mapnik model. Z-fighting was
avoided by never writing depth and painting bigger road classes last.

From above that reads fine. At street level it obviously isn't a road network:

- There was no intersection surface at all, just two ribbons crossing.
- Lane lines ran straight through crossings.
- Kerbs stopped dead in mid-air wherever two streets met.
- `layer` / `bridge` / `tunnel` were ignored entirely for roads, so an overpass
  was painted flat onto the road it crossed.
- A ~220-line "lane attachment" workaround nudged narrow roads sideways onto a
  wider road's lane centre to disguise the missing junction. It also scanned
  every way in the tile per road, i.e. O(n²) per tile.

## v1 — shipped

Intersections are now real geometry.

### Junction solving — `scripts/road_junction_solver.gd`
Pure geometry, no scene tree, exactly unit-testable.

- **Arm-based detection.** A node is a junction when 3+ road *arms* meet there.
  Counting arms rather than ways is essential: a `+` crossing is only two ways,
  but each passes through and leaves in two directions. Counting ways would
  score it 2 and miss it — while a road merely continuing into another way also
  scores 2 but must *not* be treated as an intersection.
- **Trim distances.** Each arm is pulled back far enough to clear the corners it
  participates in, clamped so an acute fork can't eat a whole street.
- **Cap polygon** with rounded corner fillets, walked in bearing order.
- **Deterministic** by construction — this is load-bearing, see the halo below.

### Rendering — `scripts/osm_junction_builder.gd`
Intersection surface (terrain-draped like the ribbons), kerb corners wrapping
the junction, dropped-kerb ramps where pavement meets each arm, and painted stop
bars per approach. Junction markings are **explicit geometry** because the cap
has no along/across parameterisation for the shader's UV-driven lane lines.

### Tile-boundary correctness — `scripts/road_network_context.gd`
A junction near a tile border has arms owned by neighbouring tiles. Solving from
one tile's ways alone sees too few arms and computes a different trim than the
neighbour does — cutting the same street at two different points and leaving a
visible step on the seam.

Each tile is therefore solved against a **halo** of its eight neighbours, pulled
through the existing mutex-guarded LRU. Because the solver is deterministic,
tiles independently reach identical answers. Cap ownership is by containing
tile, so exactly one tile draws each intersection (duplicates would z-fight;
none would leave a hole).

Solving runs in the **worker-thread parse phase**, so it costs nothing from the
main thread's frame budget.

### Shared cross-section rules — `scripts/road_profile.gd`
Width, colour, kerb and layer rules in one place. The solver and the ribbon
builder must agree on width to the centimetre or caps won't meet ribbon mouths;
sharing this module makes that class of bug structurally impossible.

Also fixed here: OSM `sidewalk=separate` means *the footway is mapped as its own
way, so draw no inline kerb*. The old code drew a kerb **only** for `separate` —
exactly backwards.

### Layers
`layer` / `bridge` / `tunnel` now separate crossing roads vertically instead of
by paint order, inferring a level from `bridge=yes` / `tunnel=yes` when `layer`
is omitted. Tunnels are no longer drawn on the surface. (The v1 mechanism, a flat
5 m lift, was replaced in v3 — see *v3 — bridges and elevated roads*.)

### Surface detection — `scripts/surface_detector.gd`
Now tests real mesh triangles rather than bounding boxes. The AABB approximation
was defensible for long ribbons but broke on intersections: a 45° road's AABB is
roughly twice the carriageway, so the car read "on tarmac" while driving over
grass beside it.

### Validation
| Metric | Result |
| --- | --- |
| Real intersections built (Netherlands extract) | 418 across 145 tiles |
| Cap triangulation failures | **0** (was 44 before the corner-pairing fix) |
| Junction solve, average per tile | 3.2 ms (worker thread) |
| Junction solve, worst tile | 6.2 ms (worker thread) |
| Test suite | 697 passing, 0 failures |

## v1.1 — rounded corners (ported from openclou's RoadLayout)

- **Kerb radius.** Each arm retreats an extra `CORNER_RADIUS / tan(gap / 2)`
  past the sharp corner (capped at `MAX_ROUNDING`), so the kerb can turn on a
  radius. Before, a right-angle crossing cut every arm exactly at the sharp
  corner and the intersection had square corners.
- **One kerb line.** `Junction.corners` holds a quadratic Bézier per corner,
  tangent to both road edges. The cap outline is threaded through those points
  and `OSMJunctionBuilder` builds the kerb on them, so pavement and asphalt
  share one edge. They used to be two different curves, which laid the pavement
  up to a metre over the asphalt on oblique corners.
- **Fitted trims.** `_fit_links` shrinks the trims at both ends of every stretch
  of road to the budget `OSMWayBuilder` cuts ribbons by (`MAX_TRIM_FRACTION`),
  and makes the caps meet where the ribbon would be too short to draw. Caps of
  neighbouring junctions no longer overlap and z-fight, and ribbons end exactly
  at the cap. In a 12×12 tile block, 18 of 364 links overlapped before; the
  longer rounded trims alone would have made it 58; fitted, it is 0. Three
  more junctions (4 of 487) now fall back to the convex hull, where the fit
  leaves an acute fork less road than its corner needs.
- **Corner pavement meets the road's.** Its outer edge leaves each mouth square
  to the road, like the road's own pavement ends, instead of along a chord a
  few degrees off (a 7–8 cm notch), and it has an outer wall like the road's.
  openclou also blends pavement width and kerb height round the corner; both
  are constants here, so there is nothing to blend.

## v1.2 — rounded roads (`scripts/road_centreline.gd`)

Roads used to be the OSM node polyline with mitred edges, so every node was a
kink and a corner mapped with one node turned on the spot. `RoadCentreline`
rounds each interior bend with a circular arc tangent to both segments. An
arc turns at a constant rate; a Bézier between the same tangent points, as
first used here, is 1/cos(turn / 2) times tighter at its apex (41% on a right
angle). The arc also cuts deeper, so `MAX_DEVIATION` shortens its legs; net,
a single-node right angle's tightest radius went from 3.0 to 3.6 m (2.8 to
3.6 m between short segments), and gentle bends barely change. The idea came
from the `feat/cury-roads` experiment, which joined nodes with lines
and arcs but passed through every node and got too curvy on real data.

- **Inside the corner, not through the node.** openclou's roads are Béziers
  *through* their nodes, which is right when you place the nodes yourself. A
  mapper puts the node on the corner, and a curve through it bulges onto the
  verge, so here the curve cuts inside. `MAX_DEVIATION` (1.5 m) keeps a
  single-node corner from cutting into the buildings inside it; on densely
  noded curves the bends meet at segment midpoints and form one smooth curve.
- **Pinned nodes.** Junction nodes (`RoadNetworkContext.junction_nodes`) and
  way ends are never moved, so arms, caps and the traffic graph still meet
  there.
- **One line for everyone.** The junction solver's arms, the ribbon, marking
  distances (`RoadMarkingSpec.from_way`'s `node_along`) and the traffic graph
  all use it, so cars drive the road that is drawn.
- **Pavement follows the bend.** Each end of a pavement segment is now pushed
  out along its own mitre; using the start's direction for both ends left a
  comb of ticks along every curve.

Cost: solving rose from ~2.8 to ~3.7 ms per tile (worker thread), as each tile
rounds every way in its halo.

## v3 — bridges and elevated roads

### Where bridges stand after v1

`layer` / `bridge` / `tunnel` separate crossing roads, but only by a placeholder:
`RoadProfile.layer_offset()` is `layer × 5 m`, applied to the whole ribbon as
`mesh_instance.position.y`. That is a flat plank, not a bridge.

1. **A 5 m step at both ends.** Junction caps, approach roads and terrain stay at
   ground level; only the bridge is lifted.
2. **The deck is draped, then lifted.** It follows every DEM bump plus 5 m. The
   Copernicus DEM is a *surface* model, so a dyke is terrain: the 650 m
   `Dammenweg` bridge samples 7.5 → 11 → 0 m, and a flat +5 m floats over it.
3. **Nothing collides with it.** The only road-related physics body is the
   terrain trimesh, so the player and every AI car drive at ground level,
   through or under the visible deck.
4. **Traffic ignores layers.** `TrafficRoadNetwork` uses the DEM height of each
   node, and tunnel roads are only skipped when *drawing*, so AI cars still drive
   them.
5. **`layer=1` without `bridge=*` is lifted too** (ramps, embankments).

In the baked Zeeland tiles there are 242 distinct bridge ways. The median is 12 m
long, 90 % are under 53 m, 163 are footways/paths/cycleways, and nearly all are a
two-node way over a ditch or canal. A 5 m clearance is wrong for nearly all of
them.

### Design: one vertical profile per elevated way

Everything that needs the height of a bridge reads the same pure profile instead
of a node offset.

- **`BridgeProfile`** (`scripts/bridge_profile.gd`) — pure maths, no scene tree.
  Given stations along a way, the ground height under each, and the clearance each
  needs, it returns the lowest deck line that
  - is anchored at the ground (or at an approach ramp's height) at both ends,
  - never climbs steeper than `MAX_GRADE` (6 %),
  - clears `ground + clearance` everywhere it physically can, and
  - has its crest eased so it reads as a vertical curve, not a tent.
  Short bridges stay almost flat, as in reality: a 12 m bridge cannot rise more
  than ~0.4 m at 6 %.
- **`RoadElevation`** (`scripts/road_elevation.gd`) — plans every elevated way of
  a tile's road halo: which ways are bridges, what each crosses (and so how much
  clearance it needs), and which ground-level ways must ramp up to meet a bridge
  end. Pure and deterministic like the junction solver, and for the same reason:
  tiles solve against the same halo and so build the same deck. Every input is
  bounded in reach (ramps ≤ 150 m, clearance ramps ≤ ~85 m), well inside the
  one-tile halo, so no tile needs to see a whole 650 m bridge's surroundings.
- **`RoadNetworkContext.elevations`** carries the plan; the way builder, the
  traffic graph and the vegetation placer read it.
- **`BridgeStructure`** (`scripts/bridge_structure.gd`) — everything built under
  and beside the deck: soffit, fascia, parapets, piers, abutments, colliders.

### Rules

- Only `bridge=*` ways ride above the ground. `layer` only decides which crossing
  needs clearance, so a `layer=1` ramp is no longer lifted 5 m.
- Clearance is by what is crossed: ~5 m over a road or railway on a lower layer,
  ~2 m over a waterway, ~1 m otherwise (ditches, unmapped gaps).
- Vertices carry absolute Y. Nothing is lifted by `position.y` any more.
- A bridge end that is a junction (3+ arms) stays at ground height, because the
  junction cap is draped on the terrain. Only a plain continuation can be raised
  and ramped.
- Approach ramps are solid: the road is raised, the sides are skirted down to the
  terrain and the collider fills the embankment.
- Tunnels are not drawn, not driven and carry no trees.

### Staging

| Step | Work | Result |
| --- | --- | --- |
| 1 | `BridgeProfile` + tests; bridge-only lift; absolute-Y vertices | No more 5 m steps or floating planks |
| 2 | Deck colliders; traffic reads the profile; tunnels leave the traffic graph | Bridges are drivable by the player and AI |
| 3 | Soffit, fascia, parapets, piers; rail and waterway bridges; no trees/lamps on decks | Bridges read as bridges |
| 4 | Crossing-aware clearance; approach ramps | Overpasses clear the road below |

### Status

### Bridges — what shipped

All four steps are in.

- **Deck line.** `BridgeProfile` solves the lowest deck at ≤ 6 % grade; bridge ways
  chained through plain continuation nodes are solved as one run, so a long bridge
  split into several ways has one smooth deck.
  The deck never sags below the chord between its anchors, so a bridge between
  two high banks runs straight across instead of dipping towards the river.
- **Clearance.** `RoadElevation` finds what each run crosses (road 5.0 m, path
  2.8 m, rail 5.5 m, navigable water 3.0 m, otherwise 1 m) and lifts only as far as
  needed. Plans lifting less than 0.15 m are dropped and drawn flush.
- **Approaches.** Ground-level continuation ways ramp up to a raised bridge end
  (≤ 150 m, ≥ 0.75 m lift) as embankments with retaining skirts and solid colliders.
- **Side paths.** A footway, path or cycleway bridge running parallel beside a
  raised road deck (within 6 m of its edge for at least half its length) takes
  the deck's height there, so separately mapped sidewalks split at stairs or
  crossings stay on the bridge instead of dropping to the ground at every split.
- **Footbridges.** A run of footways, paths, cycleways or steps may climb at
  0.7 (a flight of steps) instead of 6 %, so a short footbridge over a street
  reaches the clearance instead of blocking the road a metre above it.
- **Junction pins.** Only nodes where streets meet in a junction cap hold a deck
  down; a footpath joining a bridge mid-span does not.
- **Piers.** Piers keep 1 m clear of every street and railway on the ground
  below; a rejected pier moves on along the deck.
- **Skyways.** A covered footway bridge across a street (`bridge=covered` or
  `covered=yes`) hangs one storey (6 m) up for its whole length, with no ramps,
  piers, parapets or colliders, so cars drive underneath it.
- **Structure.** Soffit, fascia, parapets (≥ 0.6 m up) and piers (≥ 1.5 m clear)
  under road, rail and waterway bridges; convex colliders for the player's wheels.
- **Traffic.** `TrafficRoadNetwork` follows the same plans, so AI cars drive on the
  deck; tunnel ways are left out of the graph.
- **Decorations.** Lamps and other nodes on a bridge are lifted onto the deck (as
  copies, since nodes are shared across tiles); trees keep off bridge footprints.
- **Tile borders.** Plans only depend on things within the 3×3 halo (ramps ≤ 150 m),
  so neighbouring tiles agree on the deck height. Checked on the baked Zeeland tiles:
  41 bridges seen from several tiles, 0 disagreeing profiles; planning averages
  ~6.5 ms per tile with a bridge (max 41 ms).

Cars ride the terrain mesh (`ground_sampler`), which is below a deck, so
`TrafficRoadNetwork.deck_height_at` tells a car which deck it is on. It is matched
by the height of the car's route, because the road under a bridge shares its x/z.

Not done: a visual pass in a real window.

## v2 — deferred, in rough priority order

### 1. Roundabouts
The dataset has **33k** `junction=roundabout` ways, so this is the highest-value
remaining item. Roundabouts are closed *ways*, not junction nodes, and need a
different generator: ring carriageway, central island, arms trimmed to the ring
rather than to a cap polygon. They currently fall through to ordinary ribbon
rendering, so a roundabout reads as a loop of road rather than a roundabout.

### 2. Lane lines terminating before the junction
Lane markings currently run to the trimmed ribbon end. Real roads stop the
centre line short of the crossing. The shader already has an `end_fade` uniform
and `road_length`; this is mostly a matter of feeding it the trimmed length.

### 3. Crosswalks at junction approaches
Stop bars ship in v1; zebra crossings on junction arms do not. `RoadMarkingSpec`
already classifies crossing nodes for ribbons — the work is placing them on the
approach, oriented to that arm, as cap geometry.

### 4. Turn arrows
Needs `turn:lanes` parsing plus arrow geometry (or an SDF in the paint shader).
Cosmetic but a strong GTA cue.

### 5. Turn pockets / flares
Approach lanes widening into dedicated turn lanes. Requires per-arm width to
vary along its length, which the current constant-width ribbon can't express —
the largest structural change on this list.

### 6. Median islands
Raised or painted dividers on larger roads. Needs `dual_carriageway` handling to
avoid fighting with OSM's convention of mapping divided roads as two ways.

### 7. Collidable kerbs
Kerbs are visual-only in v1. Making them collidable means a StaticBody per
junction and segment; it needs care so the car doesn't catch on seams, and
should be measured behind a toggle before being switched on by default.

### 8. Per-tile mesh merging
Roads and junctions are still one mesh per feature. Batching per tile would cut
draw calls substantially. Deferred because it interacts with surface detection
and unload granularity, and no frame-rate problem has been demonstrated yet —
worth doing when there's a profile to point at.

## Notes for whoever picks this up

**Cap winding is load-bearing.** Arms sort by increasing `atan2(dir.z, dir.x)`.
A cap must pair each arm's RIGHT edge with the NEXT arm's LEFT edge. The
opposite pairing connects each arm to the far side of the junction and produces
a self-intersecting star that will not triangulate at all — the intersection
renders as a hole rather than as anything visibly wrong, so it's easy to
misdiagnose. `_corner_distance` must use the *same* pairing as `_fillet`.

**Test `raw_cap`, not `cap`.** The convex-hull repair that rescues acute forks
will also quietly paper over a broken corner calculation. Assertions on cap
geometry should use `Junction.raw_cap` (the walk before repair) or they pass
with the maths wrong. Verified by reintroducing the corner-pairing bug and
confirming the test fails.

**Symmetric test fixtures hide corner bugs.** A `+` crossing has four congruent
corners, so it stays valid under transformations that break real junctions. The
corner-pairing bug passed every synthetic test and only surfaced against the
real extract. Asymmetric fixtures earn their keep here.
