"""Exercise EPUB 2 NCX and EPUB 3 navigation through the built reader."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile


def make_book(path, version="3.0", nav="nav", ncx=None, kind="toc", notes=False, typography=False,
              progression=None):
    with ZipFile(path, "w") as book:
        book.writestr("mimetype", "application/epub+zip")
        book.writestr("META-INF/container.xml", """<container version="1.0"
          xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
          <rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/>
          </rootfiles></container>""")
        manifest = ""
        spine = ""
        if nav:
            properties = "nav" if nav == "missing" else nav
            manifest += f'<item id="nav" href="nav/index.xhtml" media-type="application/xhtml+xml" properties="{properties}"/>'
            if nav != "missing":
                book.writestr("OPS/nav/index.xhtml", f"""<html xmlns="http://www.w3.org/1999/xhtml"
                  xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body>
                  <nav epub:type="landmarks"><ol><li><a href="../a.xhtml">Ignore</a></li></ol></nav>
                  <nav epub:type="{kind}"><ol><li><span>第一卷</span><ol>
                  <li><a href="../a.xhtml">开篇</a></li>
                  <li><a href="../text/part%202.xhtml#end">终章</a></li>
                  </ol></li></ol></nav></body></html>""")
        if ncx:
            spine = 'toc="ncx"'
            manifest += '<item id="ncx" href="book.ncx" media-type="application/x-dtbncx+xml"/>'
            if ncx != "missing":
                book.writestr("OPS/book.ncx", """<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
                  <navMap><navPoint id="legacy"><navLabel><text>Legacy</text></navLabel>
                  <content src="a.xhtml"/></navPoint></navMap></ncx>""")
        if progression is not None:
            spine += f' page-progression-direction="{progression}"'
        book.writestr("OPS/book.opf", f"""<package xmlns="http://www.idpf.org/2007/opf"
          version="{version}" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:identifier id="id">cove</dc:identifier><dc:title>Cove</dc:title><dc:language>zh</dc:language>
          </metadata><manifest>{manifest}<item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
          <item id="b" href="text/part%202.xhtml" media-type="application/xhtml+xml"/>
          </manifest><spine {spine}><itemref idref="a"/><itemref idref="b"/></spine></package>""")
        first, last = '<p id="end">Start</p>', '<p id="end">Final chapter</p>'
        if notes:
            first = """<p id="end" class="sample">Start<br/>Second</p>
              <p id="ref"><a epub:type="noteref" href="#local">Local</a>
              <a epub:type="noteref" href="text/part%202.xhtml#note">Next</a></p>
              <aside epub:type="footnote" id="local"><p>Local note</p></aside>"""
            paragraph = "<p>" + "海边的冬天，潮水缓缓退去。Cove reader. " * 5 + "</p>"
            last += paragraph * 21 + "<p>锚点所在段落</p>" + paragraph * 12 + """
              <aside epub:type="footnote" id="note"><p>Note
              <a href="../a.xhtml#ref">Return</a></p></aside>"""
        if typography:
            # Each line fits ten ideographs. Straddle a line break with each test case.
            first = '<div xml:lang="zh-Hant">' + "".join(
                "<p>" + "甲" * 10 + mark + "乙乙</p>" for mark in "，。！？、》」】·・"
            ) + "</div>"
            first += '<div lang="zh-CN">' + "".join(
                "<p>" + "甲" * 9 + mark + "乙乙</p>" for mark in ["《", "（", "「", "“", "——"]
            ) + "<p>" + "甲" * 9 + "<span>…</span>…乙乙</p></div>"
            first += '<p lang="zh"><span lang="en">' + "甲" * 10 + "·乙乙</span></p>"
            last = '<p class="sample">一二三四五六七八九十天地玄黄宇宙洪荒</p>'
        for name, body in [("a.xhtml", first), ("text/part 2.xhtml", last)]:
            style = ""
            if notes and name == "a.xhtml":
                style = """<style>@page { margin: 19pt } body { margin: 0 }
                  p.sample { font-size: 12pt; line-height: 140%; margin: 0 }</style>"""
            if typography:
                style = """<style>@page { margin: 0 } body, p { margin: 0; text-align: left }
                  p.sample { text-indent: 1.5em }</style>"""
            book.writestr("OPS/" + name, f"""<html xmlns="http://www.w3.org/1999/xhtml"
              xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Chapter</title>{style}</head><body>{body}</body></html>""")


def test_notes(cove, root):
    path = root / "notes.epub"
    make_book(path, notes=True)
    result = subprocess.run([cove, "--core-links-json", path], check=True,
                            capture_output=True, text=True, timeout=10)
    links = json.loads(result.stdout)
    assert len(links) == 3 and all(x["positioned"] for x in links), links
    targets = {x["uri"].split("#")[-1]: x for x in links}
    local, note, ref = targets["local"], targets["note"], targets["ref"]
    assert local["source"] == local["page"] == note["source"] == ref["page"] == 0, links
    assert local["y"] > ref["y"] > 0, links
    # The note is several pages into chapter two. Falling back to its start is incorrect.
    assert note["page"] == ref["source"] > 1 and note["y"] > 0, links
    audit = subprocess.check_output([cove, "--core-epub-audit", path], text=True, timeout=20)
    assert "Back and Forward after reflow: 2 linked pages" in audit, audit
    for marker in ["锚点所在段落", "Return"]:
        subprocess.run([cove, "--core-epub-anchor-test", path, marker], check=True, timeout=20)


def test_note_boundaries(cove, root):
    from format_smoke import epub, png

    path = root / "boundaries.epub"
    count = 180
    for style in ("raised", "image", "space"):
        refs = []
        for i in range(count):
            if style == "raised":
                ref = f'<a id="r{i}"></a><a href="#n{i}"><sup>Ref</sup></a>'
            elif style == "image":
                ref = f'<a id="r{i}" href="#n{i}"><img src="icon.png" width="12"/></a>'
            else:
                ref = ('正文' * 16 + f'<span style="vertical-align:super;font-size:75%">\n'
                       f'<a id="r{i}" href="#n{i}">[{i}]</a></span>')
            refs.append(ref)
        notes = ''.join(f'<p><a id="n{i}" href="#r{i}">Back</a></p>' for i in range(count))
        epub(path, '<p style="line-height:98%">' + '<br/>'.join(refs) + '</p>' + notes +
             '<p><a href="missing.xhtml#note">Broken</a></p>', None)
        if style == "image":
            with ZipFile(path, "a") as archive:
                archive.writestr("icon.png", png(100))
        for layout in ([], ["narrow"]):
            links = json.loads(subprocess.check_output([cove, "--core-links-json", path, *layout], timeout=20))
            missing = [link for link in links if "missing.xhtml" in link["uri"]]
            assert len(missing) == 1 and missing[0]["page"] == -1 and missing[0]["y"] is None, missing
            targets = {link["uri"].split("#")[-1]: link for link in links if link["positioned"]}
            assert len(targets) == count * 2, (style, len(targets))
            for i in range(count):
                note, back = targets[f"n{i}"], targets[f"r{i}"]
                assert note["page"] == back["source"] and back["page"] == note["source"], (style, note, back)
                assert abs(note["sourceY"] - back["y"]) < 20, (style, note, back)
    print("EPUB raised, image and wrapped footnote references passed.")


def test(cove, root):
    test_note_boundaries(cove, root)
    cases = [
        ("basic", {}, "toc"),
        ("rtl", dict(progression="rtl"), "toc"),
        ("ltr", dict(progression="ltr"), "toc"),
        ("tokens", dict(nav="scripted nav svg"), "toc"),
        ("semantics", dict(kind="frontmatter toc"), "toc"),
        ("both", dict(ncx=True), "toc"),
        ("broken-ncx", dict(ncx="missing"), "toc"),
        ("fallback", dict(nav="missing", ncx=True), "legacy"),
        ("epub2", dict(version="2.0", nav=None, ncx=True), "legacy"),
        ("no-nav", dict(nav="missing"), "empty"),
        ("no-ncx", dict(version="2.0", nav=None, ncx="missing"), "empty"),
        ("legacy-first", dict(version="2.0", ncx=True), "legacy"),
        ("missing-toc", dict(kind="landmarks", ncx=True), "legacy"),
        ("not-token", dict(nav="navigation", ncx=True), "legacy"),
    ]
    failures = []
    for label, options, expected in cases:
        path = root / (label + ".epub")
        make_book(path, **options)
        result = subprocess.run([cove, "--core-outline-json", path], capture_output=True, text=True, timeout=10)
        try:
            assert result.returncode == 0, result.stderr
            items = json.loads(result.stdout)
            if expected == "toc":
                assert len(items) == 1 and items[0]["title"] == "第一卷", items
                assert [(x["title"], x["page"]) for x in items[0]["children"]] == [("开篇", 0), ("终章", 1)], items
            elif expected == "legacy":
                assert len(items) == 1 and items[0]["title"] == "Legacy" and items[0]["page"] == 0, items
            else:
                assert items == [], items
            subprocess.run([cove, "--core-search-test", path, "Final chapter"], check=True,
                           capture_output=True, timeout=10)
            assert "unknown epub version" not in result.stderr, result.stderr
        except (AssertionError, subprocess.CalledProcessError) as error:
            failures.append(f"{label}: {error}")
    if failures:
        raise SystemExit("\n".join(failures))
    test_notes(cove, root)
    print("EPUB same-page notes, cross-chapter notes and backlinks passed.")
    print(f"EPUB navigation and final chapter search passed for {len(cases)} books.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(Path(sys.argv[1]).resolve(), Path(directory))
