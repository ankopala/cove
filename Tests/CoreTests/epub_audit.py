"""Check whole-page selection and reflow. Optional extra arguments are local EPUB paths."""
from io import BytesIO
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from format_smoke import epub


def audit(cove, book):
    result = subprocess.run([cove, "--core-epub-audit", book], text=True, timeout=180)
    if result.returncode:
        raise AssertionError(f"Audit failed for {book.name}")


def test(cove, root):
    # Table cells share a baseline. Selecting from the nearest run to the
    # upper left used to skip the first cell. The template adds 海湾终章.
    for name, body, count in [
        ("table", "<table><tr><td>First</td><td>Second</td></tr>"
                  "<tr><td>Third</td><td>Last</td></tr></table>", 24),
        ("vertical", "<p>春夏秋冬</p>" * 60, 244),
        ("flow", "<p>读书123ABC</p>" * 90, 724),
    ]:
        book = root / (name + ".epub")
        base = BytesIO()
        epub(base, body, None)
        with ZipFile(base) as src, ZipFile(book, "w") as dst:
            for item in src.namelist():
                data = src.read(item)
                if item == "a.xhtml" and name == "vertical":
                    data = data.replace(b"<body>", b'<body style="writing-mode:vertical-rl">')
                dst.writestr(item, data)
        result = subprocess.run([cove, "--core-epub-audit", book], text=True,
                                capture_output=True, timeout=30)
        assert result.returncode == 0, (name, result.stdout, result.stderr)
        assert f"letters and digits {count} -> {count}" in result.stdout, result.stdout
        assert "outline targets 4" in result.stdout and "skipped 0, failed 0" in result.stdout
        if name == "flow":
            pages = re.search(r"Pages (\d+) -> (\d+)", result.stdout)
            assert int(pages[2]) > int(pages[1]), result.stdout
    print("Whole-page selection, outline and reflow audit passed", flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(sys.argv[1], Path(tmp))
    for path in sys.argv[2:]:
        audit(sys.argv[1], Path(path))
