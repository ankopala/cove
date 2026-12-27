"""Check MathML geometry and searchable glyphs in synthetic EPUB 3 chapters."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from djvu_smoke import pixels
from format_smoke import epub


def test(cove, root):
    book, out = root / "math.epub", root / "page.png"
    threshold = bytes(int(v < 180) for v in range(256))

    def render(expr, attrs="", before="", after=""):
        epub(book, f'{before}<math xmlns="http://www.w3.org/1998/Math/MathML" '
                   f'{attrs}>{expr}</math>{after}', None)
        subprocess.check_output([cove, "--core-render-test", book, out, "3", "0",
                                 "240", "240"], timeout=20)
        rows = pixels(out)
        return [(y, run.start(), run.end()) for y, row in enumerate(rows)
                for run in re.finditer(b"\x01+", row[::3].translate(threshold))]

    def search(word):
        result = subprocess.check_output([cove, "--core-search-test", book, word],
                                         text=True, timeout=20)
        assert "found 1 match(es)" in result, result

    x = "<mi>x</mi>"
    frac = "<mfrac><mn>111</mn><mn>222</mn></mfrac>"
    runs = render(frac)
    bar, left, right = max(runs, key=lambda r: r[2] - r[1])
    assert right - left > 45 and runs[0][0] + 15 < bar < runs[-1][0] - 15
    search("111")
    search("222")
    assert render(f"<semantics>{frac}<annotation>duplicate</annotation></semantics>") == runs

    root_runs = render(f"<msqrt>{x}</msqrt>")
    assert root_runs[0][2] - root_runs[0][1] >= 20
    assert root_runs[-1][0] - root_runs[0][0] > 30
    for tag, indices in (("msup", "<mn>2</mn>"), ("msub", "<mn>1</mn>"),
                         ("msubsup", "<mn>1</mn><mn>2</mn>")):
        runs = render(f"<{tag}>{x}{indices}</{tag}>")
        start = min(a for _, a, _ in runs)
        base = [y for y, a, _ in runs if a < start + 18]
        script = [y for y, a, _ in runs if a >= start + 18]
        assert (min(script) < min(base) - 4) == (tag != "msub"), tag
        assert (max(script) > max(base) + 4) == (tag != "msup"), tag

    centered = render(f"<msqrt>{frac}</msqrt>", 'display="block"')
    mid = (min(a for _, a, _ in centered) + max(b for _, _, b in centered)) / 2
    assert abs(mid - 360) < 15, mid
    runs = render(frac, before="H", after="H")
    left, right = min(a for _, a, _ in runs), max(b for _, _, b in runs)
    outer = [y for y, a, b in runs if a < left + 25 or b > right - 25]
    assert min(outer) > runs[0][0] + 5 and max(outer) < runs[-1][0] - 5
    for expr in ("<mfrac><mi>fallback</mi></mfrac>", "<mtable><mi>fallback</mi></mtable>",
                 "<mrow>" * 30 + "<mi>fallback</mi>" + "</mrow>" * 30):
        render(expr)
        search("fallback")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(sys.argv[1], Path(tmp))
    print("EPUB MathML passed")
