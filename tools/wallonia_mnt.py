#!/usr/bin/env python3
"""Fetch Wallonia's 50 cm bare-earth elevation for one circuit, in GT7 coordinates.

Run once per Belgian circuit, before terrain_contours.py, and hand the file
to that script with --dem-cache. Everything else about building a circuit's
terrain is unchanged; this only swaps where the heights come from.

    python3 wallonia_mnt.py --origin 50.437633,5.970379 \
            --centre -130,93 --half 3526 --grid 25 --out spa_mnt.json

Why a separate script and a cache file. The service is an ArcGIS MapServer
with no coverage endpoint, so there is no way to download a raster: heights
come back one point at a time from identify, which does take a multipoint
and will answer about five hundred of them per call before it times out. A
circuit is tens of thousands of points, so this is minutes of polite
requests, and nobody wants that happening again every time a contour
interval is adjusted.

Worth it at Spa, measured against GT7's own heights along a traced lap:
SRTM agrees to a 10.1 m spread, this to 2.0 m.

Only Wallonia. Flanders, Brussels and every other country publish their own
LiDAR under their own terms, and each would need its own fetcher. A circuit
with none falls back to the global tiles, which is what terrain_contours.py
does by default.

Licence: the data is the Service public de Wallonie's, free to use with
attribution. The attribution is written into the output and carried into the
terrain file from there.
"""
import argparse, json, math, sys, time
import urllib.request, urllib.parse, urllib.error

SERVICE = ("https://geoservices.wallonie.be/arcgis/rest/services/RELIEF/"
           "WALLONIE_MNT_2021_2022/MapServer/identify")
ATTRIBUTION = ("Elevation: Relief de la Wallonie, Modele Numerique de Terrain "
               "2021-2022 (50 cm), Service public de Wallonie. "
               "Circuit geometry: traced by GTEC drivers.")
M_LAT = 111132.0
# Found by experiment: 500 points answer in about twelve seconds, 1000 times
# out at the gateway. Left well under the ceiling so a slow day still works.
BATCH = 400


def fetch(points, extent, tries=4):
    """One identify call. points are [lon, lat]; returns a height each."""
    body = urllib.parse.urlencode({
        "geometry": json.dumps({"points": points,
                                "spatialReference": {"wkid": 4326}}),
        "geometryType": "esriGeometryMultipoint",
        "sr": "4326", "layers": "all:0", "tolerance": "1",
        "mapExtent": extent, "imageDisplay": "400,400,96",
        "returnGeometry": "false", "f": "json",
    }).encode()
    for attempt in range(tries):
        try:
            req = urllib.request.Request(SERVICE, data=body, headers={
                "Content-Type": "application/x-www-form-urlencoded",
                "Accept": "application/json",
            })
            with urllib.request.urlopen(req, timeout=180) as f:
                d = json.loads(f.read())
            if "error" in d:
                raise ValueError(d["error"].get("message", "service error"))
            res = d.get("results", [])
            if len(res) != len(points):
                raise ValueError("asked %d points, got %d back"
                                 % (len(points), len(res)))
            return [float(r["attributes"]["Stretch.Pixel Value"]) for r in res]
        except Exception as e:
            if attempt == tries - 1:
                raise SystemExit("\ngave up on a batch: %s" % e)
            time.sleep(4 * (attempt + 1))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--origin", required=True, help="lat,lon where GT7 (0,0) sits")
    ap.add_argument("--centre", required=True, help="x,z of the circuit's middle, GT7 metres")
    ap.add_argument("--half", type=float, required=True, help="half-width of the square to fetch, metres")
    ap.add_argument("--grid", type=float, default=25.0, help="sampling step, metres")
    ap.add_argument("--out", required=True)
    ap.add_argument("--pause", type=float, default=0.8, help="seconds between calls")
    a = ap.parse_args()

    lat0, lon0 = (float(v) for v in a.origin.split(","))
    cx, cz = (float(v) for v in a.centre.split(","))
    m_lon = 111320.0 * math.cos(math.radians(lat0))
    to_ll = lambda x, z: (lat0 - z / M_LAT, lon0 + x / m_lon)

    minx, minz = cx - a.half, cz - a.half
    nx = int(2 * a.half / a.grid) + 1
    nz = int(2 * a.half / a.grid) + 1
    total = nx * nz
    # One extent for every call: the service only uses it to resolve scale,
    # and a fixed one keeps every batch asking the same question.
    la0, lo0 = to_ll(minx, minz + 2 * a.half)
    la1, lo1 = to_ll(minx + 2 * a.half, minz)
    extent = "%f,%f,%f,%f" % (min(lo0, lo1), min(la0, la1), max(lo0, lo1), max(la0, la1))

    print("%d x %d = %s points at %g m, %d calls of %d"
          % (nx, nz, format(total, ","), a.grid, (total + BATCH - 1) // BATCH, BATCH))
    print("about %d minutes, so it is written as it goes"
          % round((total / BATCH) * (12 + a.pause) / 60))

    heights, batch, done, t0 = [], [], 0, time.time()
    for j in range(nz):
        z = minz + j * a.grid
        for i in range(nx):
            la, lo = to_ll(minx + i * a.grid, z)
            batch.append([round(lo, 7), round(la, 7)])
            if len(batch) == BATCH:
                heights.extend(fetch(batch, extent)); done += len(batch); batch = []
                el = time.time() - t0
                print("\r  %s of %s  %.0f%%  %.0f min elapsed, %.0f left   "
                      % (format(done, ","), format(total, ","), 100 * done / total,
                         el / 60, (el / done * (total - done)) / 60), end="", flush=True)
                time.sleep(a.pause)
    if batch:
        heights.extend(fetch(batch, extent)); done += len(batch)

    print("\ndone, %s heights" % format(len(heights), ","))
    good = [h for h in heights if h is not None and -200 < h < 1000]
    print("ground runs %.0f m to %.0f m above sea level" % (min(good), max(good)))

    with open(a.out, "w") as fh:
        json.dump({
            "source": "wallonia-mnt-2021-2022-50cm",
            "attribution": ATTRIBUTION,
            "origin": [lat0, lon0],
            "x0": minx, "z0": minz, "step": a.grid, "nx": nx, "nz": nz,
            # Rounded to the decimetre: the source is 50 cm data and a
            # contour map cannot show better, and it halves the file.
            "h": [round(h, 1) for h in heights],
        }, fh, separators=(",", ":"))
    print("wrote %s" % a.out)


if __name__ == "__main__":
    main()
