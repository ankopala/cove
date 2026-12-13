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

## Run the reader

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

P2a adds a 96MB byte-budget LRU bitmap cache, 0.25-step zoom quantization,
prefetching two pages in each direction, and offscreen layer-image eviction.
Each MuPDF document context also has a bounded 32MB store.

P2b adds case-insensitive full-text search on a dedicated background worker,
per-page progress, stale-search cancellation, a result picker, previous/next
navigation, and quad-accurate highlights that follow zoom and rotation.
Cancellation takes effect between pages; an in-flight page extraction is not
interrupted. Highlights are attached only to visible pages.

Pinch gestures use AppKit's continuous native magnification as a bitmap preview,
without clearing images or scheduling renders. The final zoom is quantized and
rendered once at the gesture end, preserving the viewport anchor and keeping the
old bitmap visible until the sharper replacement arrives.

P2c adds a hierarchical table-of-contents sidebar, internal-link hit testing and
destination navigation, and mouse text selection with quad-accurate highlighting
and clipboard copying. Selection currently spans lines within one page; ⌘A
selects the current page. Links and page bounds are loaded only as pages become
visible, and only one page selection is retained. HTTP(S) and mailto links open
externally; unsupported external schemes are ignored.

| Key | Action |
|---|---|
| Space / Shift+Space | Next / previous screen |
| j / k or ↓ / ↑ | Scroll down / up |
| n / p or PgDn / PgUp | Next / previous page |
| g / G or Home / End | First / last page |
| ⌘= / ⌘- / ⌘0 | Zoom in / out / actual size |
| ⌘9 / ⌘8 | Fit width / fit page |
| ⌘Shift+← / ⌘Shift+→ | Rotate left / right, preserving the current page |
| ⌘Shift+D | Show / hide table of contents |
| ⌘C / ⌘A | Copy selection / select current page |
| ⌘F | Show search; type to search after a short delay |
| Return in search | Search, or jump to the next result |
| ⌘G / ⇧⌘G | Next / previous search result |
| Esc in search | Close search and clear highlights |
| ⌘O / ⌘W | Open / close window |

## Automated smoke tests

Verify page metadata and CGImage rendering (scale 2, 90° clockwise):

```sh
COVE=build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
"$COVE" --core-smoke-test Tests/fixtures/p0-smoke.pdf
"$COVE" --core-render-test Tests/fixtures/p0-smoke.pdf build/smoke/p1-core-rotated.png 2 90
"$COVE" --cache-smoke-test Tests/fixtures/p0-smoke.pdf
"$COVE" --core-search-test Tests/fixtures/p0-smoke.pdf MuPDF \
  build/smoke/p2-search-highlight.png
```

The optional fourth argument to `--core-search-test` writes the first matching
page at 2× scale and 90° rotation with its search quads highlighted.

Generate a 100-page fixture and test the scheduler, stale-generation cancellation, and first-render performance:

```sh
python3 Tests/fixtures/make_fixture.py --pages 100 --output build/smoke/100-page.pdf
"$COVE" --scheduler-smoke-test build/smoke/100-page.pdf
"$COVE" --benchmark build/smoke/100-page.pdf
```

Scan a 500-page document, verify result totals, and check that an older search
generation never delivers a callback. The last argument is the time budget in ms:

```sh
python3 Tests/fixtures/make_fixture.py --pages 500 --output build/smoke/500-page.pdf
"$COVE" --search-smoke-test build/smoke/500-page.pdf "page 500" 1500
```

Exercise the real AppKit search/navigation/highlight path. The query is passed
through an environment variable so AppKit cannot mistake it for a document path:

```sh
COVE_SEARCH_TEST_QUERY="page 500" \
  "$COVE" --reader-search-stress-test build/smoke/500-page.pdf
```

Simulate 60 pinch-preview frames and verify zero preview renders, one final
commit, anchor preservation, zoom-out, and sub-quantization gestures:

```sh
"$COVE" --reader-pinch-stress-test build/smoke/100-page.pdf
```

Exercise the real AppKit window-transform path with 120 animated resizes and
interleaved zoom/render passes. The test closes the App automatically on success:

```sh
"$COVE" --reader-stress-test build/smoke/100-page.pdf
```

Scroll across a 1000-page document with interleaved zoom passes, then check peak
memory from the surrounding `time -l` command:

```sh
python3 Tests/fixtures/make_fixture.py --pages 1000 --output build/smoke/1000-page.pdf
time -l "$COVE" --reader-scroll-stress-test build/smoke/1000-page.pdf
```

Generate a three-page document with a nested outline and internal/external
links, then verify destination resolution, whole-page selection, and coordinate
round-trips. The reader regression also checks link hit testing, rotation,
clipboard copying, and select-all:

```sh
python3 Tests/fixtures/make_fixture.py --pages 3 --navigation \
  --output build/smoke/p2c-navigation.pdf
"$COVE" --core-navigation-test build/smoke/p2c-navigation.pdf
"$COVE" --core-selection-test build/smoke/p2c-navigation.pdf MuPDF \
  build/smoke/p2c-selection-english.png
"$COVE" --reader-navigation-stress-test build/smoke/p2c-navigation.pdf
```

The optional fourth argument to `--core-selection-test` writes a 2×, 90°
selection-highlight regression image. The navigation test never opens the
external test URL.

`Tests/fixtures/make_fixture.py` regenerates the small PDF fixture. Do not add large test documents to Git.

## Current limits

P2c does not yet include the display-list cache, reading-position persistence, or additional document formats; those remain in P2/P4. Text selection is limited to one page at a time, and search/selection operate on MuPDF-extractable text, so scanned pages without a text layer require OCR. Interactive checks for smooth scrolling, visual placeholder behavior, zoom clarity, Finder integration, drag-selection feel, and memory use with complex real-world documents still require running the AppKit UI manually.
