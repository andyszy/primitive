#!/usr/bin/env python3
"""Primitive's icon: the Phoenician letter aleph (U+10900), mirrored to point right.

Phoenician ran right to left, so the real glyph's chevron points left. Early Greek scribes
mirrored letters when the writing direction flipped, and this icon does the same: the chevron
points right, like an arrow going forward, with the aleph's slanted stroke crossing both arms.

The glyph is drawn from geometric strokes (not typeset), with a signed-distance renderer in
Python's standard library, so every size is rendered natively with clean antialiasing and small
sizes get slightly heavier strokes. `sips` isn't needed; `iconutil` packs the .icns.

    python3 App/Resources/make_icon.py [A|B|C|D|E]  # build (E by default) AppIcon.icns, Chrome icons, menu bar icons
    python3 App/Resources/make_icon.py --sheet     # variants/*.png and icon-variants.png

Variants:
    A  white aleph on the Primitive blue gradient
    B  dark ink aleph pressed into warm limestone
    C  cream aleph on terracotta, an ancient pigment palette
    D  cream aleph on a graphite keycap: a launcher you drive from the keyboard
    E  white aleph on international orange, the site's color (the shipping icon)
"""
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CHROME_ICONS = os.path.join(ROOT, "Chrome", "extension", "icons")

# macOS icon grid: the rounded square is 824/1024 of the canvas, centred.
BODY_FRAC = 824 / 1024
SQUIRCLE_N = 5.0  # superellipse exponent, close to Apple's continuous corners


# ---------------------------------------------------------------- glyph geometry

# The mirrored aleph in its own units (y down), from Noto Sans Phoenician's U+10900, flipped
# horizontally and opened up a little so the chevron reads as an arrow at 16 px.
APEX = (0.97, 0.50)
UPPER_END = (0.14, 0.03)
LOWER_END = (0.06, 0.85)
CROSS_TOP = (0.57, 0.00)
CROSS_BOTTOM = (0.41, 1.00)
MITER_LIMIT = 2.2  # how far the arrow's tip may run past the apex, in half-widths


def _norm(v):
    l = math.hypot(*v)
    return (v[0] / l, v[1] / l)


def _intersect(p, d, q, e):
    """Intersection of the lines p + t*d and q + s*e."""
    den = d[0] * e[1] - d[1] * e[0]
    t = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / den
    return (p[0] + t * d[0], p[1] + t * d[1])


def chevron_poly(e1, a, e2, h, miter_limit):
    d0 = _norm((a[0] - e1[0], a[1] - e1[1]))
    d1 = _norm((e2[0] - a[0], e2[1] - a[1]))
    n0 = (-d0[1], d0[0])
    n1 = (-d1[1], d1[0])
    sides = []
    for s in (1, -1):
        p = (e1[0] + s * h * n0[0], e1[1] + s * h * n0[1])
        q = (e2[0] + s * h * n1[0], e2[1] + s * h * n1[1])
        x = _intersect(p, d0, q, d1)
        sides.append((p, x, q))
    # The miter point on the outside of the bend (away from d1 - d0) is the tip; clip it.
    turn = (d1[0] - d0[0], d1[1] - d0[1])
    far = min(range(2), key=lambda i: (sides[i][1][0] - a[0]) * turn[0] + (sides[i][1][1] - a[1]) * turn[1])
    p, x, q = sides[far]
    b = _norm((x[0] - a[0], x[1] - a[1]))
    if math.hypot(x[0] - a[0], x[1] - a[1]) > miter_limit * h:
        c = (a[0] + b[0] * miter_limit * h, a[1] + b[1] * miter_limit * h)
        perp = (-b[1], b[0])
        outer = [_intersect(p, d0, c, perp), _intersect(q, d1, c, perp)]
    else:
        outer = [x]
    pf, _, qf = sides[far]
    pn, xn, qn = sides[1 - far]
    return [pf] + outer + [qf, qn, xn, pn]


def bar_poly(t, b, h):
    d = _norm((b[0] - t[0], b[1] - t[1]))
    n = (-d[1] * h, d[0] * h)
    return [(t[0] + n[0], t[1] + n[1]), (b[0] + n[0], b[1] + n[1]),
            (b[0] - n[0], b[1] - n[1]), (t[0] - n[0], t[1] - n[1])]


def glyph_polys(cx, cy, height, weight):
    """Aleph polygons in pixel space, `height` px tall (stroke centrelines), centred optically
    on (cx, cy). `weight` is the stroke width as a fraction of `height`."""
    h = weight * height / 2
    pts = [APEX, UPPER_END, LOWER_END, CROSS_TOP, CROSS_BOTTOM]
    pts = [(x * height, y * height) for x, y in pts]
    polys = [chevron_poly(pts[1], pts[0], pts[2], h, MITER_LIMIT), bar_poly(pts[3], pts[4], h)]
    # Optical centre: the ink's centroid, pulled a little toward the bounding-box centre so the
    # arrow's tip doesn't crowd the right edge.
    xs = [x for p in polys for x, _ in p]
    ys = [y for p in polys for _, y in p]
    bx, by = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
    gx, gy = ink_centroid(polys, min(xs), min(ys), max(xs), max(ys))
    ox = 0.5 * gx + 0.5 * bx
    oy = 0.5 * gy + 0.5 * by
    return [[(x - ox + cx, y - oy + cy) for x, y in p] for p in polys]


def ink_centroid(polys, x0, y0, x1, y1, n=80):
    sx = sy = c = 0
    for j in range(n):
        y = y0 + (j + 0.5) / n * (y1 - y0)
        for i in range(n):
            x = x0 + (i + 0.5) / n * (x1 - x0)
            if any(inside_poly(x, y, p) for p in polys):
                sx += x
                sy += y
                c += 1
    return sx / c, sy / c


# ---------------------------------------------------------------- distance fields

def clamp01(v):
    return 0.0 if v < 0 else 1.0 if v > 1 else v


def inside_poly(x, y, poly):
    c = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c


class Shape:
    """Union of polygons with a signed distance (px, negative inside)."""

    def __init__(self, polys):
        self.polys = polys
        self.edges = []
        for p in polys:
            es = []
            for i in range(len(p)):
                ax, ay = p[i]
                bx, by = p[(i + 1) % len(p)]
                dx, dy = bx - ax, by - ay
                es.append((ax, ay, dx, dy, 1.0 / (dx * dx + dy * dy)))
            self.edges.append(es)
        xs = [x for p in polys for x, _ in p]
        ys = [y for p in polys for _, y in p]
        self.bbox = (min(xs), min(ys), max(xs), max(ys))

    def dist(self, x, y):
        best = 1e9
        for poly, es in zip(self.polys, self.edges):
            d2 = 1e18
            for ax, ay, dx, dy, inv in es:
                t = ((x - ax) * dx + (y - ay) * dy) * inv
                t = 0.0 if t < 0 else 1.0 if t > 1 else t
                ex = x - ax - t * dx
                ey = y - ay - t * dy
                e = ex * ex + ey * ey
                if e < d2:
                    d2 = e
            d = math.sqrt(d2)
            if inside_poly(x, y, poly):
                d = -d
            if d < best:
                best = d
        return best


def squircle_dist(x, y, cx, cy, half):
    u = abs(x - cx) / half
    v = abs(y - cy) / half
    return (((u ** SQUIRCLE_N + v ** SQUIRCLE_N) ** (1 / SQUIRCLE_N)) - 1) * half


def hash_noise(ix, iy):
    n = (ix * 374761393 + iy * 668265263) & 0xFFFFFFFF
    n = ((n ^ (n >> 13)) * 1274126177) & 0xFFFFFFFF
    return ((n ^ (n >> 16)) & 0xFFFF) / 65535.0 - 0.5


def hexrgb(s):
    s = s.lstrip("#")
    return tuple(int(s[i:i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    return tuple(a[i] + (b[i] - a[i]) * t for i in range(3))


# ---------------------------------------------------------------- variants

VARIANTS = {
    "A": dict(
        desc="white aleph on the Primitive blue gradient",
        top=hexrgb("0A6CFF"), bottom=hexrgb("004FDB"),
        ink=(255, 255, 255), weight=0.140, height=0.52,
        glyph_shadow=0.20, sheen=0.06,
    ),
    "B": dict(
        desc="dark ink aleph pressed into warm limestone",
        top=hexrgb("EFE6D4"), bottom=hexrgb("D8C9AE"),
        ink=hexrgb("2A231E"), weight=0.145, height=0.52,
        carved=True, grain=5.0, sheen=0.0,
    ),
    "C": dict(
        desc="cream aleph on terracotta",
        top=hexrgb("CF6A3F"), bottom=hexrgb("A8462A"),
        ink=hexrgb("F7EAD3"), weight=0.140, height=0.52,
        glyph_shadow=0.22, grain=3.0, sheen=0.04,
    ),
    "E": dict(
        desc="white aleph on international orange",
        top=hexrgb("FF5F1F"), bottom=hexrgb("EA4300"),
        ink=(255, 255, 255), weight=0.140, height=0.52,
        glyph_shadow=0.20, sheen=0.05,
    ),
    "D": dict(
        desc="cream aleph on a graphite keycap",
        top=hexrgb("2B2D33"), bottom=hexrgb("16171A"),
        key_top=hexrgb("3E4149"), key_bottom=hexrgb("2C2E34"),
        ink=hexrgb("F4EFE6"), weight=0.140, height=0.44,
        keycap=True, glyph_shadow=0.30, sheen=0.0,
    ),
}


def small_boost(px):
    """Extra stroke weight for tiny renders, where antialiasing thins strokes."""
    if px <= 16:
        return 1.30
    if px <= 32:
        return 1.15
    if px <= 64:
        return 1.05
    return 1.0


def render(size, key, full_bleed=False):
    """RGBA bytes for variant `key` at `size` px. `full_bleed` drops the macOS margin and
    shadow (for the Chrome extension's icons)."""
    v = VARIANTS[key]
    s = size
    if full_bleed:
        body = s * 0.98
    else:
        body = s * BODY_FRAC
    half = body / 2
    cx = cy = s / 2
    top_y = cy - half

    # Keycap: an inset key top, nudged up, sitting in a darker skirt.
    if v.get("keycap"):
        k_half = half * 0.84
        k_cx, k_cy = cx, cy - half * 0.04
    gcx, gcy = (k_cx, k_cy) if v.get("keycap") else (cx, cy)

    boost = small_boost(body)
    glyph = Shape(glyph_polys(gcx, gcy, v["height"] * body, v["weight"] * boost))
    gx0, gy0, gx1, gy1 = glyph.bbox

    shadow_off = 0.012 * body
    shadow_blur = max(0.03 * body, 0.6)
    gpad = shadow_blur + shadow_off + 2
    body_sh_off = 0.012 * s
    body_sh_blur = max(0.028 * s, 0.8)
    grain = v.get("grain", 0) if size >= 256 else 0
    carve = max(0.006 * body, 0.5)

    out = bytearray(s * s * 4)
    for py in range(s):
        y = py + 0.5
        t = clamp01((y - top_y) / body)
        base_row = mix(v["top"], v["bottom"], t)
        for px in range(s):
            x = px + 0.5
            bd = squircle_dist(x, y, cx, cy, half)
            cover = clamp01(0.5 - bd)
            i = (py * s + px) * 4
            if cover <= 0:
                if full_bleed:
                    continue
                sd = squircle_dist(x, y - body_sh_off, cx, cy, half)
                a = 0.30 * clamp01(1 - max(sd, 0) / body_sh_blur) ** 2
                if a > 0.002:
                    out[i + 3] = round(255 * a)
                continue
            r, g, b = base_row
            if v.get("sheen"):
                # A soft light from the top left.
                l = v["sheen"] * clamp01(1 - math.hypot(x - (cx - half * 0.5), y - (cy - half * 0.9)) / body)
                r, g, b = r + (255 - r) * l, g + (255 - g) * l, b + (255 - b) * l
            if grain:
                n = grain * hash_noise(px, py)
                r, g, b = r + n, g + n, b + n
            if v.get("keycap"):
                kd = squircle_dist(x, y, k_cx, k_cy, k_half)
                # Soft shadow of the key top on the skirt.
                ks = squircle_dist(x, y - 0.02 * body, k_cx, k_cy, k_half)
                sh = 0.45 * clamp01(1 - max(ks, 0) / (0.05 * body)) ** 2
                r, g, b = r * (1 - sh), g * (1 - sh), b * (1 - sh)
                kc = clamp01(0.5 - kd)
                if kc > 0:
                    kt = clamp01((y - (k_cy - k_half)) / (2 * k_half))
                    kr, kg, kb = mix(v["key_top"], v["key_bottom"], kt)
                    # Thin highlight along the key top's upper edge.
                    rim = clamp01(1 - abs(kd + 0.006 * body) / max(0.006 * body, 0.5)) * clamp01(1 - kt * 2.2)
                    kr, kg, kb = kr + 40 * rim, kg + 40 * rim, kb + 40 * rim
                    r, g, b = r + (kr - r) * kc, g + (kg - g) * kc, b + (kb - b) * kc
            if gx0 - gpad <= x <= gx1 + gpad and gy0 - gpad <= y <= gy1 + gpad:
                d = glyph.dist(x, y)
                if v.get("carved"):
                    # Pressed in: light catches the lower edge, shade along the upper edge.
                    hl = clamp01(0.5 - glyph.dist(x, y - carve)) * clamp01(0.5 + d)
                    r, g, b = r + (255 - r) * 0.55 * hl, g + (255 - g) * 0.55 * hl, b + (255 - b) * 0.55 * hl
                elif v.get("glyph_shadow"):
                    sd = glyph.dist(x, y - shadow_off)
                    sh = v["glyph_shadow"] * clamp01(1 - max(sd, 0) / shadow_blur) ** 2
                    r, g, b = r * (1 - sh), g * (1 - sh), b * (1 - sh)
                w = clamp01(0.5 - d)
                ink = v["ink"]
                r, g, b = r + (ink[0] - r) * w, g + (ink[1] - g) * w, b + (ink[2] - b) * w
            out[i] = max(0, min(255, round(r)))
            out[i + 1] = max(0, min(255, round(g)))
            out[i + 2] = max(0, min(255, round(b)))
            if full_bleed or cover >= 1:
                out[i + 3] = round(255 * cover)
            else:
                # Blend the edge pixel over the body's own shadow.
                sd = squircle_dist(x, y - body_sh_off, cx, cy, half)
                sa = 0.30 * clamp01(1 - max(sd, 0) / body_sh_blur) ** 2
                a = cover + sa * (1 - cover)
                f = cover / a if a else 0
                for k in range(3):
                    out[i + k] = round(out[i + k] * f)
                out[i + 3] = round(255 * a)
    return out


def render_template(size):
    """Black-on-transparent aleph for the menu bar, `size` px square."""
    height = size * 0.80
    weight = 0.15 if size <= 18 else 0.135
    glyph = Shape(glyph_polys(size / 2, size / 2, height, weight))
    out = bytearray(size * size * 4)
    for py in range(size):
        for px in range(size):
            a = clamp01(0.5 - glyph.dist(px + 0.5, py + 0.5))
            out[(py * size + px) * 4 + 3] = round(255 * a)
    return out


# ---------------------------------------------------------------- PNG output

def png_bytes(w, h, rgba):
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    stride = w * 4
    raw = b"".join(b"\0" + bytes(rgba[y * stride:(y + 1) * stride]) for y in range(h))
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))


def write_png(path, w, h, rgba):
    with open(path, "wb") as f:
        f.write(png_bytes(w, h, rgba))


def paste(canvas, cw, img, iw, ih, ox, oy, scale=1):
    """Alpha-composite img onto an opaque canvas at (ox, oy), optionally nearest-neighbour scaled."""
    for y in range(ih * scale):
        for x in range(iw * scale):
            j = ((y // scale) * iw + x // scale) * 4
            a = img[j + 3] / 255
            if a == 0:
                continue
            i = ((oy + y) * cw + ox + x) * 4
            for k in range(3):
                # Icons are stored with straight (unpremultiplied) colour.
                canvas[i + k] = round(img[j + k] * a + canvas[i + k] * (1 - a))


def fill(canvas, cw, x0, y0, x1, y1, rgb):
    for y in range(y0, y1):
        for x in range(x0, x1):
            i = (y * cw + x) * 4
            canvas[i:i + 4] = bytes((*rgb, 255))


# ---------------------------------------------------------------- outputs

def build_icns(key, out):
    work = tempfile.mkdtemp(prefix="primitive-icon-")
    try:
        iconset = os.path.join(work, "AppIcon.iconset")
        os.mkdir(iconset)
        cache = {}
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = points * scale
                if px not in cache:
                    cache[px] = render(px, key)
                name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
                write_png(os.path.join(iconset, name), px, px, cache[px])
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
        print(out)
    finally:
        shutil.rmtree(work, ignore_errors=True)


CHROME_GLYPH = hexrgb("F04A00")  # the site's international orange


def render_glyph(size, rgb, fill_frac):
    """A bare coloured aleph on transparent, `size` px square, no container."""
    height = size * fill_frac
    weight = 0.16 if size <= 18 else 0.14
    glyph = Shape(glyph_polys(size / 2, size / 2, height, weight))
    out = bytearray(size * size * 4)
    for py in range(size):
        for px in range(size):
            a = clamp01(0.5 - glyph.dist(px + 0.5, py + 0.5))
            i = (py * size + px) * 4
            out[i:i + 4] = bytes((*rgb, round(255 * a)))
    return out


def build_chrome(key=None):
    """The Chrome helper's icons: the bare aleph, so it sits quietly in Chrome's toolbar.
    The 128 px one keeps Chrome Web Store's suggested 16 px margin."""
    for s in (16, 32, 48, 128):
        path = os.path.join(CHROME_ICONS, f"icon{s}.png")
        write_png(path, s, s, render_glyph(s, CHROME_GLYPH, 0.72 if s == 128 else 0.88))
        print(path)


def build_menubar():
    for name, s in (("MenuBarIcon.png", 18), ("MenuBarIcon@2x.png", 36)):
        path = os.path.join(HERE, name)
        write_png(path, s, s, render_template(s))
        print(path)


def build_sheet():
    vdir = os.path.join(HERE, "variants")
    os.makedirs(vdir, exist_ok=True)
    keys = sorted(VARIANTS)
    col, gap = 512, 40
    small_h = 150
    w = gap + len(keys) * (col + gap)
    h = gap + col + gap + small_h + small_h + gap
    canvas = bytearray(w * h * 4)
    fill(canvas, w, 0, 0, w, h, (236, 236, 238))
    band_y = gap + col + gap + small_h
    fill(canvas, w, 0, band_y, w, h, (30, 30, 32))
    for n, key in enumerate(keys):
        big = render(1024, key)
        write_png(os.path.join(vdir, f"{key}.png"), 1024, 1024, big)
        print(os.path.join(vdir, f"{key}.png"))
        x0 = gap + n * (col + gap)
        paste(canvas, w, render(512, key), 512, 512, x0, gap)
        i32, i16 = render(32, key), render(16, key)
        m = render_template(36) if n == 0 else None
        for row, by in enumerate((gap + col + gap, band_y)):
            y = by + 20
            paste(canvas, w, i32, 32, 32, x0, y + 46)        # actual 32 px
            paste(canvas, w, i16, 16, 16, x0 + 48, y + 54)   # actual 16 px
            paste(canvas, w, i32, 32, 32, x0 + 90, y, 4)     # 32 px blown up 4x
            paste(canvas, w, i16, 16, 16, x0 + 240, y + 32, 4)  # 16 px blown up 4x
        if m:
            # The menu bar template, in black on the light band, at @2x and blown up.
            t18 = render_template(18)
            paste(canvas, w, m, 36, 36, x0 + 340, gap + col + gap + 20 + 44)
            paste(canvas, w, t18, 18, 18, x0 + 390, gap + col + gap + 20 + 53)
    path = os.path.join(HERE, "icon-variants.png")
    write_png(path, w, h, canvas)
    print(path)


def main():
    args = sys.argv[1:]
    if "--sheet" in args:
        build_sheet()
        return
    key = (args[0] if args else "E").upper()
    if key not in VARIANTS:
        sys.exit(f"unknown variant {key!r}; choose from {', '.join(sorted(VARIANTS))}")
    build_icns(key, os.path.join(HERE, "AppIcon.icns"))
    build_chrome(key)
    build_menubar()


if __name__ == "__main__":
    main()
