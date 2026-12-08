#!/usr/bin/env python3
"""Build contour lines for a GTEC circuit, in GT7 coordinates.

Run once per circuit. Takes the outline the cars traced, fetches real
elevation for the area around it, and writes a file of contour polylines that
the live map can draw straight behind the track with no further maths: the
contours come out in GT7's own coordinates, because that is the space the
elevation is sampled in.

    python3 terrain_contours.py outline.csv --origin 50.352417,6.962805 \
            --name nurburgring-24h --out nurburgring-24h.json

The origin is where GT7's (0,0) sits, found by registering the traced outline
against OpenStreetMap. GT7's axes at the Nordschleife are aligned with the
real world: x points east, z points south, and the scale is 1:1 metres. That
is assumed here, and the script checks it by reporting how well the real
ground agrees with the heights GT7 reported along the lap. A median that is
tens of metres means the origin is wrong and nothing else it prints is worth
having.

Needs nothing installed: standard library only, including its own small PNG
decoder, because asking somebody to set up Pillow to run a script once is a
worse experience than forty lines of zlib.

Elevation comes from the Terrain Tiles dataset on AWS Open Data, which is
built from SRTM and other public sources. Free, no key. Attribution is
written into the output and belongs on any page that draws it.
"""
import argparse, json, math, struct, sys, time, zlib
import urllib.request, urllib.error

TILE_URL = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
ATTRIBUTION = ("Elevation: Terrain Tiles on AWS Open Data (SRTM and others), "
               "public domain. Circuit geometry: traced by GTEC drivers.")

M_LAT = 111132.0


# ---------------------------------------------------------------- PNG ----
def png_rgb(data):
    """Decode an 8-bit RGB or RGBA PNG to (width, height, rows of bytes)."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG (the server probably returned an error page)")
    pos, idat, w = 8, [], None
    while pos < len(data):
        ln, typ = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, depth, colour = struct.unpack(">IIBB", body[:10])
            if depth != 8 or colour not in (2, 6):
                raise ValueError(f"unsupported PNG: depth {depth}, colour {colour}")
            channels = 3 if colour == 2 else 4
        elif typ == b"IDAT":
            idat.append(body)
        elif typ == b"IEND":
            break
        pos += 12 + ln
    raw = zlib.decompress(b"".join(idat))
    stride = w * channels
    out, prev = [], bytearray(stride)
    p = 0
    for _ in range(h):
        f = raw[p]; p += 1
        line = bytearray(raw[p:p + stride]); p += stride
        if f == 1:
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 0xFF
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif f == 3:
            for i in range(stride):
                a = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif f == 4:
            for i in range(stride):
                a = line[i - channels] if i >= channels else 0
                c = prev[i - channels] if i >= channels else 0
                b = prev[i]
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 0xFF
        elif f != 0:
            raise ValueError(f"unknown PNG filter {f}")
        out.append(line)
        prev = line
    return w, h, out, channels


# --------------------------------------------------------------- tiles ----
def tile_of(lat, lon, z):
    n = 2 ** z
    x = (lon + 180.0) / 360.0 * n
    la = math.radians(lat)
    y = (1.0 - math.asinh(math.tan(la)) / math.pi) / 2.0 * n
    return x, y


class Dem:
    """Terrarium tiles, fetched on demand and sampled bilinearly."""

    def __init__(self, zoom, url, pause=0.0):
        self.z, self.url, self.pause = zoom, url, pause
        self.tiles = {}
        self.fetched = 0

    def tile(self, tx, ty):
        key = (tx, ty)
        if key in self.tiles:
            return self.tiles[key]
        u = self.url.format(z=self.z, x=tx, y=ty)
        for attempt in range(4):
            try:
                with urllib.request.urlopen(u, timeout=30) as r:
                    data = r.read()
                break
            except (urllib.error.URLError, urllib.error.HTTPError, OSError) as e:
                if attempt == 3:
                    raise SystemExit(f"\ncould not fetch {u}\n  {e}\n"
                                     "If this is a 403 or 404 the tile set has moved; "
                                     "pass a different --url.")
                time.sleep(1.5 * (attempt + 1))
        w, h, rows, ch = png_rgb(data)
        grid = [[0.0] * w for _ in range(h)]
        for j in range(h):
            row = rows[j]
            for i in range(w):
                k = i * ch
                grid[j][i] = (row[k] * 256 + row[k + 1] + row[k + 2] / 256.0) - 32768.0
        self.tiles[key] = (w, grid)
        self.fetched += 1
        if self.pause:
            time.sleep(self.pause)
        return self.tiles[key]

    def at(self, lat, lon):
        fx, fy = tile_of(lat, lon, self.z)
        tx, ty = int(fx), int(fy)
        size, _ = self.tile(tx, ty)
        px, py = (fx - tx) * size, (fy - ty) * size
        x0, y0 = int(px), int(py)
        dx, dy = px - x0, py - y0
        acc = 0.0
        for ox, oy, wgt in ((0, 0, (1 - dx) * (1 - dy)), (1, 0, dx * (1 - dy)),
                            (0, 1, (1 - dx) * dy), (1, 1, dx * dy)):
            ax, ay = x0 + ox, y0 + oy
            ttx, tty = tx, ty
            if ax >= size: ttx, ax = tx + 1, ax - size
            if ay >= size: tty, ay = ty + 1, ay - size
            s, g = self.tile(ttx, tty)
            acc += g[ay][ax] * wgt
        return acc


class CachedDem:
    """Heights already fetched into a file, sampled the same way Dem is.

    A national LiDAR survey is a hundred times finer than the global tiles
    but none of them serves a raster this script can simply download, so a
    separate fetcher collects a grid once and leaves it here. Written to
    answer at(lat, lon) so nothing downstream knows the difference.

    The grid is in GT7 metres, in the frame of the origin it was fetched
    for. The lookup is by latitude and longitude, which are absolute, so it
    converts with the CACHE's origin and not the caller's. That matters: the
    origin is itself a fitted number, and fitting it again against this data
    moved Spa's by 17 m. Converting with the caller's origin would have
    silently shifted every height by that much, and refusing to run would
    have meant fetching the whole survey again to correct a fit the survey
    itself had just improved.

    What a different origin does mean is that the square of ground fetched
    no longer sits quite where this run is sampling, so a wide disagreement
    is worth a word before it reaches the edges.
    """

    def __init__(self, path, lat0, lon0):
        with open(path) as fh:
            d = json.load(fh)
        o = d.get("origin") or [None, None]
        if o[0] is None:
            raise SystemExit("that cache has no origin recorded, so its heights "
                             "cannot be placed. Fetch it again.")
        self.d = d
        self.h = d["h"]
        self.nx, self.nz = d["nx"], d["nz"]
        self.x0, self.z0, self.step = d["x0"], d["z0"], d["step"]
        self.lat0, self.lon0 = o[0], o[1]
        self.m_lon = 111320.0 * math.cos(math.radians(self.lat0))
        drift = math.hypot((lat0 - o[0]) * M_LAT,
                           (lon0 - o[1]) * self.m_lon)
        if drift > 250:
            print("  note: the cache was fetched for an origin %.0f m from this "
                  "one, so\n  its edges may not cover what is being sampled."
                  % drift)
        self.attribution = d.get("attribution")
        self.source = d.get("source", "cache")
        self.fetched = 0
        self.outside = 0

    def at(self, lat, lon):
        x = (lon - self.lon0) * self.m_lon
        z = (self.lat0 - lat) * M_LAT
        fx = (x - self.x0) / self.step
        fz = (z - self.z0) / self.step
        i, j = int(math.floor(fx)), int(math.floor(fz))
        dx, dz = fx - i, fz - j
        acc, wsum = 0.0, 0.0
        for oi, oj, w in ((0, 0, (1 - dx) * (1 - dz)), (1, 0, dx * (1 - dz)),
                          (0, 1, (1 - dx) * dz), (1, 1, dx * dz)):
            ii, jj = i + oi, j + oj
            if ii < 0 or jj < 0 or ii >= self.nx or jj >= self.nz:
                continue
            v = self.h[jj * self.nx + ii]
            if v is None:
                continue
            acc += v * w
            wsum += w
        if wsum <= 0:
            # Off the edge of what was fetched. Clamped to the nearest
            # corner rather than returning nothing, because the caller
            # samples a square and the disc inside it is what gets drawn.
            self.outside += 1
            ii = min(max(i, 0), self.nx - 1)
            jj = min(max(j, 0), self.nz - 1)
            return self.h[jj * self.nx + ii]
        return acc / wsum


# ------------------------------------------------------- marching squares ----
def contours(grid, x0, z0, step, level):
    """Segments where the surface crosses one height, in grid coordinates.

    The level is nudged by a hair so that it never falls exactly on a grid
    node. When it does, several cells interpolate to the identical point and
    the contour becomes a junction of four or six segment ends rather than a
    chain, which the stitching below then closes early and leaves the rest of
    the ring in pieces. Elevation tiles are quantised, so flat ground and
    plateaus land on round numbers often enough for this to matter.
    """
    level += 1e-6
    segs = []
    h = len(grid); w = len(grid[0])

    def lerp(a, b, va, vb):
        t = 0.5 if va == vb else (level - va) / (vb - va)
        return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)

    for j in range(h - 1):
        for i in range(w - 1):
            v = (grid[j][i], grid[j][i + 1], grid[j + 1][i + 1], grid[j + 1][i])
            case = sum(1 << k for k in range(4) if v[k] >= level)
            if case in (0, 15):
                continue
            p = ((x0 + i * step, z0 + j * step),
                 (x0 + (i + 1) * step, z0 + j * step),
                 (x0 + (i + 1) * step, z0 + (j + 1) * step),
                 (x0 + i * step, z0 + (j + 1) * step))
            e = [None] * 4
            for k in range(4):
                a, b = k, (k + 1) % 4
                if (v[a] >= level) != (v[b] >= level):
                    e[k] = lerp(p[a], p[b], v[a], v[b])
            edges = [k for k in range(4) if e[k] is not None]
            if len(edges) == 2:
                segs.append((e[edges[0]], e[edges[1]]))
            elif len(edges) == 4:
                # A saddle. Split it the way the cell's average suggests.
                if sum(v) / 4.0 >= level:
                    segs.append((e[0], e[1])); segs.append((e[2], e[3]))
                else:
                    segs.append((e[1], e[2])); segs.append((e[3], e[0]))
    return segs


def stitch(segs, tol=0.05):
    """Join segments end to end into polylines.

    Neighbouring cells compute the point on their shared edge from the same
    two corner heights, so the two copies are identical, but rounding them to
    a key puts a pair either side of a bucket boundary into different buckets
    and the contour comes apart. A circle arrived as seven lines that way.
    So every lookup checks the neighbouring buckets as well.
    """
    key = lambda p: (round(p[0] / tol), round(p[1] / tol))
    ends = {}
    for s in segs:
        ends.setdefault(key(s[0]), []).append((s, 0))
        ends.setdefault(key(s[1]), []).append((s, 1))

    def candidates(p):
        kx, ky = key(p)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for c in ends.get((kx + dx, ky + dy), ()):
                    yield c

    used, lines = set(), []
    for s in segs:
        if id(s) in used:
            continue
        used.add(id(s))
        line = [s[0], s[1]]
        for end in (1, 0):
            while True:
                tip = line[-1] if end else line[0]
                nxt = None
                for cand, which in candidates(tip):
                    if id(cand) not in used and math.dist(cand[which], tip) <= tol:
                        nxt = (cand, which); break
                if not nxt:
                    break
                cand, which = nxt
                used.add(id(cand))
                other = cand[1 - which]
                if end:
                    line.append(other)
                else:
                    line.insert(0, other)
        lines.append(line)
    return lines


def simplify(line, tol):
    """Douglas-Peucker, iteratively so a long contour cannot blow the stack."""
    if len(line) < 3:
        return line
    keep = [False] * len(line)
    keep[0] = keep[-1] = True
    stack = [(0, len(line) - 1)]
    while stack:
        a, b = stack.pop()
        if b <= a + 1:
            continue
        ax, az = line[a]; bx, bz = line[b]
        dx, dz = bx - ax, bz - az
        dd = dx * dx + dz * dz
        worst, wi = -1.0, None
        for i in range(a + 1, b):
            px, pz = line[i]
            if dd == 0:
                d = (px - ax) ** 2 + (pz - az) ** 2
            else:
                t = max(0.0, min(1.0, ((px - ax) * dx + (pz - az) * dz) / dd))
                d = (px - ax - t * dx) ** 2 + (pz - az - t * dz) ** 2
            if d > worst:
                worst, wi = d, i
        if worst > tol * tol:
            keep[wi] = True
            stack.append((a, wi)); stack.append((wi, b))
    return [p for p, k in zip(line, keep) if k]


ASPECT_STEPS = 64


def aspect_at(grid, x0, z0, step, nx, nz, x, z):
    """Which way is uphill at a point, in 64ths of a turn from east to south.

    Nothing downstream can work this out for itself. Marching squares emits a
    cell's two ends in whatever order its case table gives, and the stitching
    reverses runs to join them, so a contour's direction carries no sign and
    its normal could point either up the hill or down it. Here the height grid
    is still in hand, which makes it a central difference.

    Returns None where the ground is flat enough to have no aspect at all.
    """
    i0 = min(max(int((x - x0) / step), 1), nx - 2)
    j0 = min(max(int((z - z0) / step), 1), nz - 2)
    dx = grid[j0][i0 + 1] - grid[j0][i0 - 1]
    dz = grid[j0 + 1][i0] - grid[j0 - 1][i0]
    if dx == 0 and dz == 0:
        return None
    return int(round(math.atan2(dz, dx) / (2 * math.pi) * ASPECT_STEPS)) % ASPECT_STEPS


# ---------------------------------------------------------------- main ----
# ------------------------------------------------------------ landcover ----
#
# Woods and water, from an OpenStreetMap export, in GT7 coordinates.
#
# The elevation gives the shape of the ground but not what is on it, and at
# these circuits that is most of the character: the Hunaudieres is lined with
# trees the whole way down, the Nordschleife is buried in the Eifel forest,
# and the Sarthe runs past Le Mans. Without them the map is a relief; with
# them it starts being somewhere.
#
# Kept deliberately coarse. This is scenery behind a circuit, drawn at a
# scale where a wood is a shape rather than a stand of trees, so the rings
# are simplified hard and anything too small to read is dropped. A faithful
# copy of the OSM geometry would be several megabytes to say the same thing.
COVER_KINDS = (
    # (kind in the output, the tags that mean it)
    ("water",  (("natural", "water"), ("waterway", "riverbank"),
                ("landuse", "reservoir"), ("natural", "wetland"))),
    ("forest", (("landuse", "forest"), ("natural", "wood"),
                ("landuse", "orchard"))),
)


def ring_area(ring):
    """Twice the signed area, which is all that is wanted for a size test."""
    s = 0.0
    for (x0, z0), (x1, z1) in zip(ring, ring[1:]):
        s += x0 * z1 - x1 * z0
    return abs(s) / 2.0


def landcover(a, cx, cz, radius, lat0, m_lon):
    """Read the export, project it, clip it to the disc and simplify it."""
    with open(a.landcover) as fh:
        doc = json.load(fh)

    def kind_of(props):
        for name, tags in COVER_KINDS:
            for k, v in tags:
                if props.get(k) == v:
                    return name
        return None

    # The same frame the contours are in: x east of the origin, z south of it.
    def to_xz(lon, lat):
        return ((lon - a_lon0) * m_lon, (lat0 - lat) * M_LAT)

    a_lon0 = float(a.origin.split(",")[1])
    lim = radius if radius else None
    out, dropped, kept_pts, raw_pts = [], 0, 0, 0

    for f in doc.get("features", []):
        kind = kind_of(f.get("properties") or {})
        if kind is None:
            continue
        g = f.get("geometry") or {}
        if g.get("type") == "Polygon":
            rings = [g["coordinates"][0]] if g["coordinates"] else []
        elif g.get("type") == "MultiPolygon":
            rings = [poly[0] for poly in g["coordinates"] if poly]
        else:
            continue
        for ring in rings:
            pts = [to_xz(lon, lat) for lon, lat in ring]
            raw_pts += len(pts)
            # Wholly outside the disc: nothing to draw. Partly outside is
            # kept whole, because the page fades the rim to nothing anyway
            # and clipping a polygon properly is a lot of code for an edge
            # that is already invisible.
            if lim is not None:
                if min(math.hypot(x - cx, z - cz) for x, z in pts) > lim:
                    continue
            small = ring_area(pts) < a.cover_min_m2
            if small:
                dropped += 1
                continue
            s = simplify(pts, a.cover_simplify)
            if len(s) < 4:
                dropped += 1
                continue
            if s[0] != s[-1]:
                s.append(s[0])
            kept_pts += len(s)
            out.append({"k": kind,
                        "p": [[round(x, 1), round(z, 1)] for x, z in s]})

    n_water = sum(1 for c in out if c["k"] == "water")
    print(f"landcover {len(out)} shapes "
          f"({len(out) - n_water} wood, {n_water} water), "
          f"{kept_pts:,} points from {raw_pts:,}, {dropped} too small or thin")
    return out


# --------------------------------------------------------------- labels ----
#
# Corner names, from the same kind of OpenStreetMap export the registration
# used. A yellow loop becomes a circuit people can talk about: a driver
# losing time at Arnage rather than at the bottom left.
#
# Each label is one point, the mean of the way's own geometry, plus a rank.
# The page draws them in rank order and drops any that would overlap one
# already placed, so the few that fit at whole-circuit zoom are the ones
# worth having rather than whichever came first in the file.
def labels_from(path, lat0, m_lon, cx, cz, radius):
    doc = json.load(open(path))
    agg = {}
    for f in doc.get("features", []):
        p = f.get("properties") or {}
        if p.get("highway") != "raceway":
            continue
        name = p.get("name")
        if not name:
            continue
        g = f.get("geometry") or {}
        cs = g.get("coordinates") or []
        if g.get("type") == "LineString":
            pts = cs
        elif g.get("type") == "Polygon":
            pts = [c for ring in cs for c in ring]
        else:
            continue
        agg.setdefault(name, []).extend(pts)

    a_lon0 = None
    out = []
    for name, pts in agg.items():
        rank = LABEL_RANK.get(name)
        if rank is None:
            continue
        mlon = sum(c[0] for c in pts) / len(pts)
        mlat = sum(c[1] for c in pts) / len(pts)
        x = (mlon - LABEL_LON0[0]) * m_lon
        z = (lat0 - mlat) * M_LAT
        if radius and math.hypot(x - cx, z - cz) > radius:
            continue
        out.append({"t": LABEL_RANK[name][1], "x": round(x, 1),
                    "z": round(z, 1), "r": LABEL_RANK[name][0]})
    out.sort(key=lambda d: d["r"])
    # One label per printed name: OSM splits a corner across several ways and
    # spells two of them differently, and two labels a few metres apart is
    # worse than none.
    seen, uniq = set(), []
    for d in out:
        if d["t"] in seen:
            continue
        seen.add(d["t"])
        uniq.append(d)
    print(f"labels {len(uniq)} corners: " + ", ".join(d["t"] for d in uniq))
    return uniq


# What to print, and in what order of importance, keyed by the OSM name.
# The printed form is the one drivers say: Mulsanne, not Virage de Mulsanne.
# Anything not listed is left off, which is how the Bugatti circuit's corners
# and the pit lanes stay out of it.
LABEL_RANK = {
    "Virage de Mulsanne":           (1, "Mulsanne"),
    "Tertre Rouge":                 (2, "Tertre Rouge"),
    "Virage d'Arnage":              (3, "Arnage"),
    "Chicane Dunlop":               (4, "Dunlop"),
    "Virage Porsche":               (5, "Porsche Curves"),
    "Chicane Ford":                 (6, "Ford Chicane"),
    "Esses de la Forêt":       (7, "Esses de la Forêt"),
    "Ligne Droite des Hunaudières": (8, "Hunaudières"),
    "Maison Blanche":               (9, "Maison Blanche"),
    "Courbe Dunlop":               (10, "Courbe Dunlop"),
    # Spa-Francorchamps. Three of these are renamed on the way out,
    # because OSM holds the official name and the point is the one
    # drivers say: OSM's "Double Gauche" is Pouhon, its "Chicane" is the
    # Bus Stop, and nobody says Courbe Paul Frere. "Campus" is the
    # modern name for the corner older drivers still call Stavelot, and
    # OSM is right, so that one is left alone.
    "Eau Rouge":                    (1, "Eau Rouge"),
    "Raidillon":                    (2, "Raidillon"),
    "La Source":                    (3, "La Source"),
    "Les Combes":                   (4, "Les Combes"),
    "Double Gauche":                (5, "Pouhon"),
    "Blanchimont":                  (6, "Blanchimont"),
    "Chicane":                      (7, "Bus Stop"),
    "Malmedy":                      (8, "Malmedy"),
    "Fagnes":                       (9, "Fagnes"),
    "Kemmel":                      (10, "Kemmel"),
    "Bruxelles":                   (11, "Bruxelles"),
    "Courbe Paul Frère":           (12, "Paul Frère"),
    "Campus":                      (13, "Campus"),
    # The Nordschleife, for when that file is rebuilt.
    "Karussell":                    (1, "Karussell"),
    "Bergwerk":                     (2, "Bergwerk"),
    "Adenauer Forst":               (3, "Adenauer Forst"),
    "Brünnchen":                    (4, "Brünnchen"),
    "Pflanzgarten":                 (5, "Pflanzgarten"),
    "Schwedenkreuz":                (6, "Schwedenkreuz"),
    "Fuchsröhre":                   (7, "Fuchsröhre"),
    "Hatzenbach":                   (8, "Hatzenbach"),
    "Döttinger Höhe":               (9, "Döttinger Höhe"),
    "Hohe Acht":                    (10, "Hohe Acht"),
}
LABEL_LON0 = [0.0]      # filled in from --origin before labels_from runs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", help="outline exported from live_track_path (seq,x,y,z)")
    ap.add_argument("--origin", required=True, help="lat,lon where GT7 (0,0) sits")
    ap.add_argument("--name", required=True, help="circuit slug for the output file")
    ap.add_argument("--out", required=True)
    ap.add_argument("--interval", type=float, default=25.0, help="contour spacing, metres")
    ap.add_argument("--margin", type=float, default=2500.0,
                    help="how far beyond the circuit to sample")
    ap.add_argument("--square", action="store_true",
                    help="keep the sampled square instead of clipping to a circle")
    ap.add_argument("--grid", type=float, default=25.0, help="sampling step, metres")
    ap.add_argument("--zoom", type=int, default=13)
    ap.add_argument("--dem-cache", default=None,
                    help="heights fetched earlier by a national survey "
                         "fetcher (see wallonia_mnt.py) instead of the "
                         "global tiles. Must have been fetched for this "
                         "same --origin.")
    ap.add_argument("--simplify", type=float, default=6.0)
    ap.add_argument("--relief-grid", type=int, default=80,
                    help="cells across for the shaded surface; 0 for none")
    ap.add_argument("--url", default=TILE_URL)
    ap.add_argument("--landcover", default=None,
                    help="GeoJSON of woods and water to bake in "
                         "(OpenStreetMap landuse=forest, natural=wood, "
                         "natural=water, waterway=riverbank)")
    ap.add_argument("--cover-simplify", type=float, default=35.0,
                    help="metres of tolerance for landcover outlines; these "
                         "are scenery, so far coarser than the contours")
    ap.add_argument("--cover-min-m2", type=float, default=90000.0,
                    help="drop shapes smaller than this; a pond of a few "
                         "pixels costs as much to ship as a forest")
    ap.add_argument("--labels", default=None,
                    help="GeoJSON of named raceway ways, for corner names")
    a = ap.parse_args()

    lat0, lon0 = (float(v) for v in a.origin.split(","))
    m_lon = 111320.0 * math.cos(math.radians(lat0))
    # GT7 x is east, z is SOUTH, so north decreases as z increases.
    to_ll = lambda x, z: (lat0 - z / M_LAT, lon0 + x / m_lon)

    import csv as _csv
    pts = []
    with open(a.csv, newline="") as fh:
        for r in _csv.DictReader(fh):
            pts.append((float(r["x"]), float(r["z"]), float(r["y"])))
    if not pts:
        raise SystemExit("no points in that CSV")

    xs = [p[0] for p in pts]; zs = [p[1] for p in pts]
    cx = (min(xs) + max(xs)) / 2.0
    cz = (min(zs) + max(zs)) / 2.0
    # A square about the circuit rather than a rectangle hugging it, because
    # the output is clipped to the circle inscribed in this region: from a
    # rectangle that circle reaches the asked-for margin only on the short
    # axis and falls short at the ends of a long circuit, which is exactly
    # where a reader is most likely to notice the ground running out.
    half = max(max(xs) - cx, max(zs) - cz) + a.margin
    minx, maxx = cx - half, cx + half
    minz, maxz = cz - half, cz + half
    nx = int((maxx - minx) / a.grid) + 1
    nz = int((maxz - minz) / a.grid) + 1
    print(f"circuit spans {max(xs)-min(xs):.0f} x {max(zs)-min(zs):.0f} m, "
          f"sampling {nx} x {nz} = {nx*nz:,} points at {a.grid:.0f} m")

    dem = CachedDem(a.dem_cache, lat0, lon0) if a.dem_cache else Dem(a.zoom, a.url)

    # The vertical offset first, from the track itself, so a wrong origin is
    # caught before spending time on a grid.
    diffs = []
    for x, z, y in pts:
        la, lo = to_ll(x, z)
        diffs.append(dem.at(la, lo) - y)
    diffs.sort()
    offset = diffs[len(diffs) // 2]
    spread = diffs[int(len(diffs) * 0.9)] - diffs[int(len(diffs) * 0.1)]
    print(f"\nvertical offset   {offset:+.1f} m   (GT7 height + this = metres above sea level)")
    print(f"spread, 10th to 90th percentile   {spread:.1f} m")
    if spread > 60:
        print("\n  That spread is too wide. Either the origin is wrong, or the game's")
        print("  terrain differs from the real ground by more than contours can")
        print("  usefully sit under. Check the origin before trusting the rest.")
    elif spread < 3:
        # Only a national survey gets here. Against the global tiles the
        # best Spa could manage was 10 m, and most of that was the tiles.
        print("  Under three metres, which is the survey agreeing with the game")
        print("  rather than the other way about. The origin is right to within")
        print("  a metre or two and the ground is as real as this can make it.")
    else:
        print("  A spread of a few tens of metres is expected from the global")
        print("  tiles: they are SRTM underneath, about 30 m of true resolution,")
        print("  and Polyphony adjust the ground for racing on top of that.")

    print(f"\nsampling terrain ({dem.fetched} tiles so far)", end="", flush=True)
    grid = []
    for j in range(nz):
        row = []
        z = minz + j * a.grid
        for i in range(nx):
            la, lo = to_ll(minx + i * a.grid, z)
            row.append(dem.at(la, lo))
        grid.append(row)
        if j % 25 == 0:
            print(".", end="", flush=True)
    print(f" done, {dem.fetched} tiles")

    lo_h = min(min(r) for r in grid); hi_h = max(max(r) for r in grid)
    print(f"ground runs {lo_h:.0f} m to {hi_h:.0f} m above sea level")

    levels = []
    lv = math.ceil(lo_h / a.interval) * a.interval
    while lv <= hi_h:
        levels.append(lv); lv += a.interval

    # Clipped to the circle inscribed in that square. A square has corners,
    # and rotating the map brings them into view as a hard straight edge where
    # the contours stop. A disc has no such edge from any angle, and the page
    # fades the outer part of it to nothing.
    radius = 0.0 if a.square else half

    def clip(line):
        """Runs of the line that lie inside the circle, as separate lines."""
        if not radius:
            return [line]
        runs, cur = [], []
        for p in line:
            if math.hypot(p[0] - cx, p[1] - cz) <= radius:
                cur.append(p)
            elif cur:
                runs.append(cur); cur = []
        if cur:
            runs.append(cur)
        return runs

    # Which way the ground faces at each point, so the page can light the
    # contours from one side. The marching squares above emit a cell's two
    # ends in whatever order the case table gives, and stitching reverses runs
    # to join them, so nothing downstream can tell uphill from downhill out of
    # the geometry alone. Here the height grid is still in hand, which makes
    # it a central difference and an arctangent.
    #
    # Stored as a sixth of a turn's worth of resolution, 0 to 63, because a
    # degree would cost three times the characters to say nothing the eye can
    # see. 0 is uphill due east, counting round towards south.
    aspect = lambda x, z: aspect_at(grid, minx, minz, a.grid, nx, nz, x, z)

    out, total, flat_pts = [], 0, 0
    for lv in levels:
        for ln in stitch(contours(grid, minx, minz, a.grid, lv)):
            for piece in clip(ln):
                s = simplify(piece, a.simplify)
                if len(s) >= 2:
                    asp = [aspect(p[0], p[1]) for p in s]
                    flat_pts += sum(1 for v in asp if v is None)
                    out.append({"h": round(lv - offset, 1),
                                "p": [[round(p[0], 1), round(p[1], 1)] for p in s],
                                "a": [0 if v is None else v for v in asp]})
                    total += len(s)
    print(f"{len(levels)} contour levels, {len(out)} lines, {total:,} points")
    if flat_pts:
        print(f"{flat_pts:,} of them on ground too flat to have an aspect, "
              f"lit as though facing east")
    if radius:
        print(f"clipped to a circle of radius {radius:.0f} m about "
              f"({cx:.0f}, {cz:.0f}) in GT7 coordinates")

    # The surface itself, coarsely, so the page can shade between the contour
    # lines rather than only drawing them. Contours alone cannot be filled:
    # marching squares gives open polylines, the disc cuts them open again,
    # and working out which line encloses which to tint the band between them
    # is a nesting problem that this does not have to solve. A grid of heights
    # is the same information in the form the page can actually use, one quad
    # per cell, and a coarse one at that: the relief has nothing in it below a
    # few hundred metres, so a sample every hundred-odd metres loses nothing a
    # backdrop needs.
    gstep = max(1, int(round(nx / a.relief_grid)))
    gx = list(range(0, nx, gstep))
    gz = list(range(0, nz, gstep))
    relief = {
        "x0": round(minx + 0, 1), "z0": round(minz + 0, 1),
        "step": round(a.grid * gstep, 2),
        "nx": len(gx), "nz": len(gz),
        # In GT7's own vertical frame, like every other height in this file,
        # and rounded to the metre because a backdrop cannot show better.
        "h": [int(round(grid[j][i] - offset)) for j in gz for i in gx],
    }
    print(f"relief grid {len(gx)} x {len(gz)} at {a.grid * gstep:.0f} m "
          f"= {len(gx) * len(gz):,} cells")

    cover = landcover(a, cx, cz, radius, lat0, m_lon) if a.landcover else []
    LABEL_LON0[0] = lon0
    marks = labels_from(a.labels, lat0, m_lon, cx, cz, radius) if a.labels else []

    doc = {"circuit": a.name, "interval_m": a.interval,
           # Where GT7's (0,0) was taken to sit, and how well it agreed with
           # the real ground. Written down because without it a file cannot
           # be rebuilt, corrected or even checked later without working the
           # registration out again from nothing, which is the hardest part
           # of making one of these. The page ignores both.
           "origin": [lat0, lon0],
           "origin_spread_m": round(spread, 1),
           "y_offset_m": round(offset, 1),
           # The page fades the outer part of this disc to nothing, so it
           # needs to know where the middle is and how far it reaches.
           "centre": [round(cx, 1), round(cz, 1)],
           "radius_m": round(radius, 1),
           # Which way is uphill at each point of each line, in 64ths of a
           # turn from due east towards south. The page lights the hills with
           # it; a file without it is simply drawn unlit.
           "aspect_steps": ASPECT_STEPS,
           # The surface between the lines, for the page to shade.
           "relief": relief,
           # Woods and water, where a landcover file was given. Absent
           # rather than empty when it was not, so a page can tell "no
           # file" from "nothing found".
           **({"cover": cover} if a.landcover else {}),
           # Corner names, in order of importance. The page draws them in
           # that order and skips any that would collide.
           **({"labels": marks} if a.labels else {}),
           "note": "Heights are in GT7's own vertical frame, matching live_track_path.y",
           "attribution": getattr(dem, "attribution", None) or ATTRIBUTION,
           "elevation_source": getattr(dem, "source", "terrain-tiles"),
           "lines": out}
    with open(a.out, "w") as fh:
        json.dump(doc, fh, separators=(",", ":"))
    import os
    print(f"\nwrote {a.out}  ({os.path.getsize(a.out)/1024:.0f} KB)")
    print("Send me that file and I will draw it behind the track.")


if __name__ == "__main__":
    main()
