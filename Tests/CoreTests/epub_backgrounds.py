"""Pixel checks for single-layer backgrounds and paragraph-leading floats."""
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from djvu_smoke import pixels
from format_smoke import epub, png


def render(cove, root, body, width=300, css=None):
    base, book = root / "base.epub", root / "sample.epub"
    epub(base, body, None)
    with ZipFile(base) as src, ZipFile(book, "w") as dst:
        for name in src.namelist():
            data = src.read(name)
            if css and name == "a.xhtml":
                data = data.replace(b"</head>", b'<link rel="stylesheet" href="styles/main.css"/></head>')
            dst.writestr(name, data)
        if css:
            dst.writestr("styles/main.css", css)
        dst.writestr("art/blue tile.png", png(200))
        dst.writestr("art/stripe.svg", """<svg xmlns="http://www.w3.org/2000/svg"
            width="40" height="20" viewBox="0 0 40 20">
            <rect width="40" height="20" fill="#ff0000"/>
            <rect width="20" height="20" fill="#4080ff"/></svg>""")
    out = root / "page.png"
    subprocess.check_output([cove, "--core-render-test", book, out, "1", "0",
                             str(width), "480"], timeout=30)
    return pixels(out)


def points(rows, blue):
    for y, row in enumerate(rows):
        for i in range(0, len(row), 3):
            match = (row[i] > 210 and row[i+2] < 120) if blue else max(row[i:i+3]) < 160
            if match:
                yield i // 3, y


def bounds(rows):
    x, y = zip(*points(rows, True))
    return min(x), min(y), max(x)+1, max(y)+1


def test(cove, root):
    url = "url(art/blue%20tile.png)"
    def block(rule, css=None):
        return render(cove, root, f'<div style="padding:40pt;{rule}">A</div>', css=css)

    def pattern(mode):
        return block(f"background:{url} center / 40pt 20pt {mode}")

    center = pattern("no-repeat")
    x, y, r, b = bounds(center)
    assert r-x == 40 and abs(b-y-20) <= 1 and x+r == 300
    assert center == block("","div {background-image:url(../art/blue%20tile.png?v=1);"
                             "background-position:center;background-size:40pt 20pt;background-repeat:no-repeat}")
    l, t, right, bottom = bounds(pattern("repeat"))
    assert l < x and right > r and t < y and bottom > b
    assert bounds(pattern("repeat-x")) == (l, y, right, b)
    assert bounds(pattern("repeat-y")) == (x, t, r, bottom)
    assert bounds(block(f"background:{url} right bottom / 40pt 20pt no-repeat"))[2:] == (right, bottom)
    assert bounds(block(f"background:{url} center / cover no-repeat")) == (l, t, right, bottom)
    cx, cy, cr, cb = bounds(block(f"background:{url} center / contain no-repeat"))
    assert l < cx < cr < right and abs((cr-cx) - 2*(cb-cy)) <= 3
    assert block(f"background-image:{url};background:red") == block("background:red")
    assert block(f"background:{url};background-image:none") == block("")
    stripes = block("background:url(art/stripe.svg) left top / 40pt 20pt repeat")
    for row in (stripes[t+5], stripes[bottom-5]):
        for i in range(l+1, right-1):
            bgr = row[3*i:3*i+3]
            assert min(bgr) < 140, ("gap", i, bgr)
            if (i-l) % 20 not in (0, 19):
                assert (bgr[0] > bgr[2]) == ((i-l) % 40 < 20), ("phase", i, bgr)
    cell = render(cove, root, f'<table><tr><td style="padding:30pt;background:{url} '
                  'center / 40pt 20pt no-repeat">A</td></tr></table>')
    x, y, r, b = bounds(cell)
    assert abs(r-x-40) <= 1 and abs(b-y-20) <= 1
    for width in (240, 420):
        for side in ("left", "right"):
            image = f'<img style="width:80pt;float:{side};margin:4pt" src="art/blue%20tile.png"/>'
            rows = render(cove, root, '<div>' + image + 'word ' * 80 + '</div>', width)
            x, y, r, b = bounds(rows)
            assert (r-x, b-y) == (80, 40)
            ink = list(points(rows, False))
            beside = [i for i, j in ink if y <= j < b]
            below = [i for i, j in ink if j > b + 8]
            if side == "left":
                assert min(beside) >= r + 2 and min(below) < r
            else:
                assert max(beside) <= x - 2 and max(below) > x
            short = render(cove, root, '<div>' + image + 'Hi</div><div>Next paragraph</div>', width)
            assert max(j for _, j in points(short, False)) > bounds(short)[3]
    # An image taking the entire line leaves no space for wrapping.
    full = '<div><img style="width:100%;float:left" src="art/blue%20tile.png"/>Next</div>'
    assert render(cove, root, full, 240) == render(cove, root, full.replace("float:left", "float:none"), 240)
    print("EPUB background paths, tiling, sizing and paragraph floats passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        test(Path(sys.argv[1]).resolve(), Path(folder))
