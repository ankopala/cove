"""Check EPUB search across soft wraps without joining author-supplied breaks."""
from pathlib import Path
import subprocess
import sys
import tempfile

from format_smoke import epub


def test(cove, root):
    book = root / "跨行.epub"

    def check(body, query, hits, quads=0):
        epub(book, f'<div style="font-size:24pt">{body}</div>', None)
        result = subprocess.run([cove, "--core-search-test", book, query],
                                capture_output=True, text=True, timeout=15)
        if not hits:
            assert result.returncode == 1 and "no matches" in result.stderr, (body, result)
        else:
            expected = f"found {hits} match(es), {quads} quad(s)"
            assert result.returncode == 0 and expected in result.stdout, (body, result)

    # At the default page width, 14 full-width characters fit at 24 pt.
    prefix = "山" * 13
    check(prefix + "重庆故事", "重庆", 1, 2)
    check("山" * 12 + "<ruby>重庆<rt>chóng qìng</rt></ruby>故事", "重庆故事", 1, 2)
    check(prefix + "重庆故事重庆", "重庆", 2, 3)
    check(prefix + "重<span>庆</span>故事", "重庆", 1, 2)
    check(prefix + "重" + "河" * 14 + "庆", "重" + "河" * 14 + "庆", 1, 3)
    check(f'<p>序</p><p style="page-break-before:always">{prefix}重庆</p>', "重庆", 1, 2)
    check(f'<p style="line-height:2">{prefix}重庆</p>', "重庆", 1, 2)
    check(prefix + "重 庆", "重庆", 0)
    check(prefix + "重<br/>庆", "重庆", 0)
    check(prefix + "重<br/>庆" + "山" * 12 + "重庆", "重庆", 1, 2)
    check(prefix + "重 庆", "重 庆", 1, 2)
    check("重<br/>庆", "重庆", 0)
    check("<p>重</p><p>庆</p>", "重庆", 0)
    check("阅读 Cove Book", "cove book", 1, 1)
    print("EPUB soft wraps, ruby, multi-line highlights and explicit separators passed.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(sys.argv[1], Path(directory))
