"""Check local Xcode bundle resources. No signing identity or network required."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def check(app):
    contents = app / "Contents"
    resources = contents / "Resources"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    configuration = app.parent.name
    identifiers = {"Debug": "com.ankopala.cove.debug", "Release": "com.ankopala.cove.reader"}
    if configuration in identifiers and info["CFBundleIdentifier"] != identifiers[configuration]:
        raise ValueError(f"Incorrect {configuration} application identifier")
    icon = info["CFBundleIconFile"]
    if icon != "Cove.icns" or "CFBundleIconName" in info:
        raise ValueError("Expected a standalone Cove.icns application icon")
    expected = {f"icon_{pt}x{pt}{suffix}.png" for pt in (16, 32, 128, 256, 512) for suffix in ("", "@2x")}
    with tempfile.TemporaryDirectory() as tmp:
        decoded = Path(tmp) / "Cove.iconset"
        subprocess.run(["iconutil", "-c", "iconset", resources / icon, "-o", decoded], check=True)
        missing = expected - {path.name for path in decoded.glob("*.png")}
        if missing:
            raise ValueError(f"Missing application icon renditions: {missing}")

    djvu = ROOT / "build/djvu/djvulibre-3.5.30.1"
    for source in (ROOT / "LICENSE", ROOT / "App/Resources/Credits.rtf",
                   djvu / "COPYING", djvu / "COPYRIGHT",
                   ROOT / "third_party/mupdf/resources/fonts/han/LICENSE.txt"):
        if (resources / source.name).read_bytes() != source.read_bytes():
            raise ValueError(f"Bundled file differs from {source}")

    binary = contents / "MacOS" / info["CFBundleExecutable"]
    for arch in ("arm64", "x86_64"):
        subprocess.run(["lipo", binary, "-verify_arch", arch], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    print(f"{app.name} {info['CFBundleShortVersionString']} passed local checks: "
          f"universal binary, signature integrity, {len(expected)} icon sizes/scales and notices.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    check(parser.parse_args().app.resolve())
