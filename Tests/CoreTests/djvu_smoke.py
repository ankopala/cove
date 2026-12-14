"""Check the bundled DjVu decoder using the pinned source archive's documents."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

DOC = Path(__file__).resolve().parents[2] / "build/djvu/djvulibre-3.5.30.1/doc"


def standalone(data):
    # Keep the self-contained background, dropping the shared foreground dictionary.
    start = data.index(b"DJVUINFO")
    end = start + int.from_bytes(data[start-4:start], "big")
    pos = start + 4
    body = b"DJVU"
    while pos < end:
        size = int.from_bytes(data[pos+4:pos+8], "big")
        stop = pos + 8 + size + size % 2
        if data[pos:pos+4] in (b"INFO", b"BG44"):
            body += data[pos:stop]
        pos = stop
    return b"AT&TFORM" + struct.pack(">I", len(body)) + body


def pixels(path):
    bmp = path.with_suffix(".bmp")
    subprocess.check_output(["sips", "-s", "format", "bmp", path, "--out", bmp])
    data = bmp.read_bytes()
    offset, width, height, depth = struct.unpack_from("<I4xii2xH", data, 10)
    assert depth == 24
    stride = (width * 3 + 3) & ~3
    rows = [data[offset+y*stride:offset+y*stride+width*3] for y in range(abs(height))]
    return rows if height < 0 else rows[::-1]


def test(cove, root):
    def run(*args):
        return subprocess.check_output([cove, *args], text=True, timeout=20)

    book = DOC / "lizard2007.djvu"
    assert "2 page(s)" in run("--core-smoke-test", book)
    page = root / "单页.DJV"
    page.write_bytes(standalone(book.read_bytes()))
    assert "1 page(s)" in run("--core-smoke-test", page)
    png = root / "page.png"
    run("--core-render-test", page, png, "2")
    assert struct.unpack(">II", png.read_bytes()[16:24]) == (1224, 1584)
    for angle in (0, 90, 180, 270):
        run("--core-render-test", book, png, str(1), str(angle))
        rows = pixels(png)
        if angle == 0:
            assert (len(rows[0]), len(rows)) == (612 * 3, 792)
            assert min(map(min, rows)) < 50
            reference = rows
            continue
        # Compare a grid of pixels under the expected clockwise transform.
        delta = []
        for y in range(0, 792, 4):
            for x in range(0, 612, 4):
                a, b = {90: (791-y, x), 180: (611-x, 791-y), 270: (y, 611-x)}[angle]
                delta.append(abs(reference[y][x*3] - rows[b][a*3]))
        assert sum(delta) / len(delta) < 3, (angle, sum(delta) / len(delta))
    run("--scheduler-smoke-test", DOC / "djvu3spec.djvu")
    for bad in (b"invalid", book.read_bytes()[:27]):
        page.write_bytes(bad)
        result = subprocess.run([cove, "--core-smoke-test", page], capture_output=True, timeout=5)
        assert result.returncode == 1, result
    print("DjVu single page, bundle, scale, rotations, workers and invalid input passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        test(Path(sys.argv[1]).resolve(), Path(folder))
