"""Check local Xcode bundle resources. No signing identity or network required."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def check(app):
    contents = app / "Contents"
    resources = contents / "Resources"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    name = info["CFBundleIconName"]
    icon = Path(info["CFBundleIconFile"]).with_suffix(".icns")
    if icon.name != "AppIcon.icns":
        raise ValueError(f"Expected AppIcon.icns for the running Dock icon, got {icon}")
    with tempfile.TemporaryDirectory() as tmp:
        decoded = Path(tmp) / "Dock.iconset"
        subprocess.run(["iconutil", "-c", "iconset", resources / icon, "-o", decoded], check=True)
        if not (decoded / "icon_128x128@2x.png").is_file():
            raise ValueError("Missing Retina Dock icon in AppIcon.icns")

    assets = json.loads(subprocess.check_output(["assetutil", "--info", resources / "Assets.car"]))
    expected = {(pt * scale, pt * scale, scale) for pt in (16, 32, 128, 256, 512) for scale in (1, 2)}
    found = {(item["PixelWidth"], item["PixelHeight"], item["Scale"]) for item in assets
             if item.get("Name") == name and item.get("AssetType") == "Icon Image"}
    if expected - found:
        raise ValueError(f"Missing {name} renditions: {expected - found}")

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
