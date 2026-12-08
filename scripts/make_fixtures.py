"""One-off: writes tiny fixture PNGs for the test bundle (no Pillow needed)."""
import os
import struct
import zlib

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "StickreateTests", "Fixtures")


def png(path, width, height, pixel):
    raw = b""
    for y in range(height):
        raw += b"\x00"
        for x in range(width):
            raw += bytes(pixel(x, y))
    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(data)


os.makedirs(OUT, exist_ok=True)

# Transparent center dot on a solid square: exercises the alpha path.
def alpha(x, y):
    cx, cy = 32, 32
    inside = (x - cx) ** 2 + (y - cy) ** 2 <= 20 ** 2
    return (220, 40, 40, 255) if inside else (0, 0, 0, 0)

png(os.path.join(OUT, "alpha-circle.png"), 64, 64, alpha)

# Opaque 2x2-color image: exercises decode/crop without alpha.
def opaque(x, y):
    return (255, 255, 255, 255) if (x < 16 or y < 16) else (30, 30, 30, 255)

png(os.path.join(OUT, "opaque-grid.png"), 32, 32, opaque)

print(os.listdir(OUT))
