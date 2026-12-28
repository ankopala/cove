"""Pack the original PNG renditions into one macOS ICNS resource."""
from pathlib import Path
import struct
import sys


def chunk(kind, data):
    return struct.pack(">4sI", kind, len(data) + 8) + data


def build(directory):
    parts = []
    for size, regular, retina in [(16, b"icp4", b"ic11"), (32, b"icp5", b"ic12"),
                                  (128, b"ic07", b"ic13"), (256, b"ic08", b"ic14"),
                                  (512, b"ic09", b"ic10")]:
        for tag, suffix, pixels in [(regular, "", size), (retina, "@2x", size * 2)]:
            path = directory / f"icon_{size}x{size}{suffix}.png"
            data = path.read_bytes()
            if not data.startswith(b"\x89PNG\r\n\x1a\n") or struct.unpack_from(">II", data, 16) != (pixels, pixels):
                raise ValueError(f"Invalid icon rendition: {path}")
            parts.append(chunk(tag, data))
    return chunk(b"icns", b"".join(parts))


if __name__ == "__main__":
    Path(sys.argv[2]).write_bytes(build(Path(sys.argv[1])))
