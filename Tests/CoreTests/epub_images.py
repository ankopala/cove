"""Check XHTML and external SVG image paths at two render scales."""
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from djvu_smoke import pixels
from format_smoke import png


def book(path, src, svg_name, spine="page", width=200, fixed=False):
    layout = '<meta property="rendition:layout">pre-paginated</meta>' if fixed else ""
    svg = """<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
        width="200" height="100" viewBox="0 0 200 100">
        <image width="200" height="100" xlink:href="art/blue%20panel.png"/>
        </svg>"""
    if src == "inline":
        body = svg.replace("art/blue%20panel.png", "../plates/art/blue%20panel.png?v=1#panel")
    elif src == "metadata":
        body = "<p>Chapter one</p>"
    else:
        size = "100%" if width != 200 else "160px"
        body = f'<img src="{src}" alt="panel" style="width:{size};height:auto"/>'
    with ZipFile(path, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", """<container version="1.0"
            xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
            <rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/>
            </rootfiles></container>""")
        z.writestr("OPS/book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf"
            version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">cove-images</dc:identifier><dc:title>Images</dc:title>
            <dc:language>en</dc:language><meta property="dcterms:modified">2026-12-24T00:00:00Z</meta>
            {layout}</metadata><manifest>
            <item id="page" href="text/page.xhtml" media-type="application/xhtml+xml"/>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="svg" href="plates/{svg_name}" media-type="image/svg+xml" properties="cover-image"/>
            <item id="png" href="plates/art/blue%20panel.png" media-type="image/png"/>
            </manifest><spine><itemref idref="{spine}"/></spine></package>""")
        z.writestr("OPS/nav.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"
            xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
            <body><nav epub:type="toc"><ol><li><a href="text/page.xhtml">Page</a></li></ol></nav></body></html>""")
        z.writestr("OPS/text/page.xhtml", f"""<html xmlns="http://www.w3.org/1999/xhtml">
            <head><title>Page</title></head><body>{body}</body></html>""")
        z.writestr("OPS/plates/" + svg_name, svg)
        z.writestr("OPS/plates/art/blue panel.png", png(width))


def blue_bounds(rows):
    # sips returns BGR. Ignore interpolation at the edge of the panel.
    spans = [sum(row[i] > 200 and row[i+2] < 120 for i in range(0, len(row), 3))
             for row in rows]
    return max(spans), sum(n > 0 for n in spans)


def test(cove, root):
    failures = []
    for name, src, svg_name in [
        ("body", "../plates/art/blue%20panel.png", "cover.svg"),
        ("query", "../plates/art/blue%20panel.png?v=1#panel", "cover.svg"),
        ("cover", "../plates/cover.svg", "cover.svg"),
        ("uppercase", "../plates/COVER.SVG", "COVER.SVG"),
    ]:
        path = root / (name + ".epub")
        book(path, src, svg_name)
        widths = []
        for scale in (1, 2):
            out = path.with_suffix(".png")
            subprocess.check_output([cove, "--core-render-test", path, out, str(scale)], timeout=30)
            w, h = blue_bounds(pixels(out))
            if w <= 40 or abs(w - 2*h) > 6:
                failures.append((name, scale, w, h))
            widths.append(w)
        assert abs(widths[1] - 2*widths[0]) <= 4, (name, widths)
    assert not failures, failures

    for name, src, spine, width in [
        ("inline", "inline", "page", 200),
        ("svg-spine", "metadata", "svg", 200),
        ("png-spine", "metadata", "png", 200),
        ("long", "../plates/art/blue%20panel.png", "page", 10),
        ("wide", "../plates/art/blue%20panel.png", "page", 1000),
        ("metadata", "metadata", "page", 200),
    ]:
        path = root / (name + ".epub")
        book(path, src, "cover.svg", spine, width)
        for w, h in [(420, 595), (240, 360)]:
            out = path.with_suffix(".png")
            result = subprocess.check_output(
                [cove, "--core-render-test", path, out, "1", "0", str(w), str(h)],
                text=True, timeout=30)
            assert "(pages=1)" in result, (name, result)
            rows = pixels(out)
            assert len(rows) == h and len(rows[0]) == w * 3
            x, y = blue_bounds(rows)
            if name == "metadata":
                # Cover metadata alone must not shift the first chapter.
                assert not x and min(map(min, rows)) < 100
            else:
                assert x > 10 and y > 10 and abs(x * 100 - y * width) <= 2 * max(100, width), (name, x, y)
                if name == "long":
                    assert h / 2 < y < h
                if name == "wide":
                    assert w / 2 < x < w
    print("EPUB image paths, inline SVG, image chapters and narrow layouts passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        test(Path(sys.argv[1]).resolve(), Path(folder))
