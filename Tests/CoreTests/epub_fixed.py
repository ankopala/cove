"""Check EPUB 3 fixed canvases and spine overrides alongside flowing text."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from djvu_smoke import pixels
from epub_images import book as image_book, blue_bounds
from format_smoke import epub, png


def test(cove, root):
    book, out = root / "fixed.epub", root / "page.png"
    panel = '<img style="width:100%" src="panel.png"/>'
    viewport = "width=200, height=100"

    def make(body=panel, meta=viewport, fixed=True, override="", style="", tail="", fixed_tail=False):
        epub(book, body, None)
        with ZipFile(book) as src:
            files = {name: src.read(name).decode() for name in src.namelist()}
        opf = files["book.opf"]
        if fixed:
            opf = opf.replace("</metadata>", '<meta property="rendition:layout"> pre-paginated </meta></metadata>')
        opf = opf.replace('idref="a"', f'idref="a" properties="page-spread-left {override}"')
        mode = "pre-paginated" if fixed_tail else "reflowable"
        files["book.opf"] = opf.replace('idref="b"', f'idref="b" properties="rendition:layout-{mode}"')
        for name, content in (("a.xhtml", meta), ("b.xhtml", "width=800,height=900")):
            head = f'<meta name="viewport" content="{content}"/>'
            if name == "a.xhtml":
                head += f'<style>body {{margin:0; padding:0; {style}}}</style>'
            files[name] = files[name].replace("</head>", head + "</head>")
        files["b.xhtml"] = files["b.xhtml"].replace("</body>", tail + "</body>")
        with ZipFile(book, "w") as dst:
            for name, data in files.items():
                dst.writestr(name, data)
            dst.writestr("panel.png", png(200))

    def render(size=(420, 595), page=1, scale=1, rotation=0, expected=(200, 100)):
        result = subprocess.check_output([cove, "--core-render-test", book, out, str(scale),
                                          str(rotation), *map(str, size), str(page)], text=True, timeout=15)
        rows = pixels(out)
        actual = len(rows[0]) // 3, len(rows)
        assert actual == expected, (actual, expected, result)
        return rows, int(re.search(r"pages=(\d+)", result)[1])

    make()
    original, count = render()
    assert count == 2
    assert all(row == b"\xff\x80\x40" * 200 for row in original), [row[:3] for row in original[::10]]
    assert render((240, 240))[0] == original
    render(scale=2, expected=(400, 200))
    render(rotation=90, expected=(100, 200))
    render(page=2, expected=(420, 595))

    make(body='<img src="panel.png"/>')
    assert render()[0] == original
    for spine in ("png", "svg"):
        image_book(book, "metadata", "cover.svg", spine, fixed=True)
        rows, count = render()
        assert count == 1 and blue_bounds(rows) == (200, 100), (spine, count, blue_bounds(rows))

    make(meta="initial-scale=1; HEIGHT = 100 , width = 200", fixed=False,
         override="rendition:layout-pre-paginated")
    assert render()[0] == original
    make(fixed=False)
    render(expected=(420, 595))
    for bad in ("width=device-width,height=100", "width=200", "width=0,height=100",
                "width=999999,height=100", "min-width=200,height=100"):
        make(meta=bad)
        render(expected=(420, 595))

    make(body="FixedCanvas" + "<p>overflow</p>" * 25, tail="<p>flowing text</p>" * 60)
    narrow = render((240, 240))
    wide = render((600, 720))
    assert narrow[0] == wide[0] and narrow[1] > wide[1] > 2
    render((240, 240), page=2, expected=(240, 240))
    for word in ("FixedCanvas", "海湾终章"):
        result = subprocess.check_output([cove, "--core-search-test", book, word], text=True, timeout=15)
        assert "found 1 match(es)" in result, result
        subprocess.check_output([cove, "--core-selection-test", book, word], timeout=15)
    make(body="纵排", style="writing-mode:vertical-rl")
    render()

    # Reflowing chapter one moves the fixed page to a new page number.
    make(body="<p>Opening chapter</p>" * 80, fixed=False, fixed_tail=True,
         tail="<p>Second line</p><p>FixedMarker</p>")
    result = subprocess.check_output([cove, "--core-epub-anchor-test", book, "FixedMarker"],
                                     text=True, timeout=40)
    assert len(set(re.findall(r"page (\d+) of", result))) > 1, result


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(sys.argv[1], Path(tmp))
    print("Fixed and mixed EPUB layout passed")
