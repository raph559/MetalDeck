"""MetalDeck's logo as the app icon: a white M with a Steam-blue ball ringed in black, on black, after DroidDeck's.

Drawn here as PNGs at build time, since the build machine has no SVG renderer. iOS rounds the icon's corners itself,
so the logo's black disc becomes the square's background.

    python3 tools/icon.py OUT.png [SIZE]     # one PNG to look at
"""

from pathlib import Path
import struct
import sys
import zlib

# On a 512 x 512 canvas.
M_OUTLINE = [(96, 84), (190, 84), (256, 178), (322, 84), (416, 84), (416, 428), (326, 428), (326, 250),
             (256, 330), (186, 250), (186, 428), (96, 428)]
RING, BALL = 112, 86
WHITE, BLACK, BLUE = (255, 255, 255), (0, 0, 0), (0x1A, 0x9F, 0xFF)
SAMPLES = 4  # per pixel side

# iPhone icons: CFBundleIconFiles names AppIcon60x60, iOS picks @2x or @3x.
ICONS = {"AppIcon60x60@2x.png": 120, "AppIcon60x60@3x.png": 180}


def m_spans(y):
    """The x ranges inside the M on the line y (even-odd rule)."""
    crossings = []
    for (x0, y0), (x1, y1) in zip(M_OUTLINE, M_OUTLINE[1:] + M_OUTLINE[:1]):
        if (y0 <= y) != (y1 <= y):
            crossings.append(x0 + (y - y0) * (x1 - x0) / (y1 - y0))
    crossings.sort()
    return list(zip(crossings[::2], crossings[1::2]))


def colour(x, y, spans):
    distance = (x - 256) ** 2 + (y - 256) ** 2
    if distance < BALL * BALL:
        return BLUE
    if distance < RING * RING:
        return BLACK
    return WHITE if any(a <= x < b for a, b in spans) else BLACK


def render(size):
    scale = 512 / (size * SAMPLES)
    rows = []
    for py in range(size):
        sums = [[0, 0, 0] for _ in range(size)]
        for sy in range(SAMPLES):
            y = (py * SAMPLES + sy + 0.5) * scale
            spans = m_spans(y)
            for px in range(size):
                total = sums[px]
                for sx in range(SAMPLES):
                    r, g, b = colour((px * SAMPLES + sx + 0.5) * scale, y, spans)
                    total[0] += r
                    total[1] += g
                    total[2] += b
        n = SAMPLES * SAMPLES
        rows.append(bytes([0] + [round(c / n) for pixel in sums for c in pixel]))
    return png(size, b"".join(rows))


def png(size, raw):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    header = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)  # 8-bit RGB, opaque as iOS wants
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def write_icons(app):
    for name, size in ICONS.items():
        (Path(app) / name).write_bytes(render(size))


if __name__ == "__main__":
    Path(sys.argv[1]).write_bytes(render(int(sys.argv[2]) if len(sys.argv) > 2 else 180))
