"""Check the app's shared TTC and optionally compare with an embedded-font build."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from format_smoke import epub


def check(app, reference, architecture):
    source = Path(__file__).resolve().parents[2] / "third_party/mupdf/resources/fonts/han"
    resources = app / "Contents/Resources"
    cove = app / "Contents/MacOS/Cove"
    for arch in ("arm64", "x86_64"):
        subprocess.run(["lipo", cove, "-verify_arch", arch], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    font = "SourceHanSerif-Regular.ttc"
    assert list(app.rglob(font)) == [resources / font]
    for name in (font, "LICENSE.txt"):
        assert (resources / name).read_bytes() == (source / name).read_bytes(), name
    # Stripped binaries don't have a symbol table we can rely on.
    with (source / font).open("rb") as stream:
        signature = stream.read(4096)
    assert signature not in cove.read_bytes(), "TTC still embedded in executable"
    print("Signed universal app contains one shared Source Han Serif collection.")

    prefix = ["arch", "-" + architecture] if architecture else []
    samples = {"zh-Hans": "简体中文海湾阅读", "zh-Hant": "繁體中文海灣閱讀",
               "ja": "日本語の読書カタカナ", "ko": "한국어 독서"}
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for language, text in samples.items():
            book = root / f"{language}.epub"
            epub(book, f'<p lang="{language}" xml:lang="{language}">{text}</p>', None)
            subprocess.check_output([*prefix, cove, "--core-search-test", book, text])
            result = root / "current.png"
            subprocess.check_output([*prefix, cove, "--core-render-test", book, result, "2"])
            if reference:
                previous = root / "previous.png"
                subprocess.check_output([*prefix, reference, "--core-render-test", book, previous, "2"])
                assert result.read_bytes() == previous.read_bytes(), language
            print(language, "search and render passed", "(identical PNG)" if reference else "")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--reference", type=Path, help="Previous Cove executable")
    parser.add_argument("--arch", choices=["arm64", "x86_64"], help="Run a specific executable slice")
    args = parser.parse_args()
    check(args.app.resolve(), args.reference, args.arch)
