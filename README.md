# OpenStreetMap Racer

A Godot 4 driving game that dynamically renders OpenStreetMap data as 3D environments,
with a physically-based, Forza-inspired visual treatment: screen-space reflections,
glow, ambient occlusion, an ACES colour grade, clear-coat car paint, procedural
brick/roof/grass materials, depth of field, and toggleable wet-road weather.

![Screenshot](docs/screenshot.png)

To retake it, run `godot --path . --resolution 1280x720 -s tools/readme_screenshot.gd`
(it needs a window, not `--headless`).

## How It Works

### Architecture

1. **OSM Parser** (`scripts/osm_parser.gd`) — Parses `.osm` XML files into structured data (nodes, ways, relations). Converts lat/lon to local meter-based coordinates using equirectangular projection.

2. **Tile Manager** (`scripts/osm_tile_manager.gd`) — Divides the world into a grid of tiles (default 200m × 200m). As the camera moves, nearby tiles are loaded and distant ones are unloaded. The OSM file is parsed once at startup into an in-memory spatial index. Tiles are requested nearest first, with the ones the camera looks towards pulled forward (`tiles_by_heading`), so streaming catches up where the car is going rather than where it has been. In the game's main scene the tile manager loads the map chosen on the title screen (`use_selected_location`, see *Map Chooser & Locations*).

3. **Way Builder** (`scripts/osm_way_builder.gd`) — Generates terrain-draped ribbon meshes for linear ways: roads (`highway=*`, width/color by type — motorway, primary, residential, footway, etc.), waterways (`waterway=*`) as blue ribbons, and railways (`railway=rail|tram|light_rail|…`) as a ballast bed with two steel rail strips.

4. **Infrastructure Builder** (`scripts/osm_infrastructure_builder.gd`) — Builds elevated structures that ride above the ground rather than draping onto it: overhead power lines (`power=line|minor_line|cable`) as drooping catenary cables strung between towers/poles, and sign gantries (`man_made=gantry`) as a raised cross-beam on support legs.

5. **Building Builder** (`scripts/osm_building_builder.gd`) — Extrudes 3D buildings from OSM way outlines tagged with `building=*`. Height is determined from `height`, `building:levels` tags, or a default. Supports `roof:shape` with 12 roof types (flat, gabled, hipped, pyramidal, skillion, half-hipped, gambrel, mansard, round, dome, onion, saltbox, sawtooth) plus `roof:height`, `roof:colour`, `roof:levels`, and `roof:orientation` tags.

6. **Asset Placer** (`scripts/osm_asset_placer.gd`) — Places colored placeholder boxes for point features (nodes with tags): traffic lights (green box), trees (green box), benches (brown box), bus stops (blue box), etc. Street lamps are a special case — instead of a flat box they get a pole, a glowing emissive bulb and an `OmniLight3D` that turns on after dark (see *Street Lamp Lights* below). **Edit the `ASSET_DEFS` dictionary to add more asset types.**

7. **Relation Builder** (`scripts/osm_relation_builder.gd`) — Handles OSM relations, primarily `type=multipolygon` for complex buildings and land areas.

8. **Car Controller** (`scripts/car_controller.gd`) — WASD driving on a `VehicleBody3D`, with a steering rack, driving assists (traction control, ABS, stability control) and a gearbox (`scripts/transmission.gd`) whose gear bands are six geometric steps up to the top speed, or come from a real gearbox's ratios. A vehicle spec file can override the arcade tune, and the main scene's car becomes the one chosen in the car selector (see *Car Selector & Vehicle Specs*).

9. **Height Provider** (`scripts/height_provider.gd`) — Samples terrain elevation from a pre-baked DEM heightmap (Copernicus GLO-30 or NASA SRTM). When present, OSM nodes are lifted onto the terrain and the ground becomes a displaced mesh. Degrades to a flat world when no DEM is baked. An `.osm` file brings its own heightmap when a `<name>.dem.png` / `<name>.dem.json` pair sits next to it (`OSMParser.dem_paths_for`), which is how an imported location carries its terrain; any other file uses `data/map.dem.*`.

10. **Sky Controller** (`scripts/sky_controller.gd`) — Owns the sky and key lighting, and blends between a **day** and a **night** preset on demand. A procedural sky shader (`scripts/shaders/sky.gdshader`) renders a gradient dome, a sun disk with atmospheric glow, and drifting fractal-noise clouds. The controller keeps the sky shader, the `DirectionalLight3D` (sun/moon), and the environment's fog and ambient light in agreement, and animates a smooth crossfade when toggled. Edit the `DAY` and `NIGHT` dictionaries to retune either palette.

11. **Headlights** (`scripts/headlights.gd`) — A self-contained component under the car holding two forward-facing `SpotLight3D` beams and the glowing lamp faces. It exposes a single `set_on(bool)` intent and fades the beams + lamp emission up/down like real bulbs. `main.gd` (the composition root) connects the sky controller's `day_night_changed` signal to it, so the headlights **switch on automatically after dark and off by day** — the car owns the lights, the sky controller decides when it's dark, and neither knows about the other.

12. **Traffic** (`scripts/traffic/`) — AI vehicles that drive the OSM roads around the player.
    - **Road graph.** `TrafficRoadNetwork` flattens every drivable `highway=*` way into centreline segments split at junction nodes, honouring `oneway=*` and roundabouts, with a width, a width-scaled car capacity, a speed limit (from `maxspeed`, else the road class) and a roundabout flag. Two-way roads too narrow for oncoming cars to pass (< 4.4 m) carry no traffic. The graph is rebuilt off-thread around the player, with stable segment ids so cars keep driving across a rebuild. `TrafficSpawnPolicy` hands out the car budget widest-street-first.
    - **Vehicles.** `TrafficVehicleSpec` is a catalogue of eight kinds — city car, hatchback, saloon, SUV, coupe, van, box truck and bus — each with real-world size, mass, acceleration and a weighted body colour (mostly whites, silvers and greys), jittered per car, with the big ones only offered on roads wide enough. `TrafficVehicleMesh` builds each from its silhouette as a single cached low-poly mesh (lofted body, glasshouse with window glass, wheels with rims and arches, mirrors, grille, plates, lamps) with five surfaces, so a car costs five draws; the paint reuses `CarPaint`'s clear coat. Tail lamps brighten when the car brakes, and headlamps follow day/night via `TrafficManager.set_night`.
    - **Driving.** A car is a kinematic bicycle, not a pushed box. `TrafficLane` shifts the road centreline into the right-hand lane, rounds its corners and joins it to the next road through a filleted turn; `TrafficRoute` resamples that into one smooth line with precomputed curvature. `TrafficDriving` holds the control laws: the Intelligent Driver Model for speed (free road, following a leader, stopping for an obstacle), pure-pursuit steering that is rate- and grip-limited, and a corner-speed cap so cars brake for bends and junction turns. Detailed cars write their own velocity and heading each physics step, so they track the lane to a few centimetres with no side-slip.
    - **Not hitting each other.** `TrafficJunctions` admits one compatible *stream* into a junction at a time, first come first served: cars wait at a line short of it until granted, hold it until they are clear, and don't enter a junction they can't leave (a "box junction" rule). `TrafficAvoidance` sweeps each car's footprint along its own path to find the first vehicle in its way — queueing round bends — and gives the player's traffic the full priority treatment (right-hand priority, roundabout priority, yielding to anything that can't stop). A car stuck for a long time is cleared once unseen.
    - **Never in view.** Cars are placed only where the camera can't see them: outside the frustum, behind a building (a ray test), or beyond `spawn_far_distance`, and never near the camera or another car or within a junction's reach. They are only recycled while unseen, so a car at a dead end waits there until nobody is looking. Unrouted cars are hidden and non-solid.
    - **Levels of detail.** In view a car is a full physics body the player can hit; out of view it is frozen and slid along its route by the same speed model. If something hits a detailed car hard enough to disagree with what it commanded, it gives up control and slides to a halt under physics, then either pulls back into its lane or stays a wreck that is cleared once unseen. Because a traffic car gives way when struck, the player's own speed need not drop in a single frame, so the car also reports the hit (`TrafficManager.player_impact`, converted to the speed the player lost by conservation of momentum) and the kudos tracker scores it as a crash.
    - **Tuning and tools.** `max_cars`, `active_radius`, `detail_distance`, `spawn_far_distance` etc. are exports on the `TrafficManager` node. All the logic above is pure and unit-tested (`tests/test_traffic_*.gd`). `tools/traffic_sim.gd` is a headless soak test that reports cross-track error, side-slip, car-on-car overlaps, pop-ins and stalls over a synthetic town; `tools/traffic_preview.gd` renders every vehicle kind; `tools/traffic_shots.gd` photographs live traffic in the real world.

13. **Post-Processing** (`scripts/post_processing.gd`) — Owns the screen-space effect stack on the `WorldEnvironment` and the camera's depth-of-field, layered on top of the sky and fog to give the scene an "AAA" finish: **glow/bloom**, **SSAO** (contact shadows), **SSIL** (indirect bounce light), **SSR** (screen-space reflections — glossy roads, car paint and glass reflect the world), an **ACES tonemap + colour grade** (exposure/contrast/saturation), and a **far depth-of-field** blur that softens distant geometry while the car and near road stay sharp. Every effect is an independent exported boolean so you can flip any of them at runtime to find where the frame rate falls off (SSR is the usual cliff). It follows the sky controller's `day_night_changed` signal, so bloom pushes harder and exposure lifts at night — emissive headlights, street lamps and lit windows blaze against the dark frame. Shares the `Environment` with the Sky Controller (which owns fog/ambient) without conflict. DOF in Godot 4 is a camera attribute, so it is applied to a `CameraAttributesPractical` on the player camera rather than the environment.

14. **Car Paint** (`scripts/car_paint.gd`) — Swaps the car model's flat imported materials for physically-based ones at startup, keyed by the model's surface *names* (`Paintjob`, `Glas`, `Chrome`, `Rear Lights`, `Tire`) so a re-export that reorders surfaces still resolves. The hero material is the body: a **metallic base coat under a clear-coat lacquer** (the two-layer highlight of real automotive paint) that reflects the sky/buildings under SSR. Glass is dark and near-mirror-smooth, chrome is a full mirror, the rear lights self-illuminate (so they bloom at night), and the tyres are matte rubber. `CarController` applies it via surface overrides, so the shared imported mesh is never mutated (traffic cars keep the stock look) and the body colour is exposed as `paint_color`.

15. **Building & Terrain Materials** (`scripts/building_material_factory.gd`, `scripts/shaders/`) — Procedural plaster, masonry, panels, roof tiles, membrane and metal, with metre-scaled façade/roof UVs and tangent-space relief. Missing building attributes get deterministic styles and neighborhood palettes from `BuildingStyleResolver`; explicit OSM tags take precedence. Buildings have batched windows, street-facing or tagged entrances, storefronts, roof edges and occasional chimneys. Shared walls suppress openings, window lights follow day/night, and nearby trim fades out with distance while shader windows remain. Terrain and green land cover (parks, grass, farmland) share a world-space meadow shader, and `GrassField` (`scripts/grass_field.gd`, `scripts/shaders/grass.gdshader`) grows GPU-instanced grass blades around the camera. A periodic top-down, unshaded render of the static map acts as the mask: blades only grow where the ground below looks green, so they stop at kerbs, paths, car parks and footprints, and they take their colour from it. `tools/grass_shots.gd` captures the verges and A/B-times the grass. Run `godot --path . -s tools/building_preview.gd` for day/night and near/far captures in `user://building-preview`.

16. **Weather / Wet Roads** (`scripts/weather_controller.gd`) — Owns a single dry↔wet state and tweens it in over a few seconds. It drives one **global shader uniform** (`wetness`, declared in `project.godot`'s `[shader_globals]`) that the asphalt and terrain shaders read — so every road and ground tile, including ones that stream in later, respond at once without the CPU touching individual materials. Wet asphalt darkens, collapses to a near-mirror (so the SSR reflects the sky and lights, like a Forza wet track) and smooths out its surface grain; grass gains a gentler damp sheen. Toggle it at runtime with **F5**.

17. **Street Lamp Lights** (`scripts/street_lamp_lights.gd`) — The street-lamp counterpart to the headlights. Each `highway=street_lamp` node is built by the Asset Placer as a dark pole with a glowing emissive bulb head and an `OmniLight3D` that pools warm light on the road below. A lamp's body can be refined by the OSM `support=*` subtag: `support=bent_mast` swaps the placeholder pole for the `street_lamp-bent_mast.blend` model, whose built-in mesh named `light` becomes the glowing head (its material is driven for the glow and the cast light is placed at that mesh's centre, so the bent arm is correctly lit out over the road). Unknown or absent `support` values fall back to the placeholder pole. Because lamps are placed per tile and stream in and out as the car drives, they can't be collected once like the car's headlights: each tile registers its lamp lights with this controller as it loads (and unregisters on unload). The controller drives every registered lamp from a single shared brightness, so a tile streaming in at night — or mid-fade — spawns already lit at exactly the right level. Like the headlights it exposes a single `set_on(bool)` intent and is wired to the sky controller's `day_night_changed` signal in `main.gd`, so the lamps **switch on automatically after dark and off by day**.

18. **Bridges & Elevated Roads** (`scripts/road_elevation.gd`, `bridge_profile.gd`, `bridge_structure.gd`) — Every `bridge=*` way gets a vertical plan instead of a flat lift. `RoadElevation` plans the elevated roads of a tile's road halo: which ways are bridges (ways joined end to end are planned as one run, so a viaduct split into several ways has one deck), how much clearance each needs by what it crosses (a road 5 m, a railway 5.5 m, a navigable waterway 3 m, otherwise ~1 m), and which ground-level roads ramp up to meet a raised bridge end as embankments. `BridgeProfile` solves the deck line: the lowest line anchored at both ends that never climbs steeper than 6 % and clears what it crosses, but never sags below the straight line between its ends, so a bridge between two high banks runs straight across instead of dipping to the river. Sidewalks and cycle tracks mapped as separate footways beside a raised road deck take the deck's height, even where they are split at stairs or crossings. Covered footbridges across a street (`bridge=covered` or `covered=yes`, like the Minneapolis skyways) hang one storey up with nothing to hit, so cars drive underneath. Other footbridges may climb as steeply as a flight of steps, so a short one still clears the street it crosses. Only a junction of streets holds a deck down to the ground; a footpath joining it does not. `BridgeStructure` builds the soffit, fascia, parapets, piers and convex colliders under a deck, never standing a pier in a street or on a railway below, and traffic drives on the same planned decks. Tunnels are not drawn and not driven. The design and its trade-offs are recorded in `docs/STREETS_ROADMAP.md`.

19. **Car Parks** (`scripts/handlers/parking_handler.gd`, `scripts/shaders/parking_lot.gdshader`) — A paved surface lot (`amenity=parking`, untagged or `surface=asphalt|paved|concrete|…`) is painted with parking stalls: worn asphalt with stall separators in pairs of rows and an aisle between pairs, laid out along the lot's longest edge so the rows line up with the lot. It keeps the ground layering of the other area fills (no depth writes, its own render priority) and turns dark and glossy in the rain. A `parking=multi-storey` car park mapped without a building of its own stands as a `building=parking` of its `building:levels` (4 when untagged), with walls, roof and collider; `parking=underground` is not drawn. Gravel and grass lots keep a plain fill.

### The Game Layer

On top of the world renderer sits a thin, testable "make it a game" layer:

20. **Kudos Scoring** (`scripts/kudos_tracker.gd`) — A running *style* score. It watches a per-frame telemetry snapshot (speed, slip angle, wheels-on-ground, uprightness, nearest obstacle) and rewards **drifts**, **airtime**, **near misses** (close passes to traffic or buildings) and clean high-speed cruising, while penalising **crashes**, **flips** and **spin-outs**. Cool moves build a **combo multiplier** (up to 5×) that decays if you stop; a mistake resets it. It is a pure `RefCounted` with no physics dependency, so the whole curve is unit-tested (`tests/test_kudos_tracker.gd`).

21. **Road Markings** (`scripts/road_material_factory.gd`, `road_lane_spec.gd`, `road_marking_spec.gd`) — Lane lines (centre / dashed dividers / edge) and transverse **crossings, stop and give-way bars** are **painted by the asphalt shader** from the ribbon UVs (so they stay glued to the road on curves), driven by `RoadLaneSpec` (from `lanes*` tags) and `RoadMarkingSpec` (from `highway=crossing|stop|give_way` nodes). Overlapping ribbons are layered by a Mapnik-style `render_priority` with depth-writes off, which is how the road z-fighting was finally fixed — a bigger road always paints over a smaller one at a junction. Where one way continues into another of a different width or pavement (a lane added or dropped, a kerb that stops) the wider ribbon **tapers** out of its neighbour along an S-curve instead of ending in a 90° step (`scripts/road_transition.gd`, planned per node by `RoadNetworkContext.links`): the new lane opens on the side `lanes:forward` / `lanes:backward` put it on (mirrored for left-hand traffic), the shader slides the lane lines through the flare, and a pavement ramps down to nothing.

22. **Building Collision** (`scripts/osm_building_builder.gd`) — Every building ≥ 1m tall gets a sibling `StaticBody3D` whose collider is the footprint extruded into a **`ConvexPolygonShape3D`** — cheap, and (unlike a trimesh) with **no per-tile cook cost**, so hundreds of buildings per tile stream without a hitch. So you crash into walls, and close passes count as near misses. Open `building=roof` canopies get a small box collider on each support post. Toggle with `enable_collision`.

23. **Camera Feel & Impact FX** (`scripts/camera_shake.gd`, `impact_particles.gd`) — The follow camera **widens its FOV with speed** and gets a **trauma-based shake** on crashes and hard landings (trauma², coherent noise, linear decay — the classic GDC recipe, kept as a pure unit-tested helper). A crash also throws a one-shot **spark/debris burst** (`ImpactParticles`, sized by severity), and the tyres **screech** and impacts **thump** via `CarAudioTriggers` (a pure logic helper that decides *when* to squeal and *how loud* to hit, with a cooldown so a multi-frame crash thumps once).

24. **Front End & Loading Screen** (`scripts/title_screen.gd`, `loading_screen.gd`, `scene_flow.gd`) — The game boots into a title screen (`scenes/title_screen.tscn`). Starting a drive hands over to a loading screen that shows **real progress**: it loads `main.tscn` on a background thread, then the world builds the tiles around the spawn **a frame budget at a time** (`OSMTileManager.spawn_tiles_around` + `load_tile_now`) and reports each step through `main.gd`'s `loading_progress` signal, then renders some warm-up frames behind the overlay so first-frame shader compilation hitches happen there rather than in the first seconds of driving. On `world_ready` the overlay fades and the world becomes the current scene. The car starts **in the right-hand lane of the nearest proper street** (`TrafficManager.spawn_pose_near`) rather than wherever the map's centre falls, which used to be a rooftop. `main.tscn` still runs on its own (F6), just without the overlay. The pause menu's **Main menu** button returns to the title. Besides the three modes the title menu offers **CHOOSE CAR**, **MAP** and **OPTIONS**, the same settings as the pause menu (see *Units & Options*).

25. **Recovery** (`scripts/recovery_tracker.gd`) — While the car drives cleanly it drops breadcrumbs; **R** puts it back, upright and stopped, on the newest one at least two seconds old, so it lands before the line that led into the crash.

26. **Kudos Attack** (`scripts/run_session.gd`, `run_controller.gd`, `run_hud.gd`, `results_screen.gd`, `profile_store.gd`) — A three-minute score run picked from the title screen. The car is held at the line through a "3, 2, 1, GO!" countdown, the clock runs at the top of the screen (red for the last ten seconds), and when it runs out the world pauses behind a results card: score, personal best, distance, top speed, drifts, near misses, mistakes and the best single move. **Run it back** restarts from the same line without reloading; **Keep driving** drops the clock and carries on in free drive. Bests, run counts and lifetime distance are saved to `user://profile.cfg`, bests and run counts per map (see *Highscores & Replays*). The run logic (`RunSession`) and the save file (`ProfileStore`) are pure and unit-tested; `RunController` is the glue that `main.gd` adds for timed modes. The car is held at the line with `CarController.input_locked` (controls ignored, brakes on) and **not** with `freeze`: a `VehicleBody3D` frozen while its wheels touch the ground reports NaN wheel rpm, which on release turns the whole body NaN.

27. **Street Names** (`scripts/street_banner.gd`, `street_name_tracker.gd`) — Turning onto a street slides its OSM `name` (or `ref` route number) in under the HUD title, with the road class above it ("SECONDARY ROAD / N57"). The road under the car comes from the traffic road graph (`TrafficRoadNetwork.road_under`), which picks the road **aligned with the car's heading**, so waiting at a junction doesn't announce the cross street. `StreetNameTracker` only announces a street after the car has stayed on it briefly and ignores unnamed links, so clipping a corner or crossing a slip road doesn't flash names.

28. **Checkpoint Sprint** (`scripts/sprint_route.gd`, `checkpoint_tracker.gd`, `checkpoint_markers.gd`) — A point-to-point race through the real streets. `SprintRoute.plan` runs a Dijkstra search over the traffic road graph from the car's spawn lane (one-way streets only forwards, no U-turn down the starting road) and, of the junctions 700–1300 m away by road, picks the one farthest away **in a straight line**, so the course crosses town instead of circling the block. Gates are placed every 150 m with the finish last. Planning is deterministic, so a map always yields the same course and best times are saved **per course and map** (`ProfileStore.best_time`, keyed by `SprintRoute.id` and the map). Gates must be taken in order (`CheckpointTracker` checks the car's path between samples, so a fast pass can't skip one, but a recovery teleport doesn't count). The next gate is a tall beam of light with a ring on the road (the one after it faint, the finish white), the minimap draws the course with a rim arrow when the next gate is off the map, the clock shows split times, and turn-by-turn directions name the streets to take (see *Navigation*).

29. **Building Fader** (`scripts/building_fader.gd`, `scripts/shaders/building_cutaway.gdshader`) — A building that stands between the active camera and the car is swapped for a faint blue shell: its footprint is traced at street level so you can still see what you would hit, and a hole is cleared around the car. It covers all three cameras, including the orthogonal ones, which look along parallel rays through the car rather than from the camera's position. `OSMBuildingBuilder` puts every building in the `osm_buildings` group, so streamed tiles need no hook. A scan every 0.1 s tests the cached bounds first and the mesh triangles only for the few that pass; 3000 loaded buildings cost about 2 ms per scan.

    **Forest Fader** (`scripts/forest_fader.gd`, `scripts/shaders/tree_fade.gdshaderinc`) — The same idea for forest trees, done in the shaders because a tile's trees are one `MultiMesh`. Each frame `ForestFader` publishes the camera-to-car sight line as the global uniforms `sight_eye` and `sight_target`, and `tree_impostor` and `tree_near` dither away every tree whose crown stands on it (`tree_hidden`), vertex-side and per tree. Trees level with the car or behind it stay, so the road keeps its walls of forest. There is no scan or registration, so the cost does not grow with the forest.

30. **Navigation** (`scripts/navigation.gd`) — Turn-by-turn directions along a planned route. In free drive, **N** plans a destination 0.9–2 km across town from where the car is heading (`main.plan_destination`, reusing `SprintRoute.plan`); the minimap draws the route with the destination marked, and a line at the top of the screen counts down to the next turn ("In 200 m, turn right onto Bahnhofstraße"), then "You have arrived". Pressing N again plans a new destination; ignoring it is fine. Checkpoint Sprint shows the same directions along its course. Turns are read from the route's geometry 20 m behind and ahead of each point and announced only at the sharpest point of a bend, so a curve made of many short segments is one turn and two corners a block apart stay two; `SprintRoute.road_names` carries the street of every route point so a turn can name the street it turns onto. Distances follow the player's units.

31. **Units & Options** (`scripts/units.gd`, `scripts/game_options.gd`, `scripts/options_panel.gd`, `scripts/pause_menu.gd`) — The settings of the pause menu (sound, background music, day/night, wet roads, motion blur, grass detail, driving assists, units and the developer tools) can also be set from the title screen's **OPTIONS** panel. Both read and write the same values (`GameOptions`, with the display units, in `user://settings.json`; driving assists stay with the car choice in `user://vehicle_selection.json`) and a drive starts from them, so what is set in either place is kept for the next drive. **Sound** switches off all audio (engine, tyres, impacts and music) by muting the master bus; it is applied when the title screen and a drive start. **Background music** switches off both the menu music and the music of the drive. The pause menu's **US units (mph)** toggle switches the display units between metric (km/h, km, m — the default) and US (mph, mi, ft). Only what the player reads changes — the speedometer, the results cards, the directions and the minimap's scale bar (100 m or 500 ft); physics and every stored value stay metric. The choice is kept in `user://settings.json`.

32. **Car Selector & Vehicle Specs** (`scripts/car_selector.gd`, `vehicle_catalog.gd`, `vehicle_spec.gd`, `data/vehicles/`) — **CHOOSE CAR** lists the cars of `data/vehicles/catalog.json` with a spec-sheet summary and a 3D preview that can be orbited (drag) and zoomed (wheel). A catalog entry names the car's model, how it is scaled and placed, where its wheels sit and an optional spec file; `VehicleSpec` maps a spec's real-world data (curb weight, power, top speed, gear ratios, brakes, steering, grip, driver aids, paint) onto the arcade tune, leaving everything it doesn't define at the stock value. A **Driving aids** switch picks whether to drive with traction control, ABS and stability control (on by default; the cars' real counterparts had none), which the pause menu can still flip for a drive. The choice is kept in `user://vehicle_selection.json`; only the main scene's car follows it (`use_selected_vehicle`), so test rigs keep the car they build. Choose the stock car, the Japanese Sports Car or the American Muscle Car; see *Adding a Car*.

33. **Map Chooser & Locations** (`scripts/location_store.gd`, `tools/import_location.py`, `locations/`) — **MAP** lists the sample map (`data/map.osm`) and every folder under `locations/` with a `map.osm` or a baked `tiles/` cache, as written by `tools/import_location.py` (see *Getting Map Data → C*). The choice is kept in `user://location_selection.json` and falls back to the sample map when the location is gone. An imported location replaces the sample map entirely, including its terrain, so the sample's baked tile cache is not used for it.

34. **Highscores & Replays** (`scripts/replay/`, `scripts/run_session.gd`, `scripts/profile_store.gd`) — Records are kept **per map and per mode**: the Kudos Attack score and the Checkpoint Sprint time of each map are separate (`RunSession.record_key(mode, course, location)`, e.g. `kudos_attack@<map>`), and the title screen shows the ones of the chosen map under each mode. The sample map keeps the keys records had before maps were told apart, and a sprint time saved under a course's old key moves to the map's key the next time that course is driven. Every timed run is **recorded** from GO to the end and can be watched again from the results card: **Watch replay** plays the run just driven, and **Watch best run** (shown when this run was not the best) the saved best one. The best run of each record is kept in `user://replays/` (`ReplayStore`), a new best replacing the old.
    - **What is recorded.** `ReplayRecorder` samples 30 times a second of game time: the car's pose, each wheel hub's pose relative to the body and the steering angle, and **the traffic around it** (every drawn car within 250 m: its pool slot, its look, pose and brake lights). Traffic is recorded as what was drawn, not as how it drives, so playing it back simulates nothing. `ReplayData` packs the samples into one byte buffer (about 18 bytes per car per sample) and compresses it with zstd on saving: a 100 s sprint through busy traffic (about 48 cars in range on average) was 2.9 MB raw and 1.6 MB saved, and sampling it costs about 0.4 ms per sample with all 55 cars. Cars outside 250 m are left out, which keeps the 16-bit relative coordinates exact to a centimetre.
    - **Playback.** `ReplayPlayer` blends between samples every rendered frame (so it is smooth at any frame rate) and holds the real car as a puppet: `CarController.begin_replay()` makes its body inert (no gravity, no collision, **not** frozen: see *Kudos Attack* for why) and `show_replay_pose()` puts it, its wheels and its steering wheel where the recording says, so the chase camera, the instruments, the headlights and the engine note work as in a drive and **T** cycles the cameras. The recorded traffic is drawn by `ReplayTrafficView` with the same bodies, paint and brake lights as live traffic, while the live traffic is taken out of the game (`TrafficManager.set_suspended`). **Space** pauses, **← / →** seek 5 s, **1 / 2 / 3** pick 0.5× / 1× / 2×, **Esc** goes back to the results; the bar has the same controls with a scrubber.

### Dynamic Loading

The tile manager tracks which tile the camera is in. When the camera crosses into a new tile, it:
- Loads all tiles within `load_radius` (default: 2 tiles in each direction),
  the ones ahead of the camera first
- Unloads tiles beyond `unload_radius` (default: 3 tiles)
- Each tile gets a ground plane, roads, buildings, assets, and relation geometry

### Coordinate System

- OSM lat/lon is projected to local meters using the dataset center as origin
- X = East, Z = South (negated latitude), Y = Up
- 1 unit = 1 meter
- Y (elevation) is 0 unless a DEM heightmap is baked (see *Terrain Elevation* below)

## Setup

### Getting Map Data

There are two ways to supply map data, and the game auto-detects which is present:

**A) Single `.osm` file (simplest, small areas)**

1. Go to [openstreetmap.org/export](https://www.openstreetmap.org/export)
2. Select your area of interest (keep it reasonable — a few km² works well)
3. Click "Export" to download a `.osm` file
4. Place the file at `data/map.osm`

Alternatively, use [JOSM](https://josm.openstreetmap.de/) for larger exports, or the OpenStreetMap API:
```
https://api.openstreetmap.org/api/0.6/map?bbox=8.46,49.48,8.48,49.49
```

The whole file is parsed into memory at startup, so this works well up to ~10 km².

**B) Streaming tile cache from a whole country (large areas)**

For anything bigger than a single `.osm` can hold in RAM, download a country
from [Geofabrik](https://download.geofabrik.de/) and bake it into a streaming
tile cache with `tools/bake_osm_tiles.py`. The game then streams small,
self-contained per-tile files from `data/tiles/` as you drive, instead of
loading everything up front.

The bake clips the country to your bounding box using the **`osmium`
command-line tool** (fast C++ — a whole-country `.pbf` clips in seconds rather
than minutes), so install it first:

```bash
brew install osmium-tool      # macOS
apt install osmium-tool       # Debian/Ubuntu
```

Then:

```bash
# See the resolved Geofabrik URL for a country (no download):
uv run tools/bake_osm_tiles.py --country europe/germany --list

# Download the country and bake the bounding box you want to drive
# (min_lon min_lat max_lon max_lat):
uv run tools/bake_osm_tiles.py \
    --country europe/germany \
    --bounds 7.5900 50.3400 7.6400 50.3700

# Or reuse a .pbf you already downloaded:
uv run tools/bake_osm_tiles.py --pbf germany-latest.osm.pbf \
    --bounds 7.5900 50.3400 7.6400 50.3700
```

This writes `data/tiles/manifest.json` plus one `<x>_<z>.osm` per tile. When that
manifest is present the game **streams from the cache** and ignores `data/map.osm`;
delete `data/tiles/` to go back to the single-file path. The tile size, center,
and projection are recorded in the manifest and adopted verbatim by the game, so
the baker and the renderer can't disagree about where a feature lands.

> Note: DEM terrain is still baked map-wide with `tools/bake_dem.py` (a single
> heightmap over the whole cache). Per-tile DEM is a future enhancement.

**C) Import a location with one command (map, terrain and checks)**

To select the area on a map instead of typing coordinates, run
`uv run tools/pick_location.py`. It opens a page in the browser where you
shift-drag the area (or paste the `openstreetmap.org/export` link or its
`minlon,minlat,maxlon,maxlat` box), name it and press **Import**. It runs the
importer described below and shows its progress; Overpass areas above 25 km²
are refused. Already imported locations are outlined on the map. Its **Source**
menu also offers the region files you have downloaded, see *Cutting an area out
of a region* below.

`tools/import_location.py` does the whole job for a place you want to drive:
it fetches the OSM extract from the Overpass API (the same data as the export
page, trying a few public mirrors as the main instance often rejects requests
when busy), downloads the
Copernicus GLO-30 tiles the area needs, bakes and median-smooths the DEM, and
checks the result with `tools/validate_map.py`:

```sh
uv run tools/import_location.py koblenz --bbox 7.56 50.34 7.62 50.37
uv run tools/import_location.py duluth --center 46.7867 -92.1005 --radius-km 2
```

It writes `locations/<name>/` with `map.osm`, `map.dem.png`, `map.dem.json` and
a `location.json` summary (bounds, sources, smoothing, validation result). The
title screen's **MAP** menu lists every such folder, so several places can be
kept side by side; `--activate` additionally copies the files over `data/map.*`.
`--smooth` / `--smooth-passes` tune the DEM smoothing (default 9 px × 2) and
`--skip-validate` skips the checks. Downloads are cached in `locations/.cache/`
(a Copernicus tile is ~40 MB), so re-runs are fast and work offline. Imported
locations are not committed (`locations/` is gitignored apart from its README);
their data stays under the ODbL ("© OpenStreetMap contributors") and the
Copernicus DEM's attribution terms.

**Cutting an area out of a region**

A whole region such as Rheinland-Pfalz (~20,000 km²) is far more than the game
can hold, but you can download the region file once and cut any area out of it:
offline, without Overpass's rate limits, and up to 100 km² instead of ~25.
This needs the `osmium` command line tool (`brew install osmium-tool`).

```sh
uv run tools/import_location.py --region europe/germany/rheinland-pfalz --download-only
uv run tools/import_location.py eifel --region europe/germany/rheinland-pfalz \
    --bbox 6.85 50.33 7.05 50.42
```

`--region` takes a path from [download.geofabrik.de](https://download.geofabrik.de/)
or the link of its `.osm.pbf` (`…/europe/germany/rheinland-pfalz-latest.osm.pbf`);
the file is kept in `locations/.cache/regions/` and `--refresh` fetches it again.
`--pbf FILE` cuts from a file you already have. In the picker, type or pick the
region next to **Download**, then choose it as the **Source** and mark the area.

Up to 10 km² the area becomes a `map.osm` as before. Above that it is baked into
a streaming tile cache, `locations/<name>/tiles/` (`--tiles` forces it), which the
game streams as you drive like the country-scale cache of B. Its terrain is the
location's own `map.dem.*`, baked at one pixel per ~10 m. Expect about a minute
and 2–4 GB of memory per 30 km² of dense city (far less in the country), and
~15 MB of tiles per km². A tile location is not validated, as
`tools/validate_map.py` reads a single `map.osm`.

### Terrain Elevation (optional)

By default the world is flat (Y = 0). To render real terrain, bake a Digital
Elevation Model (DEM) into a heightmap with `tools/bake_dem.py`. The game loads
it at startup, lifts OSM nodes onto the terrain, and replaces the flat ground
with a displaced mesh (with a matching collider, so the car drives on the
relief). No DEM = flat world, so this step is entirely optional.

**Choosing a source:**

| | Copernicus GLO-30 (recommended) | NASA SRTM |
|---|---|---|
| Resolution | 30 m, global, void-filled | 30 m (US) / 90 m (global, 60°N–56°S) |
| Access | AWS Open Data, no auth | NASA Earthdata login or mirrors |
| License | Free / permissive | Public domain |

**Workflow:**

1. Ask the baker which Copernicus tiles your map needs. It reads the bounds from
   `data/map.osm` and prints the exact S3 URIs plus ready-to-run download and
   bake commands (a bbox may span several 1°×1° tiles):
   ```sh
   uv run tools/bake_dem.py --list-tiles
   ```

2. Download the listed tile(s). Copernicus needs no credentials — copy the
   `aws s3 cp` line(s) printed by step 1, e.g.:
   ```sh
   aws s3 cp --no-sign-request \
     s3://copernicus-dem-30m/Copernicus_DSM_COG_10_N50_00_E007_00_DEM/Copernicus_DSM_COG_10_N50_00_E007_00_DEM.tif \
     Copernicus_DSM_COG_10_N50_00_E007_00_DEM.tif
   ```

3. Bake it with [uv](https://docs.astral.sh/uv/) (bounds are auto-detected from
   `data/map.osm`). The script declares its dependencies inline (PEP 723), so
   `uv run` installs them automatically on first use — no venv or `pip install`:
   ```sh
   uv run tools/bake_dem.py --dem Copernicus_DSM_COG_10_N50_00_E007_00_DEM.tif --source "Copernicus GLO-30"
   ```
   Pass `--dem` multiple times to mosaic several tiles. This writes
   `data/map.dem.png` (16-bit heightmap) and `data/map.dem.json` (geographic +
   elevation metadata the game uses to decode it).

   Copernicus GLO-30 is a *surface* model: buildings, trees and bridge decks
   show up as bumps in the terrain the roads are draped on. `--smooth PX` runs a
   median filter of that window (in output pixels; 5 px is ~31 m at the default
   width of 512) over the heightmap, which removes those spikes while keeping
   real terrain edges such as river bluffs; `--smooth-passes N` repeats it.
   Smoothing is off by default so re-baking a map keeps its terrain.

4. Run the game — terrain appears automatically. Delete the two `data/map.dem.*`
   files to go back to flat.

Tune `terrain_subdivisions` on the tile manager (default 32) to trade vertex
count for slope smoothness.

### Validating a Map

`tools/validate_map.py` checks every road of an `.osm` file against its baked
heightmap, sampling it exactly as the game does, and lists what will look wrong
in the game with links to the spots on openstreetmap.org:

```sh
uv run tools/validate_map.py                      # data/map.osm + data/map.dem.*
uv run tools/validate_map.py --osm locations/koblenz/map.osm \
    --dem locations/koblenz/map.dem.png --meta locations/koblenz/map.dem.json
```

It reports missing nodes, nodes outside the DEM, steep grades, terrain bulging
above a road ("cut-through") or dropping below it ("floating"), cross-slope,
duplicate nodes and long segments, and for the bridges: bridge ends that meet
no road (`bridge-gap`), untagged roads between two bridge ends over low ground
(`missing-bridge`) and `layer` ≥ 1 roads without `bridge=*` (`elevated-unbridged`).
It exits non-zero when it finds an error-level issue.

### Running

1. Open this project in Godot 4.8
2. Ensure `data/map.osm` exists with your desired map data, or import a
   location and pick it from the title screen's **MAP** menu
3. Press F5 in the editor to run (starts at the title screen; F6 on
   `scenes/main.tscn` drops straight into the world)

### Exporting

The presets in `export_presets.cfg` build the game into `dist/`:

```sh
godot --headless --path . --export-release "Web" dist/index.html
```

Exporting needs the export templates of exactly your Godot version (Editor →
Manage Export Templates → Download and Install).

Godot only packs the files it imports as resources. Data the game reads with
`FileAccess` — the `.osm` maps and the `.json` metadata, car catalog and vehicle
specs — is left out silently unless the preset's **include filter** names it.
The presets include `data/map.*`, `data/vehicles/*` and `locations/*` (but not
the download cache `locations/.cache/*`); add any new data folder there too.

### Controls

- **W / S** — Accelerate / Brake
- **A / D** — Steer left / right
- **Space** — Handbrake
- **R** — Recover: put the car back on the road, upright, where it was last
  driving cleanly (about two seconds before things went wrong)
- **T** — Cycle the camera: chase → isometric → top-down → chase
- **N** — Free drive: plan a new destination with turn-by-turn directions
- **M** — Hold to expand the minimap to fullscreen
- **P** — Save a screenshot
- **Escape** — Pause / resume (frees the mouse for the menu)
- **F3** — Toggle the frame tracer (prints slow main-thread spans)
- **F4** — Dump the frame-tracer timing summary
- **F5** — Toggle wet-road weather (rain rolls in/out over a few seconds)

### Measuring performance

`tools/perf_bench.gd` drives the real world scene along a planned route through
the street graph (so tiles stream as they would in play, and the car never stalls
on a wall) and reports frame time, draw calls and triangles. It needs a window:

```bash
godot --path . --disable-vsync -s tools/perf_bench.gd
BENCH_SPEED=0 BENCH_OFF=ssr,ssao,ssil godot --path . -s tools/perf_bench.gd   # parked, effects off
OSMRACER_TRACE=1 OSMRACER_TRACE_MS=10 godot --path . -s tools/perf_bench.gd    # name slow main-thread spans
```

`BENCH_OFF` takes `ssr,ssao,ssil,glow,dof,msaa,shadows,fog,minimap,traffic,world,all_pp`;
`BENCH_SPEED` is the car's speed in m/s, `BENCH_SECONDS` the length of the run,
`BENCH_CENSUS=1` lists triangles per mesh kind.

### Scripted test drives

`tools/autopilot.gd` drives the car along a route through the player's own input
actions, so a scripted drive gets exactly the physics, assists and steering a
human gets. It steers by pure pursuit at the route point 12 m ahead, holds
`cruise_speed` on straights and slows to `bend_speed` for bends, and hands the car
back as soon as a human presses a key or button. From a tool script that has
the main scene running, e.g. to drive a planned course:

```gdscript
var route := SprintRoute.plan(main.traffic_manager.road_network(),
		main.car.global_position, main.car.global_transform.basis.z)
var pilot := preload("res://tools/autopilot.gd").new()
pilot.car = main.car
pilot.points = route.points
main.add_child(pilot)
var reached_end: bool = await pilot.finished
```

**T** cycles three camera modes, which differ in more than framing:

| Mode | Projection | Framing |
| --- | --- | --- |
| **Chase** | Perspective, 70° FOV | Trails the car through turns, with a slight overshoot before settling behind it after a sharp turn. Gets the speed FOV-kick and the crash shake. |
| **Isometric** | Orthogonal, 80 m slice | True-isometric 35.264° three-quarter view, **world-aligned** — north stays up and the car turns beneath a map that never moves. |
| **Top-down** | Orthogonal, 120 m slice | Straight down at 90°, **locked to the car's heading** so the nose always points up the screen and the world sweeps around it. Wider than the isometric view because a straight-down camera loses the horizon and needs the extra frame to see the road ahead. |

Both overhead modes are the same script (`scripts/top_down_camera.gd`) with
different exported angles; the only behavioural switch between them is
`follow_heading`. That flag is a real trade rather than a preference: following
the heading keeps the road ahead pointing up so steering maps directly to
left/right, at the cost of counter-rotating the whole world. Leaving it off keeps
streets and buildings still, at the cost of re-orienting mentally at every corner.
Straight down is the one angle Godot's `look_at()` cannot express — the view
direction is parallel to the up vector it needs — so the orientation is built
from the angles directly, which also stops the follow smoothing from rolling the
view as the camera catches up to the car.

The pause menu has a **Day / Night** toggle that crossfades the sky, sun, clouds,
fog and shadows between the two presets. The car's **headlights and the street
lamps turn on and off automatically** with the time of day — no manual control
needed. The post-processing grade (bloom/exposure) also shifts with the time of
day so the world reads correctly from noon to midnight.

## Testing

Unit tests live in `tests/` and run on [gdUnit4](https://github.com/MikeSchulze/gdUnit4)
(vendored in `addons/gdUnit4/`). Each suite extends `GdUnitTestSuite`; the
command-line runner exits with a non-zero code on failure, making it CI-friendly.

Run the whole suite (set `GODOT` if `godot` isn't on your `PATH`):

```sh
tests/run_tests.sh
```

That wraps the gdUnit4 command-line runner:

```sh
godot --headless --path . \
  -s addons/gdUnit4/bin/GdUnitCmdTool.gd \
  --ignoreHeadlessMode \
  -a tests
```

Pass a single file to `-a` (e.g. `-a tests/test_polygon_utils.gd`) to run one
suite. gdUnit4 writes XML/HTML results under `reports/` (gitignored).

The Python tools have pytest suites next to them, run with uv like the tools:

```sh
uv run tools/test_bake_osm_tiles.py
uv run tools/test_validate_map.py
uv run tools/test_pick_location.py
uv run tools/test_import_location.py
```

`test_polygon_utils.gd` pins the winding-order logic in `PolygonUtils` — the
CW/CCW normalization OSM data depends on — so refactors can't silently invert
faces or break orientation handling.

The visual systems are covered too, focused on the pure logic rather than pixels:
`test_post_processing.gd` (effect toggles, day/night grade, DOF applied to the
camera attributes), `test_car_paint.gd` (material-by-surface-name resolution and
the clear-coat body), `test_building_material_factory.gd` (OSM material → shader
"surface kind" mapping and mesh routing) and `test_weather_controller.gd` (dry/wet
state and the tweened `wetness` level).

> **Note:** adding a new `class_name` script requires Godot to register it in its
> global class cache before the headless test runner can see it. If a fresh suite
> reports *"Identifier not declared"* on first run, open the project in the editor
> once (or run `godot --editor --headless --path . --quit-after 300`) to refresh
> the cache, then re-run the tests.

## Customization

### Adding New Placeholder Assets

Edit `ASSET_DEFS` in `scripts/osm_asset_placer.gd`. Each entry maps an OSM tag key + value to a placeholder definition:

```gdscript
"highway": {
    "traffic_signals": {
        "color": Color(0.1, 0.7, 0.1),
        "size": Vector3(0.3, 3.0, 0.3),
        "y_offset": 1.5,
        "label": "Traffic Light"
    },
}
```

Use `"*"` as the value to match any value for a given tag key.

### Local car model overrides

To replace a car on your machine, create `scenes/models/overrides/` and
copy in a `.glb` named after the car's **id** in `data/vehicles/catalog.json`:

| Car | Local file |
|---|---|
| Japanese Sports Car | `scenes/models/overrides/japanese_sports_car.glb` |
| American Muscle Car | `scenes/models/overrides/american_muscle_car.glb` |
| OSM Racer (stock) | `scenes/models/overrides/stock.glb` |

Let the Godot editor finish importing the file (or run
`godot --headless --path . --import`), then start the game. **CHOOSE CAR**
and the driving scene both prefer the local model. Your selection stays
the same, along with the catalog's spec, scale, offset and paint settings.
Remove the GLB and restart to restore the bundled model. An override that
fails to load or lacks any of the four wheel nodes also falls back to the
bundled model.

Use the model orientation and wheel names below, with the wheels as direct
children of the scene root. For overrides the game uses the hub positions
to set track width and wheelbase, accepts either left/right naming convention
and keeps the catalog's suspension mount heights.

Git ignores the entire override folder, including imported textures. The
Web, Linux and Windows export presets exclude it so local models stay out
of releases.

### Adding a Car

A car is a model, an optional spec file and an entry in
`data/vehicles/catalog.json`; no code:

```json
{
  "id": "my_coupe",
  "display_name": "My Coupe",
  "model": "res://scenes/models/my_coupe.glb",
  "model_scale": 1.0,
  "model_offset": [0.0, 0.0, 0.0],
  "wheel_positions": { "front": [0.8, 0.34, 1.25], "rear": [0.8, 0.34, -1.2] },
  "spec": "res://data/vehicles/my_coupe.json",
  "paint": false
}
```

- **Model.** Nose towards +Z, ground at y = 0 after `model_scale` /
  `model_offset`, and four wheel nodes with their origins at the hub:
  `Wheel_Front_Left`, `Wheel_Front_Right`, `Wheel_Rear_Left`, `Wheel_Rear_Right`.
  Mind the naming: as in the stock `car.blend`, `Wheel_*_Right` is the wheel on
  the **+X** side, which is the car's left (the physics `FrontLeftWheel`). A
  model without all four wheel nodes is not swapped in.
- **Cockpit steering.** An optional direct child `SteeringWheel` turns with
  the steering rack. Place its origin at the hub with its local −Z axis
  pointing along the column toward the driver. Keep the stalks and column
  on the dashboard mesh.
- **Headlights.** Optionally group the two front lenses in one direct child
  mesh named `Headlamps` with a single material. The beams follow its height
  and front edge, and the lenses glow at night.
- **`wheel_positions`** are the suspension mounts on the +X side; the other
  side is mirrored. Allow for suspension extension when choosing the height.
  On the two coupes the mounts sit 0.065 m above the model's hubs.
- **`paint`** repaints the model with `CarPaint` (it needs the stock surface
  names); leave it off to keep the model's own materials.
- **Spec file** (optional, every entry optional): `chassis.curb_weight_lb`,
  `engine.power_hp`, `drivetrain.gear_ratios` (1st gear first),
  `tuning.top_speed_mph`, `tuning.brake_force`, `tuning.max_steer_angle`,
  `tuning.steering_rate`, `tuning.steering_return_rate`, `tuning.wheel_grip`,
  `tuning.handbrake_rear_friction`, `tuning.driver_aids` (false switches TC, ABS
  and stability control off; for the player's car the selector's **Driving
  aids** switch decides instead) and `tuning.paint_color` (`"#rrggbb"`). Further
  fields such as `engine.code`, `drivetrain.gearbox` or `chassis.tires_base`
  only feed the selector's spec sheet.

Only add models whose license allows redistributing them with this project (see
*License*); CC0 or self-made models are the safe choice.

### Tile Settings

In the scene inspector or in `osm_tile_manager.gd`:
- `tile_size` — Size of each tile in meters (default: 200)
- `load_radius` — How many tiles to keep loaded around camera (default: 2)
- `unload_radius` — Distance at which tiles are freed (default: 3)
- `HEADING_PRIORITY` (constant) — How strongly tiles ahead of the camera are
  requested first (default 0.5; 0 = strictly nearest first)

### Sky & Day/Night

The look of each time of day lives in the `DAY` and `NIGHT` constant
dictionaries in `scripts/sky_controller.gd` — sky gradient colours, sun/moon
angle and brightness, cloud tint and coverage, fog, and ambient light. Tune a
field there and both the sky shader and the scene lighting follow it.

Cloud shape and motion are driven by the `sky.gdshader` uniforms (set on the
`ShaderMaterial` in `main.tscn`): `cloud_scale`, `cloud_softness` and
`cloud_wind` control puff size, edge sharpness and drift speed.

The scene starts in daytime; flip `start_in_day` on the `SkyController` node to
start at night.

The car's headlights live under `Car/Headlights` in `main.tscn` (two
`SpotLight3D` beams + two emissive lamp boxes). Tune `beam_energy` and
`lamp_glow_energy` on the `Headlights` node for brightness, or adjust each
`SpotLight3D`'s `spot_range` / `spot_angle` for beam reach and spread. They are
driven entirely by the day/night state — no manual toggle.

Street lamps (`highway=street_lamp` nodes) light up the same way, driven by the
`StreetLampLights` node in `main.tscn`. Their look is tuned by the
`_LAMP_LIGHT_*` / `_LAMP_GLOW_*` constants in `scripts/osm_asset_placer.gd`
(bulb colour, cast energy, range and bulb glow) and the `FADE_TIME` in
`scripts/street_lamp_lights.gd` (how quickly a street eases on at dusk). The
point lights cast no shadows by design — a dense network of shadow-casting lamps
would be costly and adds little at night.

To give a lamp style its own model, add a `support` variant to the `street_lamp`
entry in `ASSET_DEFS`. Each variant maps an OSM `support=*` value to a partial
def that overrides only the fields it names (typically just a `scene`) and
inherits the rest — so it stays a light-emitting lamp without repeating
`light`/`label`. The model needs a mesh named `light`: its material is driven as
the glowing bulb and the cast light is placed at that mesh's centre, so the head
is positioned by the model, not hard-coded. `support=bent_mast` →
`street_lamp-bent_mast.blend` ships as the first example; unknown or missing
`support` values fall back to the placeholder pole.

### Visuals & Post-Processing

The screen-space effect stack is on the **`PostProcessing`** node in `main.tscn`.
Each effect is an independent exported boolean, so you can flip any of them in the
inspector (or from code) to isolate its cost — handy for finding the frame-rate
cliff, which is almost always **SSR**:

- `glow_enabled`, `ssao_enabled`, `ssil_enabled`, `ssr_enabled` — the screen-space
  effects (cheapest to most expensive, roughly glow → SSAO → SSIL → SSR).
- `adjustments_enabled` — the ACES tonemap + colour grade (nearly free).
- `dof_enabled` — far depth-of-field blur.
- `enabled` — master switch; off restores the plain environment as an A/B baseline.

The day and night values (bloom strength, exposure, DOF distances) live in the
`DAY` / `NIGHT` constant dictionaries in `scripts/post_processing.gd` and crossfade
with the sky.

**Car paint** — recolour the body with the `paint_color` export on the `Car`
node, or set `apply_car_paint = false` to keep the model's stock materials. Finish
constants (metallic/clear-coat/glass/chrome) live in `scripts/car_paint.gd`.

**Building & terrain surfaces** — the look of each material family is tuned by the
shader uniform defaults in `scripts/shaders/building_wall.gdshader` (brick course
height, panel size, joint depth, grain), `roof.gdshader` (tile/seam spacing) and
`terrain.gdshader` (grass tints, patch/grain scale). Which family a surface uses is
decided from the OSM `building:material` / `roof:material` tags by the tables in
`scripts/building_material_factory.gd`.

**Wet roads** — the `WeatherController` node drives a global `wetness` uniform
(0 = dry, 1 = soaked). Toggle it in-game with **F5**, or set `start_wet = true` on
the node to begin wet. `WET_LEVEL` and `TRANSITION_TIME` in
`scripts/weather_controller.gd` control how wet it gets and how fast the rain rolls
in; the per-surface response (darkening, gloss, puddle pooling) lives in the
`wetness` blocks of `asphalt.gdshader` and `terrain.gdshader`.

### Scaling Up

The single `data/map.osm` path is parsed whole into RAM, so it works well up to
~10 km². For anything larger — up to a whole country — use the **streaming tile
cache** (see *Getting Map Data → B*): `tools/bake_osm_tiles.py` clips a Geofabrik
`.osm.pbf` to your chosen bounding box and bakes it into self-contained per-tile
`.osm` files under `data/tiles/`, which the game loads on demand as the camera
moves (`scripts/osm_tile_source.gd`, `DiskTileSource`). Only the tiles near the
player are ever resident, so memory stays flat regardless of the total map size.

Further options for even larger or live datasets:
- A **PostGIS** database with `osm2pgsql` imported data, queried via GDScript HTTP or GDExtension
- The **Overpass API** for on-the-fly tile fetching
- A binary per-tile format (instead of `.osm` XML) to shrink the cache on disk

## License

This repository uses two licenses:

| What | License |
|---|---|
| Source code: `scripts/`, `tools/`, `tests/`, shaders, scenes (`*.tscn`), project and export config, documentation | [Apache-2.0](LICENSE) |
| Creative assets I made: `scenes/models/*.blend` (and the tree impostors rendered from them in `assets/vegetation/`), `logo.svg`, `assets/ui/*.svg`, `docs/screenshot.png`, `data/map.osm`, the two music tracks in `sounds/` | [CC BY-NC 4.0](LICENSE-ASSETS) |
| Sound effects from Freesound | Their original licenses: CC0 for `car_engine.mp3`, `dirt_driving.ogg` and `tire_screech.wav`; CC BY-NC 4.0 for `impact.wav` (see [`sounds/SOURCES.md`](sounds/SOURCES.md)) |
| Barlow fonts | [SIL OFL 1.1](assets/ui/fonts/OFL.txt) |
| OpenStreetMap data | [ODbL 1.0](https://www.openstreetmap.org/copyright), (c) OpenStreetMap contributors |

You may use, modify and sell the **code** under Apache-2.0, including in
commercial products. The **assets** under CC BY-NC 4.0 may not be used for
commercial purposes. To remove any doubt: selling the game or the assets,
bundling them in a paid product, or using them in an ad-supported or otherwise
monetised product all count as commercial use. Sharing and modifying them for
personal, educational or hobby projects is fine, with attribution.

The music was generated with YuE2 3B, whose weights are CC BY-NC 4.0, so the
tracks are non-commercial regardless of what the code license allows. OSM data
cannot be restricted to non-commercial use; it stays under the ODbL and needs
the attribution "(c) OpenStreetMap contributors".

Third-party credits are listed in [`NOTICE`](NOTICE); the per-file mapping is in
[`REUSE.toml`](REUSE.toml).
