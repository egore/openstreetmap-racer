# Locations

Each subfolder is one drivable place, imported with:

    uv run tools/import_location.py <name> --bbox MINLON MINLAT MAXLON MAXLAT
    uv run tools/import_location.py <name> --center LAT LON --radius-km 2

Contents: `map.osm`, `map.dem.png`, `map.dem.json` and `location.json`.
`--activate` copies the map files over `data/map.*`, which is the map the game
loads.

Downloads are cached in `locations/.cache/` (Copernicus tiles are ~40 MB
each). Imported locations are not committed; only this README is.

Validate any location with:

    uv run tools/validate_map.py --osm locations/<name>/map.osm \
        --dem locations/<name>/map.dem.png --meta locations/<name>/map.dem.json

Attribution: map data © OpenStreetMap contributors (ODbL); elevation
Copernicus DEM GLO-30.
