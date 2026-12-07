#!/usr/bin/env python3
"""Generate extension icons (rounded blue square, white lightning bolt) with the stdlib only."""
import struct, zlib, sys, os

BLUE = (0x0A, 0x6C, 0xFF)
BOLT = [(0.57, 0.14), (0.27, 0.54), (0.46, 0.54), (0.40, 0.86), (0.74, 0.43), (0.54, 0.43), (0.66, 0.14)]

def inside_poly(x, y, poly):
    c = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]; xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c

def in_round_rect(x, y, r=0.22):
    cx = min(max(x, r), 1 - r); cy = min(max(y, r), 1 - r)
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r

def render(size, ss=4):
    rows = []
    for py in range(size):
        row = bytearray([0])
        for px in range(size):
            a = b = 0
            for sy in range(ss):
                for sx in range(ss):
                    x = (px + (sx + .5) / ss) / size; y = (py + (sy + .5) / ss) / size
                    if in_round_rect(x, y):
                        a += 1
                        if inside_poly(x, y, BOLT): b += 1
            n = ss * ss
            alpha = a / n
            if a == 0:
                row += bytes([0, 0, 0, 0]); continue
            w = b / a  # white fraction among covered samples
            col = [round(BLUE[i] * (1 - w) + 255 * w) for i in range(3)]
            row += bytes(col + [round(255 * alpha)])
        rows.append(bytes(row))
    raw = b''.join(rows)
    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))

out = sys.argv[1]
for s in (16, 32, 48, 128):
    with open(os.path.join(out, f'icon{s}.png'), 'wb') as f:
        f.write(render(s))
