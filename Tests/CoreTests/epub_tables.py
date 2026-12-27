"""Render every table page, including narrow layouts and image cells."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from djvu_smoke import pixels
from format_smoke import epub, png


def pages(cove, root, rows, width=240, table_width="100%", collapse="separate"):
    book = root / "table.epub"
    out = root / "page.png"
    epub(book, f'<table style="width:{table_width};border-collapse:{collapse};border-spacing:0">'
         f'{rows}</table>', None)
    with ZipFile(book, "a") as z:
        z.writestr("panel.png", png(200))
    # format_smoke adds one final chapter with a short text marker.
    count = 1
    page = 1
    while page <= count:
        result = subprocess.check_output([cove, "--core-render-test", book, out, "1", "0",
                                           str(width), "240", str(page)], text=True, timeout=20)
        count = int(re.search(r"pages=(\d+)", result)[1]) - 1
        assert 1 <= count <= 30, result
        yield pixels(out)
        page += 1


def interval(row, color):
    xs = [i // 3 for i in range(0, len(row), 3) if row[i:i+3] == color]
    assert xs, color
    return xs[0], xs[-1] + 1


def bands(flags):
    return sum(value and (not i or not flags[i-1]) for i, value in enumerate(flags))


def test_split_columns(cove, root):
    # A single tall row wraps across pages. Compare each column in page order,
    # since joining whole pages naturally interleaves chunks of adjacent cells.
    book = root / "columns.epub"
    cells = []
    for column in "ABC":
        lines = [f'<a id="{column}{i}" href="#{column}{i}">{column}{i:02}</a>' for i in range(90)]
        cells.append('<td style="vertical-align:top">' + '<br/>'.join(lines) + '</td>')
    epub(book, '<table style="width:100%"><tr>' + ''.join(cells) + '</tr></table>', None)
    for layout in ([], ["narrow"]):
        links = json.loads(subprocess.check_output([cove, "--core-links-json", book, *layout], timeout=20))
        assert len(links) == 270, len(links)
        assert len({x["source"] for x in links}) >= 3
        assert all(x["positioned"] and x["source"] == x["page"] and
                   abs(x["sourceY"] - x["y"]) < 15 for x in links)
        right = 0
        for column in "ABC":
            group = [x for x in links if x["uri"].split("#")[-1].startswith(column)]
            assert min(x["sourceX"] for x in group) > right
            right = max(x["sourceX"] for x in group)
            group.sort(key=lambda x: (x["source"], x["sourceY"]))
            assert [x["uri"].split("#")[-1] for x in group] == [column + str(i) for i in range(90)]


def test(cove, root):
    test_split_columns(cove, root)
    for width in (240, 420):
        for table_width, first, second in [
            ("100%", "25%", "75%"), ("80%", "25%", "75%"),
            ("100%", "25%", "auto"), ("100%", "300pt", "100pt"),
        ]:
            rows = (f'<tr><td style="padding:3pt;width:{first};background:red">A</td>'
                    f'<td style="padding:3pt;width:{second};background:lime">Row</td></tr>')
            page, = pages(cove, root, rows, width, table_width)
            left, split = interval(page[45], b"\0\0\xff")
            start, right = interval(page[45], b"\0\xff\0")
            available = (width - 2*left) * int(table_width[:-1]) / 100
            assert abs(right-left-available) <= 2 and abs(start-split) <= 2
            if first == "25%":
                assert abs(split-left-available/4) <= 2, (first, width, split)
        image = '<img src="panel.png"/>'
        page, = pages(cove, root, '<tr><td style="padding:3pt">' + image +
                      '</td><td style="background:lime;padding:3pt">Row</td></tr>', width)
        start, right = interval(page[45], b"\0\xff\0")
        assert width - right >= 32 and start < right - 15
        x0, x1 = interval(page[55], b"\xff\x80\x40")
        assert x1 <= start and x0 > 30

    for collapse in ("separate", "collapse"):
        rows = ''.join(f'<tr><td style="height:30pt;background:{"red" if i%2 else "lime"}">'
                       f'A{i}</td><td>row</td></tr>' for i in range(13))
        rendered = list(pages(cove, root, rows, collapse=collapse))
        assert len(rendered) == 3
        sequence = []
        for page in rendered:
            assert all(min(row) == 255 for row in page[:32] + page[-32:])
            for row in page:
                color = row[300:303]
                if color in (b"\0\0\xff", b"\0\xff\0") and (not sequence or color != sequence[-1]):
                    sequence.append(color)
        assert len(sequence) == 13, (collapse, sequence)

        # A spanning cell remains owned by the first row even on later pages.
        rows = ('<tr><td rowspan="10" style="width:35%;background:red;vertical-align:top">'
                'Tall</td><td style="height:32pt">R0</td></tr>' +
                ''.join(f'<tr><td style="height:32pt;background:lime">R{i}</td></tr>'
                        for i in range(1, 10)))
        rendered = list(pages(cove, root, rows, collapse=collapse))
        assert len(rendered) == 3
        for page in rendered:
            assert sum(row[240:243] == b"\0\0\xff" for row in page) > 25, collapse

        rows = ('<tr><th colspan="2" style="background:red">Header</th></tr>'
                '<tr><td style="width:25%;background:red">A</td>'
                '<td style="width:75%;background:lime">B</td></tr>')
        page, = pages(cove, root, rows, collapse=collapse)
        widths = [sum(row[i:i+3] == b"\0\0\xff" for i in range(0, len(row), 3)) for row in page[:60]]
        assert max(widths) > 150, collapse
        assert any(row[150:153] == b"\0\0\xff" and row[450:453] == b"\0\xff\0" for row in page)

    # The first row alone is taller than two pages. Count the original lines,
    # not just nonempty pages, to catch duplicated or lost content.
    lines = '<br/>'.join(f'Line {i}' for i in range(35))
    rendered = list(pages(cove, root, f'<tr><td style="background:#ffaabb">{lines}</td></tr>'))
    counts = [bands([min(row) < 100 for row in page]) for page in rendered]
    assert all(counts) and sum(counts) == 35, counts
    for page in rendered:
        assert all(min(row) == 255 for row in page[:32] + page[-32:])

    rows = '<tr><td style="padding:5pt"><img src="panel.png" style="width:100%"/>Caption</td></tr>' * 4
    rendered = list(pages(cove, root, rows))
    assert len(rendered) == 4
    for page in rendered:
        blue = [i for i, row in enumerate(page) if b"\xff\x80\x40" in row]
        text = [i for i, row in enumerate(page) if min(row) < 50]
        assert len(blue) > 70 and max(blue) < min(text)
    book = root / "search.epub"
    lines = "<br/>".join(f"行号标记{i}" for i in range(90))
    epub(book, f'<table style="width:100%"><tr><td>{lines}</td></tr></table>', None)
    result = subprocess.check_output([cove, "--core-search-test", book, "行号标记"], text=True, timeout=20)
    assert "found 90 match(es), 90 quad(s)" in result, result
    print("EPUB table widths, image cells, row pagination and oversized rows passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        test(Path(sys.argv[1]).resolve(), Path(folder))
