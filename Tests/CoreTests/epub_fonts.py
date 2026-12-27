"""Compare rendered glyphs for embedded fonts and language-specific Han fallback."""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from format_smoke import epub


FONT = Path(__file__).resolve().parents[2] / "third_party/mupdf/resources/fonts/noto/NotoSans-Regular.otf"
HAN = "骨直令返道海角雪"
LATIN = "Cove WiMi 123"
SOURCE = 'url("../fonts/Cove%20Sans.otf") format("opentype")'


def make_book(path, body, language, source, family, mode=None):
    base = BytesIO()
    epub(base, body, None)
    with ZipFile(base) as template, ZipFile(path, "w") as book:
        for item in template.namelist():
            data = template.read(item).decode()
            if item == "book.opf":
                data = data.replace("<dc:language>zh", "<dc:language>" + language)
                if source:
                    data = data.replace("</manifest>", '''
                      <item id="css" href="styles/read.css" media-type="text/css"/>
                      <item id="face" href="fonts/Cove%20Sans.otf" media-type="font/otf"/>
                      </manifest>''')
            if item == "a.xhtml" and mode:
                data = data.replace("<body>", f'<body style="writing-mode:{mode}">')
            if item in ("a.xhtml", "b.xhtml") and source:
                data = data.replace("</head>", '<link rel="stylesheet" href="styles/read.css"/></head>')
            book.writestr(item, data)
        if source:
            book.write(FONT, "fonts/Cove Sans.otf")
            book.writestr("styles/read.css", f'''@font-face {{ font-family: CoveTest; src: {source}; }}
                body {{ font-family: {family}, serif; }}''')


def test(cove, root):
    path, image = root / "font.epub", root / "page.png"

    def render(body, language="zh", source=None, family="CoveTest", query=None, mode=None):
        make_book(path, body, language, source, family, mode)

        def run(*args):
            result = subprocess.run([cove, *args], capture_output=True, text=True, timeout=15)
            if result.returncode:
                raise AssertionError(f"{args[0]} failed for {body}: {result.stderr}")

        if query:
            run("--core-search-test", path, query)
            run("--core-selection-test", path, query)
        run("--core-render-test", path, image, "2")
        return image.read_bytes()

    failures = []

    def check(condition, case):
        if not condition:
            failures.append(case)

    latin = f"<p>{LATIN}</p>"
    default = render(latin)
    embedded = render(latin, source=SOURCE)
    check(embedded != default, "embedded OTF ignored")
    check(render(latin, source=SOURCE, family="covetest") == embedded, "case-insensitive family")
    for first in ['local("Absent")', 'url("../missing.otf")', 'url("../a.xhtml")']:
        check(render(latin, source=first + ", " + SOURCE) == embedded, "alternate after " + first)
    check(render(latin, source='url("../missing.otf")') == default, "missing font fallback")

    # Both chapters link the same stylesheet. Only the first should attempt
    # the missing font, and the second source must still supply the glyphs.
    make_book(path, latin, "zh", 'url("../missing.otf"), ' + SOURCE, "CoveTest")
    result = subprocess.run([cove, "--core-render-test", path, image, "2"],
                            capture_output=True, text=True, timeout=15, check=True)
    check(result.stderr.count("cannot load font-face: ../missing.otf") == 1, result.stderr)
    check(image.read_bytes() == embedded, "missing source suppressed alternate font")

    def tagged(language):
        return f'<p lang="{language}">{HAN}</p>'

    simple = render(tagged("zh-Hans"))
    traditional = render(tagged("zh-Hant"))
    check(simple != traditional, "SC and TC glyphs are indistinguishable")
    for tag, expected in [("zh-CN", simple), ("zh-SG", simple), ("zh-Hans-CN", simple),
                          ("zh-TW", traditional), ("zh-HK", traditional), ("ZH-hant-HK", traditional),
                          ("zh-Hant-CN", traditional), ("zh-Hans-TW", simple)]:
        check(render(tagged(tag)) == expected, "paragraph " + tag)
        check(render(f"<p>{HAN}</p>", language=tag) == expected, "package " + tag)
    check(render(tagged("zh-Hans"), source=SOURCE, query=HAN) == simple, "missing Han glyph fallback")
    mixed = f'<p lang="zh-Hans">{HAN}<span xml:lang="zh-Hant">{HAN}</span>{HAN}</p>'
    inherited = f'<p>{HAN}<span lang="zh-TW">{HAN}</span>{HAN}</p>'
    expected = render(mixed, source=SOURCE)
    check(expected != render(tagged("zh-Hans").replace(HAN, HAN * 3), source=SOURCE), "inline override")
    check(render(inherited, language="zh-CN", source=SOURCE, query=HAN) == expected, "mixed inheritance")
    check(render(tagged("zh-TW"), language="zh-CN") == traditional, "paragraph overrides package")
    bilingual = '<p lang="zh-CN">Cove 简体阅读<span lang="zh-TW">繁體閱讀</span> Cove</p>'
    rendered = render(bilingual, source=SOURCE, query="繁體閱讀")
    check(rendered != render(bilingual), "embedded Latin in mixed paragraph")
    check(render(bilingual, source='url("../missing.otf"), ' + SOURCE, query="简体阅读") == rendered,
          "mixed paragraph fallback source")
    for mode in ("vertical-rl", "vertical-lr"):
        def label(text):
            return f'<span style="writing-mode:horizontal-tb">{text}</span>'

        # An embedded face on only the middle run must affect the ink without
        # changing the font of the surrounding letters.
        inner = '<span style="font-family:CoveTest">iM</span>'
        mixed_label = render(label("W" + inner + "i26"), source=SOURCE, family="serif",
                             query="WiMi26", mode=mode)
        check(mixed_label != render(label("WiMi26"), source=SOURCE, family="serif", mode=mode),
              "embedded face missing from horizontal run " + mode)
        check(mixed_label != render(label("WiMi26"), source=SOURCE, mode=mode),
              "embedded face leaked across run boundaries " + mode)
        check(mixed_label == render(label('W<span style="font-family:CoveTest">i</span>'
                                          '<span style="font-family:CoveTest">M</span>i26'),
                                    source=SOURCE, family="serif", mode=mode),
              "adjacent runs changed embedded glyph placement " + mode)
        quoted = "甲“外‘内’文”乙"
        expected = render("甲「外『内』文」乙", mode=mode)
        check(render(quoted, source=SOURCE, query=quoted, mode=mode) == expected,
              "vertical quotes with embedded Latin font " + mode)
    if failures:
        raise SystemExit("Failed: " + ", ".join(failures))
    print("EPUB embedded OTF, alternate sources, missing glyphs and mixed SC/TC fallback passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(Path(sys.argv[1]).resolve(), Path(directory))
