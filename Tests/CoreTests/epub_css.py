"""Compare CSS variants against equivalent reference layouts in Cove."""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from format_smoke import epub, png
from djvu_smoke import pixels
from epub_images import blue_bounds


def test(cove, root):
    def render(style, width=420, image=False):
        book = root / "styles.epub"
        out = root / "styles.png"
        content = '<img src="panel.png" style="' + style + '"/>' if image else "Text"
        css = "" if image else style
        epub(book, f'<div style="padding:8pt;{css}">{content}</div><p>Caption</p>', None)
        if image:
            with ZipFile(book, "a") as z:
                z.writestr("panel.png", png(200))
        subprocess.check_output([cove, "--core-render-test", book, out, "1", "0",
                                 str(width), "480"], timeout=20)
        return pixels(out)

    # Isolate stylesheet matching from the color parser with a direct reference.
    def selectors(rule):
        book, out = root / "selectors.epub", root / "selectors.png"
        base = BytesIO()
        epub(base, """
            <div xmlns:epub="http://www.idpf.org/2007/ops">
              <p>Before</p><span id="logo">Logo</span><i>Between</i>
              <p class="pagebreaks pagebreak" epub:type="pagebreaks pagebreak">One</p>
              <p class="pagebreak" epub:type="pagebreak">Two</p>
              <div><p type="pagebreak">Nested</p></div>
            </div><p>Outside</p>""", None)
        with ZipFile(base) as template, ZipFile(book, "w") as target:
            for name in template.namelist():
                data = template.read(name)
                if name == "a.xhtml":
                    css = f"<style>{rule} {{background-color:#c2e0ff}}</style>"
                    data = data.replace(b"</head>", css.encode() + b"</head>")
                target.writestr(name, data)
        result = subprocess.run([cove, "--core-render-test", book, out], capture_output=True,
                                text=True, timeout=15, check=True)
        assert "syntax error" not in result.stderr, (rule, result.stderr)
        return pixels(out)

    expected = selectors("#logo + i + p, #logo + i + p + p")
    assert expected != selectors(".nothing")
    for rule in ("#logo~p", "#logo ~ p", 'p[epub|type~="pagebreak"]', "p[epub|type]", ".pagebreak"):
        assert selectors(rule) == expected, rule
    assert selectors('p[epub|type="pagebreak"]') == selectors("#logo + i + p + p")

    failures = []
    plain = render("")
    for name, actual, expected in [
        ("alpha", "background:rgba(255,0,0,0.5)", "background:#ff000080"),
        ("percent", "background:rgba(100%,0%,0%,50%)", "background:#ff000080"),
        ("modern", "background:rgb(0 128 255 / 50%)", "background:#0080ff80"),
        ("background", "background:no-repeat center #ff0000", "background-color:red"),
        ("border", "border:6pt solid rgb(255,0,0)", "border:6pt solid #ff0000"),
        ("left", "border-left:6pt solid rgba(0,0,255,.5)", "border-left:6pt solid #0000ff80"),
        ("opaque", "background:rgba(255,0,0,1)", "background:red"),
        ("color-last", "background:url(missing.png) no-repeat rgb(0 128 255)", "background:#0080ff"),
        ("clamp", "background:rgb(300,-1,0)", "background:red"),
    ]:
        reference = render(expected)
        assert reference != plain, name
        if render(actual) != reference:
            failures.append(name)

    assert render("background:rgba(0,0,0,0)") == plain
    # A translucent solid border should only be composited once at the corners.
    rows = render("border:8pt solid rgba(255,0,0,.5)")
    red = [row[i] for row in rows for i in range(0, len(row), 3)
           if row[i+2] > 245 and row[i] < 180]
    if not red or not 124 <= min(red) <= 130:
        failures.append(("border corners", min(red) if red else None))

    for width in (240, 420):
        for rule, ref in [
            ("max-width:50%", "width:50%"),
            ("max-height:40pt", "width:80pt"),
            ("max-height:40pt;max-width:60pt", "width:60pt"),
            ("max-width:none", "width:100%"),
            ("max-width:90pt;max-height:60pt", "width:90pt"),
            ("max-width:120%", "width:100%"),
        ]:
            actual = render("width:100%;height:auto;" + rule, width, True)
            expected = render(ref, width, True)
            assert blue_bounds(expected)[0] > 40
            if actual != expected:
                failures.append((width, rule, blue_bounds(actual), blue_bounds(expected)))
    assert not failures, failures
    print("EPUB background and border colors, constrained images and captions passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(Path(sys.argv[1]).resolve(), Path(directory))
