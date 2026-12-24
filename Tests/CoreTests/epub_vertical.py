"""Exercise chapter-wide vertical EPUB layout and page-space text geometry."""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
from zipfile import ZipFile

from djvu_smoke import pixels
from format_smoke import epub, png


def make_vertical(path, css, body, linked=False):
    buf = BytesIO()
    epub(buf, body, None)
    with ZipFile(buf) as src, ZipFile(path, "w") as book:
        for name in src.namelist():
            data = src.read(name).decode()
            if name == "a.xhtml":
                style = '<link rel="stylesheet" href="book.css"/>' if linked else f"<style>{css}</style>"
                data = data.replace("</head>", style + "</head>")
            if name == "book.opf":
                data = data.replace("</manifest>", '''
                  <item id="image" href="image.png" media-type="image/png"/>
                  <item id="style" href="book.css" media-type="text/css"/></manifest>''')
            book.writestr(name, data)
        book.writestr("book.css", css)
        book.writestr("image.png", png(200))


def test(cove, root):
    path = root / "竖排.epub"
    image = root / "page.png"

    def run(cmd, *args):
        return subprocess.check_output([cove, cmd, path, *args], text=True, timeout=20)

    def render(css, body="天地玄黃", linked=False):
        make_vertical(path, "body{font-size:20pt}" + css, body, linked)
        run("--core-render-test", image, "1")
        rows = pixels(image)
        assert len(rows) == 595 and len(rows[0]) == 420 * 3
        ink = [(x, y) for y, row in enumerate(rows) if min(row) < 200
               for x, b in enumerate(row[2::3]) if b < 200]
        xs, ys = zip(*ink)
        return min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys)

    def screenshot(css, body, linked=False):
        make_vertical(path, "body{font-size:20pt}" + css, body, linked)
        run("--core-render-test", image, "2")
        return image.read_bytes()

    year = "第<span>2026</span>年"
    combine = "span{text-combine-upright:all}"
    assert screenshot(combine, year) == screenshot("", year)
    horizontal = render("")
    assert horizontal[2] > 3 * horizontal[3]
    quotes = [("甲“外‘内’文”乙", "甲「外『内』文」乙"),
              ("“新版EPUB”", "「新版EPUB」"), ("“EPUB版本”", "「EPUB版本」"),
              ("“中文。”", "「中文。」")]
    assert screenshot("", quotes[0][0]) != screenshot("", quotes[0][1])
    brackets = "〈〔［"
    for mark in brackets:
        _, _, w, h = render("", mark)
        assert h > w, (mark, w, h)
    vertical_label = "<span>甲乙丙丁</span>"
    for mode in ("vertical-rl", "vertical-lr"):
        inset = f"span{{writing-mode:{mode}}}"
        two = inset + "span{display:inline-block;height:2em}"
        _, _, width, height = render(inset, vertical_label, linked=True)
        assert height > 3 * width
        _, _, w2, h2 = render(two, vertical_label)
        assert abs(w2 - h2) < 5 and w2 > width and h2 < height
        assert render(inset, vertical_label + "<br/>" + vertical_label)[3] >= 2 * height
        expected = screenshot(two, "读" + vertical_label + "志")
        nested = "读<span><em><i>甲乙丙丁</i></em></span>志"
        assert screenshot(two + "em,i{font-style:normal}", nested, linked=True) == expected
        assert screenshot(two + "em,i{font-style:normal}i{writing-mode:inherit}", nested) == expected
        assert screenshot(two + "em{font-size:50%}", nested) == screenshot(
            inset + "span{font-size:50%;height:4em;font-style:italic}", "读" + vertical_label + "志")
        assert screenshot(inset + "em{writing-mode:horizontal-tb}", nested) == screenshot("", nested)
        assert screenshot(two, "读<span><b>甲乙丙丁</b></span>志") == screenshot(
            two + "span{font-weight:bold}", "读" + vertical_label + "志")
        opposite = "vertical-lr" if mode == "vertical-rl" else "vertical-rl"
        assert screenshot(two + f"em{{writing-mode:{opposite};height:2em;font-style:normal}}i{{font-style:normal}}",
                          nested) == screenshot(two.replace(mode, opposite), "读" + vertical_label + "志")
        make_vertical(path, "body{font-size:20pt}" + two, nested)
        for query, count in [("读", 1), ("志", 1), ("乙丙", 2), ("丙丁", 1),
                             ("甲乙丙丁", 2), ("读甲乙丙丁志", 4)]:
            assert f"1 match(es), {count} quad(s)" in run("--core-search-test", query)
            assert f"{count} quad(s)" in run("--core-selection-test", query)
        for prefix in ("-epub-", "-webkit-"):
            assert screenshot(two.replace("writing-mode", prefix + "writing-mode"),
                              "读" + vertical_label + "志", linked=True) == expected
        assert screenshot(inset + "span{height:40pt}", "读" + vertical_label + "志") == expected
        assert screenshot(inset + "span{height:50%}", vertical_label) == screenshot(inset, vertical_label)
        for fallback in ("甲乙丙丁戊己庚", "甲A", "甲 乙", "甲<b style='font-size:2em'>乙</b>", "あ\u3099", "か\u3099\u309a", "がパ島ぎぽ春秋"):
            body = f"<span>{fallback}</span>"
            assert screenshot(inset, body) == screenshot("", body)
        # Sibling runs share a grid even when a column break falls inside emphasis.
        mixed = "读<span>甲<b>乙丙</b>丁</span>志"
        assert screenshot(two + "b{font-weight:normal}", mixed) == expected
        assert screenshot(two, "读<span><b>甲乙</b><strong>丙丁</strong></span>志") == screenshot(
            two + "span{font-weight:bold}", "读" + vertical_label + "志")
        assert screenshot(two, mixed) == screenshot(two, "读<span>甲<strong>乙</strong><b>丙</b>丁</span>志")
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", "乙丙")
        assert "2 quad(s)" in run("--core-selection-test", "乙丙")
        long_label = "甲乙丙丁戊己庚辛壬癸春秋"
        long_body = "<span>甲乙丙<em>丁戊己庚辛</em>壬癸春秋</span>"
        assert screenshot(two + "em{font-style:normal}", long_body) == screenshot(two, f"<span>{long_label}</span>")
        assert "1 match(es), 6 quad(s)" in run("--core-search-test", long_label)
        assert "6 quad(s)" in run("--core-selection-test", long_label)
        # Longer labels break only between complete columns. Compare with
        # independently positioned short labels on a single horizontal line.
        passage = long_label + "冬夏"
        groups = [passage[i:i+2] for i in range(0, len(passage), 2)]
        if mode == "vertical-rl":
            groups.reverse()
        reference = screenshot(inset, "前" + "".join(f"<span>{g}</span>" for g in groups) + "後")
        for display in ("inline", "inline-block"):
            style = inset + f"span{{display:{display};height:2em}}"
            assert screenshot(style, f"前<span>{passage}</span>後", linked=True) == reference
            assert "1 match(es), 7 quad(s)" in run("--core-search-test", passage)
            assert "7 quad(s)" in run("--core-selection-test", passage)
            run("--core-selection-test", "乙丙丁戊")
        styled_passage = "<span>甲乙<b>丙丁戊己庚</b><em>辛壬癸春秋</em>冬夏</span>"
        assert screenshot(two + "b{font-weight:normal}em{font-style:normal}",
                          "前" + styled_passage + "後") == reference
        spaced = "天地玄黃 宇宙洪荒 日月盈昃"
        sample = "<span>天地<b>玄黃</b> 宇宙洪荒 <i>日月</i>盈昃</span>"
        style = inset + "span{height:3em}"
        assert screenshot(style + "b{font-weight:normal}i{font-style:normal}", sample) == screenshot(
            style, f"<span>{spaced}</span>")
        screenshot(style, sample)
        assert "5 quad(s)" in run("--core-selection-test", spaced)
        run("--core-selection-test", "玄黃 宇宙")
        for height in ("40pt", "50%", "auto", "0em", "13em"):
            body = f"<span>{passage}</span>"
            assert screenshot(inset + f"span{{height:{height}}}", body) == screenshot("", body)
        sample = "甲乙。丙丁春か\u3099ハ\u309a秋冬夏天地"
        screenshot(two, f"<span>{sample}</span>")
        assert "2 quad(s)" in run("--core-search-test", "甲乙")
        assert "1 quad(s)" in run("--core-search-test", "乙。")
        run("--core-selection-test", "春がパ秋")
        screenshot(two, "山" * 13 + f"<span>{passage}</span>")
        assert "1 match(es), 7 quad(s)" in run("--core-search-test", passage)
        run("--core-selection-test", passage)
        for fallback in ('甲<a href="#n">乙</a>', '甲<b style="color:red">乙</b>',
                         '甲<i id="n">乙</i>', '甲<b>乙 丙</b>', 'か<b>\u3099</b>'):
            body = f"<span>{fallback}</span>"
            assert screenshot(inset, body) == screenshot("", body)
        render(two, "山" * 15 + "读" + vertical_label + "志")
        assert "1 match(es), 4 quad(s)" in run("--core-search-test", "读甲乙丙丁志")
        run("--core-selection-test", "读甲乙丙丁志")
        render(inset, "<span>天地玄黃宇宙</span>")
        run("--core-selection-test", "玄黃宇")
        css = f"body{{writing-mode:{mode}}}"
        # Inline and chapter-wide shaping should position these glyphs alike.
        for sample in ("〈", "ー", "あぁ", "シャッター", "「東京」", "春かな秋"):
            body = f'<span lang="ja">{sample}</span>'
            _, _, sw, sh = render(inset, body)
            _, _, cw, ch = render(css, body)
            assert abs(sw - cw) <= 1 and abs(sh - ch) <= 1, (mode, sample, sw, sh, cw, ch)
        for original, painted in (("“你好”", "「你好」"), ("‘山’", "『山』"), ("阿·甲", "阿・甲")):
            assert screenshot(inset, f"<span>{painted}</span>") == screenshot(inset, f"<span>{original}</span>")
            run("--core-selection-test", original)
        # Six displayed cells can contain more than six Unicode scalars.
        # Swift string equality accepts canonical equivalents, so also verify
        # the UTF-8 byte count of the actual selection.
        kana = "がパ島ぎぽ春"
        expected = screenshot(two, f"前<span>{kana}</span>後")
        for form in ("NFC", "NFD"):
            source = unicodedata.normalize(form, kana)
            assert screenshot(two, f"前<span>{source}</span>後") == expected
            for query, count in [("が", 1), ("パ", 1), ("島", 1), ("ぎ", 1), ("春", 1),
                                 ("パ島", 2), ("島ぎ", 1), (kana, 3), ("前" + kana + "後", 5)]:
                other = unicodedata.normalize("NFD" if form == "NFC" else "NFC", query)
                assert f"1 match(es), {count} quad(s)" in run("--core-search-test", other)
                size = len(unicodedata.normalize(form, query).encode())
                assert f"{count} quad(s), copied {size} UTF-8 bytes" in run("--core-selection-test", query)
        # Keep the second character with its following punctuation or small kana.
        # The first column is shorter than the second, so hit testing cannot
        # infer source offsets by multiplying column number by maximum height.
        for sample in ("甲乙。丙丁", "甲「乙丙」", "春きゃ秋", "春コー秋"):
            render(two, f"前<span>{sample}</span>後")
            for query, count in [(sample[:2], 2), (sample[1:3], 1), (sample, 3), ("前" + sample + "後", 5)]:
                assert f"1 match(es), {count} quad(s)" in run("--core-search-test", query), (mode, query)
                assert f"{count} quad(s)" in run("--core-selection-test", query), (mode, query)
        render(inset + "span{height:1em}", "<span>「か」</span>")
        assert "3 quad(s)" in run("--core-selection-test", "「か」")
        x, y, w, h = render(css)
        assert h > 3 * w and (x > 210) == (mode == "vertical-rl"), (x, y, w, h)
        run("--core-selection-test", "天地玄黃")
        assert render(f"html{{-epub-writing-mode:{mode}}}", linked=True) == (x, y, w, h)
        assert render(f"html{{-webkit-writing-mode:{mode}}}body{{writing-mode:horizontal-tb}}") == horizontal
        _, _, iw, ih = render(css, '<img src="image.png"/>')
        assert abs(iw - 2 * ih) <= 3, (iw, ih)
        render(css, "<ruby>漢<rt>かん</rt></ruby>字，故事。")
        run("--core-selection-test", "漢字，故事。")
        for mark in brackets:
            _, _, w, h = render(css, mark)
            assert w > h, (mode, mark, w, h)
        _, _, w, h = render(css, "ー")
        assert h > 3 * w, (mode, w, h)
        # Small kana have no separate Unicode vertical presentation form.
        # Their ink should hug the right edge of the full-size kana cell.
        ax, ay, aw, ah = render(css, '<span lang="ja">あ</span>')
        sx, sy, sw, sh = render(css, '<span lang="ja">ぁ</span>')
        assert sx > ax and sx + sw >= ax + aw and sy + sh < ay + ah
        original = "〈シャッター〉〔ぁ〕［字］"
        render(css, f'<span lang="ja">{original}</span>')
        run("--core-selection-test", original)
        for source, corners in quotes:
            expected = screenshot(css, corners)
            assert screenshot(css, source) == expected, (mode, source)
            run("--core-search-test", source)
            run("--core-selection-test", source)
        assert screenshot(css, '“<b>重</b>点”') == screenshot(css, '「<b>重</b>点」')
        screenshot(css, "山" * 24 + "“中文”")
        assert "1 match(es), 1 quad(s)" in run("--core-search-test", "“中文”")
        english = "“Cove” don’t"
        assert screenshot(css, english) == screenshot(css, f'<span lang="en">{english}</span>')
        run("--core-selection-test", "don’t")
        # Tracking belongs between clusters, including across inline boundaries.
        spaced = css + "body{letter-spacing:0.25em}"
        for sample in ("田田田田田", "田かなぁ田", "田，。！田", "田ＡＢＣ田"):
            extent = render(css, sample)[3]
            assert render(spaced, sample, linked=True)[3] == extent + 20, (mode, sample)
            run("--core-selection-test", sample)
        assert render(css + "body{letter-spacing:-2pt}")[3] == render(css)[3] - 6
        assert screenshot(spaced, "田<span>田田</span>田") == screenshot(css + "body{letter-spacing:5pt}", "田田田田")
        assert screenshot(spaced + "span{letter-spacing:normal}", "<span>天地玄黃</span>") == screenshot(css, "天地玄黃")
        assert screenshot(css, "阿·甲") == screenshot(css, "阿・甲")
        render(spaced, "阿·甲")
        run("--core-selection-test", "阿·甲")
        assert screenshot(css, "a·b") != screenshot(css, "a・b")
        assert render(spaced + combine, year)[3] == render(css + combine, year)[3] + 10
        render(spaced + combine, year)
        run("--core-selection-test", "第2026年")
        long_text = "天地玄黃" * 6
        render(spaced, long_text)
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", long_text)
        assert "2 quad(s)" in run("--core-selection-test", long_text)
        # An explicit horizontal label keeps its natural width across the
        # column. A combined number still fits within one em.
        local = "span{writing-mode:horizontal-tb}"
        for label in ("EPUB", "東京都", "2026", "ABC123"):
            inline = f"<span>{label}</span>"
            _, _, width, height = render(css + local, inline, linked=True)
            _, _, normal, _ = render("", label)
            assert abs(width - normal) <= 2 and width > height, (mode, label, width, normal)
            assert render(css + local, inline + "<br/>" + inline)[2] >= 2 * width
            phrase = "第" + inline + "章"
            render(css + local, phrase)
            wrapped = f"第<span><strong><b>{label}</b></strong></span>章"
            assert screenshot(css + local, wrapped) == screenshot(css + local + "span{font-weight:bold}", phrase)
            make_vertical(path, "body{font-size:20pt}" + css + local, wrapped)
            run("--core-selection-test", "第" + label + "章")
            for prefix in ("-epub-", "-webkit-"):
                assert screenshot(css + local, phrase) == screenshot(
                    css + f"span{{{prefix}writing-mode:horizontal-tb}}", phrase)
        assert render(css + local, year)[2] > render(css + combine, year)[2]
        # A width in em lets one local horizontal passage span multiple rows.
        def rows(text, size):
            return "".join(f"<span>{text[i:i + size]}</span>" for i in range(0, len(text), size))

        passage = "天地玄黃宇宙洪荒日月盈昃春"
        wrapped = css + local + "span{width:2em}"
        reference = screenshot(css + local, rows(passage, 2))
        for display in ("inline", "inline-block"):
            assert screenshot(wrapped + f"span{{display:{display}}}", f"<span>{passage}</span>",
                              linked=True) == reference
            run("--core-selection-test", passage)
            assert "1 match(es)" in run("--core-search-test", passage)
        assert screenshot(css + local + "span{width:0.5em}", f"<span>{passage}</span>") == screenshot(
            css + local, rows(passage, 1))
        for letters, size in [("W" * 9, 2), ("i" * 9, 6)]:
            assert screenshot(wrapped, f"<span>{letters}</span>") == screenshot(css + local, rows(letters, size))
        for width in ("0em", "50%", "auto"):
            assert screenshot(css + local + f"span{{width:{width}}}", f"<span>{passage}</span>") == screenshot(
                css, f"<span>{passage}</span>")
        screenshot(wrapped, "山" * 23 + f"<span>{passage}</span>")
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", passage)
        run("--core-selection-test", passage)
        # Keep words together when possible, without centering trailing spaces.
        words = "Cove Book Read Page"
        rich = "<span>Co<b>ve Bo</b>ok <em>Read</em> Page</span>"
        mono = css + local + "span{font-family:monospace}"
        lines = "".join(f"<span>{word}</span>" for word in words.split())
        expected = screenshot(mono, lines)
        wrap_words = mono + "span{width:4em}"
        assert screenshot(wrap_words, f"<span>{words}</span>") == expected
        assert screenshot(wrap_words + "b{font-weight:normal}em{font-style:normal}", rich) == expected
        assert screenshot(wrap_words + "i{font-style:normal}", f"<span><i>{words}</i></span>") == expected
        screenshot(wrap_words, rich, linked=True)
        run("--core-selection-test", words)
        run("--core-selection-test", "ve Book Re")
        assert "1 match(es)" in run("--core-search-test", "Book Read")
        # The local break starts a new row or column, not a new outer paragraph.
        for style, vertical in [(css + local + "span{width:6em}", False),
                                (inset + "span{height:3em}", True)]:
            parts = ["天A2", "B3地"]
            order = parts[::-1] if vertical and mode == "vertical-rl" else parts
            reference = screenshot(style, "".join(f"<span>{part}</span>" for part in order))
            body = "<span>天A2  <br/>  B3地</span>"
            assert screenshot(style, body) == reference, (mode, vertical)
            run("--core-selection-test", "天A2 B3地")
            assert subprocess.run([cove, "--core-search-test", path, "天A2B3地"],
                                  capture_output=True, timeout=20).returncode == 1
            compact = screenshot(style, "<span>天A2 B3地</span>")
            assert screenshot(style, "<span>  天A2  \t\n  B3地  </span>") == compact
            assert screenshot(style + "b{font-weight:normal}", "<span>天<b>A2  </b>  B3地</span>") == compact
            run("--core-selection-test", "天A2 B3地")
            # A change of script must not discard font runs or break the label.
            words = "<span>天<b>A2</b><br/><i>B3</i>地</span>"
            screenshot(style, words)
            run("--core-selection-test", "天A2 B3地")
            # Each additional explicit break leaves one blank row/column.
            extent = None
            for breaks in range(1, 4):
                body = "<span>甲乙" + "<br/>" * breaks + "丙丁</span>"
                size = render(style, body)[2 if vertical else 3]
                if extent is not None:
                    assert abs(size - extent - 20) <= 1, (mode, vertical, breaks)
                extent = size
                run("--core-selection-test", "甲乙" + " " * breaks + "丙丁")
            # Compare automatic breaks with explicit references. The source
            # remains unbroken for search and selection.
            for parts, height, width in [
                (["天地", "Cove"], 4, 3), (["天地", "3.14"], 4, 3),
                (["中文", "don't"], 5, 3.5), (["中文", "don’t"], 5, 3.5),
                (["甲", "乙。", "丙"], 2, 2), (["甲", "「乙", "丙"], 2, 2),
                (["甲", "乙！", "丙"], 2, 2), (["天", "地，", "中文"], 2, 2),
            ]:
                narrow = (inset + f"span{{height:{height}em}}" if vertical
                          else mono + f"span{{width:{width}em}}")
                expected = screenshot(narrow, "<span>" + "<br/>".join(parts) + "</span>")
                query = "".join(parts)
                assert screenshot(narrow, f"<span>{query}</span>") == expected, (mode, vertical, query)
                run("--core-selection-test", query)
        for invalid in ("A<b style='color:red'> B</b>", "A<br/>", "<br/>B"):
            body = f"<span>{invalid}</span>"
            assert screenshot(wrap_words, body) == screenshot(css + "span{font-family:monospace}", body)
        # A change of face must neither split the label nor compress it to one cell.
        mixed = "<span>W<b>iM</b><em>i</em>26</span>"
        plain = screenshot(css + local, "<span>WiMi26</span>")
        assert screenshot(css + local + "b{font-weight:normal}em{font-style:normal}", mixed) == plain
        styled = screenshot(css + local, mixed, linked=True)
        assert styled != plain
        assert screenshot(css + local, "<span>W<strong>i</strong><b>M</b><i>i</i>26</span>") == styled
        assert screenshot(css + local, "<span><b>Wi</b><strong>Mi26</strong></span>") == screenshot(
            css + local + "span{font-weight:bold}", "<span>WiMi26</span>")
        for label, markup in [("WiMi26", mixed), ("東京都", "<span>東<b>京</b>都</span>"),
                              ("2026", "<span>20<i>26</i></span>")]:
            _, _, w, h = render(css + local, markup)
            assert w > h
            make_vertical(path, "body{font-size:20pt}" + css + local, "第" + markup + "章")
            run("--core-selection-test", "第" + label + "章")
            assert "1 match(es)" in run("--core-search-test", label[1:])
        for fallback in ("ABCDEFG", "A B", "山A", "天<b>A</b>", "ABC<b>DEFG</b>",
                         'A<b style="color:red">B</b>', 'A<i style="font-size:2em">B</i>',
                         'A<a href="#note">B</a>', 'A<b id="note">B</b>'):
            body = f"<span>{fallback}</span>"
            assert screenshot(css + local, body) == screenshot(css, body)
        screenshot(css + local, "山" * 24 + "第<span>E<b>PU</b>B</span>章")
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", "第EPUB章")
        run("--core-selection-test", "EPUB")
        screenshot(css + local, "山" * 23 + "第<span>EPUB</span>章")
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", "EPUB章")
        # Explicit runs occupy one em. The text remains individually searchable.
        _, _, _, year_height = render(css + combine, year)
        assert year_height == render(css, "第千年")[3]
        upright = screenshot(css + combine, year, linked=True)
        run("--core-selection-test", "第2026年")
        run("--core-selection-test", "2026")
        side = screenshot(css, year)
        assert upright != side
        assert screenshot(css + "body{text-combine-upright:digits 4}", "第2026年") == upright
        assert screenshot(css + "body{text-combine-upright:digits 3}", year) == side
        assert screenshot(css + "body{text-combine-upright:digits 4}span{text-combine-upright:none}", year) == side
        for prefix in ("-epub-", "-webkit-"):
            assert screenshot(css + f"span{{{prefix}text-combine:horizontal}}", year) == upright
        pair = screenshot(css + combine, "第<span>12</span>章")
        assert screenshot(css + "body{text-combine-upright:digits}", "第12章") == pair
        assert screenshot(css + "body{text-combine-upright:digits 2}", "第12章") == pair
        long_run = "第<span>12345</span>章"
        assert screenshot(css + combine, long_run) == screenshot(css, long_run)
        # Only the prefix fits in the first column. The combined digits must
        # stay together even though the full phrase spans two columns.
        screenshot(css + combine, "山" * 24 + year)
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", "第2026年")
        assert "1 match(es), 1 quad(s)" in run("--core-search-test", "2026")
        run("--core-selection-test", "2026")
        query = "春夏秋冬天地玄黃" * 4
        render(css, query + "山" * 900 + "终章标记")
        assert "1 match(es), 2 quad(s)" in run("--core-search-test", query)
        run("--core-selection-test", "终章标记")
        run("--core-selection-test", "海湾终章")
    print("Vertical EPUB columns, nested inline labels, letter spacing, CSS inheritance, images, vertical glyphs, horizontal labels, text-combine, search, ruby and copy passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(sys.argv[1], Path(directory))
