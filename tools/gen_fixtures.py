"""Writes the PNG files that tests/image.flow reads. Run: python3 tools/gen_fixtures.py

Every file holds the same 16 by 12 pattern, stored a different way, so one check covers them:
red = x * 16, green = y * 20, blue = (x + y) * 8, and alpha where the format has it.
"""
import struct
import zlib
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / 'tests' / 'fixtures'
W, H = 16, 12


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else b if pb <= pc else c


def filtered(rows, bpp, kinds):
    out, before = b'', bytes(len(rows[0]))
    for y, row in enumerate(rows):
        kind = kinds[y % len(kinds)]
        line = bytearray()
        for i, v in enumerate(row):
            a = row[i - bpp] if i >= bpp else 0
            b = before[i]
            c = before[i - bpp] if i >= bpp else 0
            line.append((v - (0, a, b, (a + b) // 2, paeth(a, b, c))[kind]) & 255)
        out += bytes([kind]) + bytes(line)
        before = row
    return out


def png(name, depth, color, rows, bpp, kinds=(0, 1, 2, 3, 4), extra=b'', packer=None):
    raw = filtered(rows, bpp, kinds)
    packed = packer(raw) if packer else zlib.compress(raw, 9)
    head = struct.pack('>IIBBBBB', W, H, depth, color, 0, 0, 0)
    (OUT / name).write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', head) + extra + chunk(b'IDAT', packed) + chunk(b'IEND', b''))


def fixed(raw):
    packer = zlib.compressobj(9, zlib.DEFLATED, 15, 9, zlib.Z_FIXED)
    return packer.compress(raw) + packer.flush()


def tone(x, y):
    return x * 16, y * 20, (x + y) * 8


OUT.mkdir(exist_ok=True)
rgb = [bytes(v for x in range(W) for v in tone(x, y)) for y in range(H)]
rgba = [bytes(v for x in range(W) for v in (*tone(x, y), 255 if x < 8 else 128)) for y in range(H)]
png('rgb.png', 8, 2, rgb, 3)
png('rgba.png', 8, 6, rgba, 4)
png('rgb_fixed.png', 8, 2, rgb, 3, packer=fixed)
png('rgb_stored.png', 8, 2, rgb, 3, packer=lambda raw: zlib.compress(raw, 0))
png('rgb16.png', 16, 2, [bytes(b for x in range(W) for v in tone(x, y) for b in (v, v)) for y in range(H)], 6)
png('gray.png', 8, 0, [bytes(x * 16 for x in range(W)) for y in range(H)], 1)
png('gray_alpha.png', 8, 4, [bytes(v for x in range(W) for v in (x * 16, 255 if x < 8 else 128)) for y in range(H)], 2)
# A palette of 16 colors at 4 bits: the color of a pixel is tone(x, 0).
palette = b''.join(bytes(tone(i, 0)) for i in range(16))
packed = [bytes((x << 4) | (x + 1) for x in range(0, W, 2)) for y in range(H)]
png('palette4.png', 4, 3, packed, 1, extra=chunk(b'PLTE', palette) + chunk(b'tRNS', bytes([255] * 8 + [128] * 8)))
# One bit gray: columns go dark, light, dark, light.
png('gray1.png', 1, 0, [bytes([0b01010101, 0b01010101]) for y in range(H)], 1)
print(sorted(p.name for p in OUT.glob('*.png')))
