"""Check horizontal and vertical ruby placement and the underlying searchable text."""
from pathlib import Path
import subprocess
import sys
import tempfile

from djvu_smoke import pixels
from epub_vertical import make_vertical
from format_smoke import epub


def test(cove, root):
    path, image = root / "ruby.epub", root / "ruby.png"

    def render(body, query=None, size=18):
        epub(path, f'<p style="font-size:{size}pt">{body}</p>', None)
        for command in ("--core-search-test", "--core-selection-test") if query else ():
            subprocess.run([cove, command, path, query], check=True, timeout=15)
        subprocess.run([cove, "--core-render-test", path, image, "2"], check=True, timeout=15)
        return [i for i, row in enumerate(pixels(image)) if min(row) < 220], image.read_bytes()

    for size in (12, 24):
        plain, _ = render("漢字", size=size)
        ruby = render("<ruby>漢<rt>かん</rt>字<rt>じ</rt></ruby>", size=size)
        rows, _ = ruby
        split = len(rows) - len(plain)
        assert 0 < split < len(plain) and rows[split] - rows[split-1] > 1
        assert rows[-1] - rows[split] == plain[-1] - plain[0]
        result = subprocess.run([cove, "--core-search-test", path, "かん"], text=True,
                                capture_output=True, timeout=15)
        assert result.returncode != 0 and "no matches" in result.stderr
        assert ruby == render("<ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp>字<rt>じ</rt></ruby>",
                              "漢字", size)
        assert ruby == render("<ruby><rb>漢</rb><rt>かん</rt><rb>字</rb><rt>じ</rt></ruby>", size=size)
        assert ruby != render("<ruby>漢<rt>kan</rt>字<rt>zi</rt></ruby>", size=size)
    render("读<ruby>重庆<rt>chóng qìng</rt></ruby>故事", "读重庆故事")
    render("<ruby>水田</ruby>", "水田")
    render("山" * 13 + "<ruby>重庆<rt>chóng qìng</rt></ruby>故事", "重庆故事", 24)
    render("<ruby>水<rt><span>水音</span></rt></ruby>", "水水音")
    render("<ruby>水<rt>水音</rt>火</ruby>", "水水音火")
    def bands(mode, css="", body="<ruby>田<rt>た</rt></ruby>", linked=False):
        make_vertical(path, f"body{{writing-mode:{mode};font-size:24pt}}" + css, body, linked)
        subprocess.check_output([cove, "--core-render-test", path, image, "2"], timeout=15)
        rows = pixels(image)
        lines = rows if mode == "horizontal-tb" else zip(*(r[2::3] for r in rows))
        ink = [i for i, line in enumerate(lines) if min(line) < 220]
        starts = [ink[0]] + [b for a, b in zip(ink, ink[1:]) if b - a > 2]
        ends = [a for a, b in zip(ink, ink[1:]) if b - a > 2] + [ink[-1]]
        return [end - start + 1 for start, end in zip(starts, ends)]

    for mode in ("horizontal-tb", "vertical-rl", "vertical-lr"):
        base, = bands(mode, body="田")
        over = bands(mode)
        under = bands(mode, "body{ruby-position:under}", linked=True)
        # Compare physical positions independently of column progression.
        for widths, first in [(over, mode == "horizontal-tb"), (under, mode != "horizontal-tb")]:
            reading, main = widths if first else widths[::-1]
            assert reading < main * 0.7 and abs(main - base) <= 1, (mode, widths)
        assert bands(mode, "body{ruby-position:under}ruby{ruby-position:over}") == over
        assert bands(mode, "ruby{-webkit-ruby-position:after}") == under
        assert bands(mode, "ruby{-epub-ruby-position:before}") == over
        # Opposite readings share a line. The next line must clear both.
        widths = bands(mode, body='<ruby>田<rt>た</rt></ruby><ruby style="ruby-position:under">'
                                 '京<rt>きょう</rt></ruby><br/>東京都')
        if mode == "vertical-rl":
            widths.reverse()
        left, main, right, adjacent = widths
        assert max(left, right) < base * 0.7 and min(main, adjacent) >= base, (mode, widths)
        subprocess.run([cove, "--core-selection-test", path, "田京"], check=True, timeout=15)
        result = subprocess.run([cove, "--core-search-test", path, "きょう"], text=True,
                                capture_output=True, timeout=15)
        assert result.returncode != 0 and "no matches" in result.stderr
    print("EPUB horizontal and vertical ruby, placement, fallback, search and copy passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(sys.argv[1], Path(directory))
