# Locations

Each subfolder is one drivable place, imported with:

    uv run tools/import_location.py <name> --bbox MINLON MINLAT MAXLON MAXLAT
    uv run tools/import_location.py <name> --center LAT LON --radius-km 2

Or pick the area on a map in the browser:

    uv run tools/pick_location.py

To cut the area from a downloaded Geofabrik region (offline, up to 100 km2):

    uv run tools/import_location.py --region europe/germany/rheinland-pfalz --download-only
    uv run tools/import_location.py <name> --region europe/germany/rheinland-pfalz \
        --bbox MINLON MINLAT MAXLON MAXLAT

Contents: `map.osm` (or a `tiles/` cache for areas above 10 km2 cut from a
region), `map.dem.png`, `map.dem.json` and `location.json`. The title screen's
MAP menu lists every folder here that has a `map.osm` or `tiles/manifest.json`;
`--activate` additionally copies the map files over `data/map.*`.

Downloads are cached in `locations/.cache/` (Copernicus tiles are ~40 MB
each). Imported locations are not committed; only this README is.

Validate any location with:

    uv run tools/validate_map.py --osm locations/<name>/map.osm \
        --dem locations/<name>/map.dem.png --meta locations/<name>/map.dem.json

Attribution: map data © OpenStreetMap contributors (ODbL); elevation
Copernicus DEM GLO-30.
