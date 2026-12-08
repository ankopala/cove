# Cove

Cove is a fast, keyboard-driven, native macOS document reader built with AppKit and MuPDF.

**License:** [AGPL-3.0](LICENSE). MuPDF is statically linked; Cove preserves the MuPDF/Artifex copyright and license notices.

## Build

Requirements: macOS 13 or newer, Xcode with the macOS SDK, Git, and GNU Make.

```sh
git submodule update --init --depth 1 third_party/mupdf
./scripts/build-mupdf.sh
./scripts/run-core-smoke.sh

xcodebuild -project App/Cove.xcodeproj -scheme Cove \
  -configuration Release -derivedDataPath build/DerivedData \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
```

MuPDF is pinned to tag `1.28.7`. The build produces `arm64`, `x86_64`, and universal static libraries under `build/mupdf/`.

The build currently sets `brotli=no`, so optional WOFF2 font decompression is not included. Restore `thirdparty/brotli` and remove that flag before relying on EPUBs with embedded WOFF2 fonts.

## Run the P1 reader

Open `App/Cove.xcodeproj` in Xcode and press **⌘R**, or launch the Release build:

```sh
open build/DerivedData/Build/Products/Release/Cove.app
```

Open a document with **⌘O**, by dropping it into the window, through Finder's Open With, or from the command line:

```sh
build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove \
  Tests/fixtures/p0-smoke.pdf
```

P1 provides continuous scrolling, visible-page rendering with two background workers, generation-based cancellation, page placeholders, zoom, rotation, and keyboard navigation.

| Key | Action |
|---|---|
| Space / Shift+Space | Next / previous screen |
| j / k or ↓ / ↑ | Scroll down / up |
| n / p or PgDn / PgUp | Next / previous page |
| g / G or Home / End | First / last page |
| ⌘= / ⌘- / ⌘0 | Zoom in / out / actual size |
| ⌘9 / ⌘8 | Fit width / fit page |
| ⌘Shift+← / ⌘Shift+→ | Rotate left / right |
| ⌘O / ⌘W | Open / close window |

## Automated smoke tests

Verify page metadata and CGImage rendering (scale 2, 90° clockwise):

```sh
COVE=build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
"$COVE" --core-smoke-test Tests/fixtures/p0-smoke.pdf
"$COVE" --core-render-test Tests/fixtures/p0-smoke.pdf build/smoke/p1-core-rotated.png 2 90
```

Generate a 100-page fixture and test the scheduler, stale-generation cancellation, and first-render performance:

```sh
python3 Tests/fixtures/make_fixture.py --pages 100 --output build/smoke/100-page.pdf
"$COVE" --scheduler-smoke-test build/smoke/100-page.pdf
"$COVE" --benchmark build/smoke/100-page.pdf
```

Exercise the real AppKit window-transform path with 120 animated resizes and
interleaved zoom/render passes. The test closes the App automatically on success:

```sh
"$COVE" --reader-stress-test build/smoke/100-page.pdf
```

`Tests/fixtures/make_fixture.py` regenerates the small PDF fixture. Do not add large test documents to Git.

## Current limits

P1 does not yet include the byte-budget LRU, display-list cache, prefetching, search, outlines, or reading-position persistence; those are P2. Interactive checks for smooth scrolling, visual placeholder behavior, zoom clarity, Finder integration, and memory use still require running the AppKit UI manually.
