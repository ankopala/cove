"""Exercise Cove's document paths without starting an AppKit session."""
import argparse
from pathlib import Path
import re
import struct
import subprocess
import tempfile
from zipfile import ZipFile
import zlib


def png(width):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    header = struct.pack(">IIBBBBB", width, 100, 8, 2, 0, 0, 0)
    pixels = (b"\0" + b"\x40\x80\xff" * width) * 100
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def epub(path, body, font):
    with ZipFile(path, "w") as book:
        book.writestr("mimetype", "application/epub+zip")
        book.writestr("META-INF/container.xml", """<container version="1.0"
          xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
          <rootfile full-path="book.opf" media-type="application/oebps-package+xml"/>
          </rootfiles></container>""")
        style = manifest = ""
        if font:
            book.write(font, "face.woff2")
            manifest = '<item id="face" href="face.woff2" media-type="font/woff2"/>'
            style = """<style>@font-face {font-family: CoveTest; src: url(face.woff2);}
                       body {font-family: CoveTest;}</style>"""
        book.writestr("book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf"
          version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:identifier id="id">cove</dc:identifier><dc:title>Cove</dc:title>
          <dc:language>zh</dc:language></metadata><manifest>{manifest}
          <item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
          <item id="b" href="b.xhtml" media-type="application/xhtml+xml"/>
          <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
          </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>""")
        nav = '''<nav xmlns:epub="http://www.idpf.org/2007/ops" epub:type="toc"><ol>
                 <li><a href="a.xhtml">Start</a></li><li><a href="b.xhtml">End</a></li></ol></nav>'''
        for name, content in [("nav", nav), ("a", body), ("b", "<p>海湾终章</p>")]:
            book.writestr(name + ".xhtml", f"""<html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>Cove</title>{style}</head><body>{content}</body></html>""")


def test(cove, root, font):
    def run(*args):
        return subprocess.check_output([cove, *args], text=True)

    comic = root / "pages.cbz"
    with ZipFile(comic, "w") as archive:
        archive.writestr("10.png", png(200))
        archive.writestr("2.png", png(100))
        archive.writestr("notes.txt", "Not a page")
    info = run("--core-smoke-test", comic)
    assert "2 page(s)" in info, info
    run("--core-render-test", comic, root / "first.png")
    width, height = struct.unpack(">II", (root / "first.png").read_bytes()[16:24])
    assert width == height, "Expected natural page ordering"
    run("--scheduler-smoke-test", comic)
    print(info.strip())

    body = "<p>Cove reading test with multiple pages.</p>" * 80
    fiction = root / "中文.fb2"
    fiction.write_text(f'''<?xml version="1.0" encoding="utf-8"?>
      <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
      <body><section>{body}<p>海湾终章</p></section></body></FictionBook>''', encoding="utf-8")
    book = root / "中文.epub"
    epub(book, body, None)
    for path in (book, fiction):
        info = run("--core-smoke-test", path)
        print(info.strip())
        assert int(re.search(r"(\d+) page", info)[1]) > 1 and "420.0×595.0" in info, info
        run("--scheduler-smoke-test", path)
        run("--search-smoke-test", path, "海湾终章")
        result = run("--core-search-test", path, "海湾终章", root / "hit.png")
        assert "1 match(es)" in result, result
    if font:
        run("--core-render-test", book, root / "plain.png")
        embedded = root / "embedded.epub"
        epub(embedded, body, font)
        run("--core-render-test", embedded, root / "font.png")
        assert (root / "plain.png").read_bytes() != (root / "font.png").read_bytes(), "Font did not affect rendering"
        print("Embedded WOFF2 changed page rendering.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("cove", type=Path)
    parser.add_argument("--font", type=Path, help="Distinctive Latin WOFF2 font for optional rendering check")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        test(options.cove.resolve(), Path(directory), options.font)
