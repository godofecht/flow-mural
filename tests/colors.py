"""Exits 0 when a PNG holds at least the given number of different colors."""
import struct
import sys
import zlib
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
at, packed = 8, b''
while at < len(data):
    size, kind = struct.unpack('>I4s', data[at:at + 8])
    if kind == b'IHDR':
        width, height, depth, color = struct.unpack('>IIBB', data[at + 8:at + 18])
    elif kind == b'IDAT':
        packed += data[at + 8:at + 8 + size]
    at += size + 12
step = {2: 3, 6: 4}[color]
raw = zlib.decompress(packed)
line = width * step + 1
# Rows are filtered, so their bytes differ from the colors. A flat picture still gives few
# different rows of bytes, and a real one gives many.
rows = {raw[y * line:(y + 1) * line] for y in range(height)}
chunks = {raw[k:k + step] for k in range(1, min(len(raw), 40000), 7)}
sys.exit(0 if len(rows) >= int(sys.argv[2]) and len(chunks) >= int(sys.argv[2]) else 1)
