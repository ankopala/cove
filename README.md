# Cove

Cove is a fast, keyboard-driven, native macOS document reader built with AppKit, MuPDF and DjVuLibre.

**License:** [AGPL-3.0](LICENSE). MuPDF is statically linked; Cove preserves the MuPDF/Artifex copyright and license notices. The app also links DjVuLibre (GPL-2.0-or-later) and bundles its COPYING and COPYRIGHT files.

## Build

Requirements: macOS 13 or newer, Xcode with the macOS SDK, Git, and GNU Make.

```sh
git submodule update --init --depth 1 third_party/mupdf
./scripts/build-mupdf.sh
./scripts/build-djvu.sh
./scripts/run-core-smoke.sh

xcodebuild -project App/Cove.xcodeproj -scheme Cove \
  -configuration Release -derivedDataPath build/DerivedData \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
```

MuPDF is pinned to tag `1.28.7`. The build produces `arm64`, `x86_64`, and universal static libraries under `build/mupdf/`.

Rebuild MuPDF after upgrading to P2f. FreeType decodes WOFF2 through the macOS
Compression library using a private adapter in `scripts/freetype/`. MuPDF's separate
Brotli encoder stays disabled. Standalone programs linking these archives must
also link `-lcompression`.

### DjVu support

Run `./scripts/build-djvu.sh` once after the MuPDF build and again after
clearing the build directory. It downloads DjVuLibre 3.5.30.1 from Debian,
verifies the SHA-256 digest, then builds a universal static archive using
MuPDF's existing libjpeg dependency. The Xcode target uses the headers,
library and notices under `build/djvu`. No installed DjVu viewer is needed.

Cove accepts single-page and bundled multipage .djvu and .djv files. Each
worker feeds its own decoder the complete file, so large documents can
increase memory use. External volumes, text search and selection, links and
outlines are not supported for DjVu yet. The input must be smaller than
2 GiB. Each rendered bitmap is limited to 64 million pixels and 32,768
pixels per side.

Run the regression against the built app. It uses the pinned distribution's
samples to check single pages, bundles, scale, clockwise rotation, concurrent
rendering and malformed files.

```sh
python3 Tests/CoreTests/djvu_smoke.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
```

### Shared CJK font

The Xcode target copies the original Source Han Serif collection and its
license from MuPDF into Contents/Resources once for both architectures.
Keep the .app intact when running CLI checks. Opening a document requires
the bundled font. Standalone core programs still use the archive's embedded
fonts. No MuPDF rebuild is required for this packaging change.

CoveBundledFonts.m compiles the pinned MuPDF noto.c lookup table in the app
and redirects its Source Han entries to a read-only file mapping before the
first context is created. When updating MuPDF, check the font table layout,
symbol names and TTC indices. Run the following test against the universal
Release app. Add `--reference /path/to/previous/Cove.app/Contents/MacOS/Cove`
for byte-for-byte PNG comparisons and `--arch x86_64` to exercise the Intel
slice on a Mac with Rosetta.

```sh
python3 -B Tests/CoreTests/bundled_fonts.py build/DerivedData/Build/Products/Release/Cove.app
```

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

P2d saves the current page, page-relative scroll position, zoom and rotation on
window close or normal quit. Records are keyed by local file path in
`~/Library/Application Support/Cove/recent.json`. Moving a file starts a new
record. Missing history or an out-of-range page uses the default zoom.

P2e keeps the four most recently rendered MuPDF display lists per worker.
Zoom and rotation reuse drawing commands independently of the bitmap cache.
If recording or replay fails, Cove retries with direct page rendering.

P2f adds CBZ comics, EPUB and FictionBook (.fb2) to the open panel and Finder
document declarations alongside PDF, XPS/OXPS and images. Reflowable books use
a fixed A5 layout with 11 pt base type. Resizing and zooming preserve pagination.
MuPDF may warn about EPUB 3.0 even when chapters render. Advanced EPUB 3
features and complex Chinese typography have not been validated.

P3a groups documents into native macOS tabs. Select multiple files in Open or
drop another file on a reader. Reopening a path selects its existing tab.
Use Window → Move Tab to New Window to separate documents.

Quit with ⌘Q to save the open groups, tab order and selection to
`~/Library/Application Support/Cove/session.json`. Starting without a document
restores that session and each file's reading position. Files explicitly closed
before quitting stay closed. Missing or unreadable files are skipped. Opening
a document from Finder or the command line at launch skips session restoration.

Open **Cove → Settings…** (⌘,) to change the default zoom for documents
without a saved position. Choose Fit Width, Fit Page or Actual Size (100%).
The page surroundings change immediately across all tabs. System, White,
Cream and Dark Gray affect the canvas around pages and leave page pixels intact.

Reading positions and session restoration are independent and enabled by
default. Disabling either stops reads and writes for that history without
erasing existing files. Restore Defaults resets all preferences.

**File → Open Recent** uses the macOS recent document list. Explicitly
opening a file brings an existing tab forward or opens a new one. Files
with identical names show their parent folders. Session restoration does
not reorder this list. Clear Menu clears recent files only.

Press **⌘D** to add or remove a bookmark on the current page. A star beside
the page number marks a bookmarked page. The **Bookmarks** menu lists the
current document's bookmarks in page order. Select one to restore the saved
scroll position, zoom, rotation, layout and margin crop. Choose **Rename
Bookmark…** on a bookmarked page to label it. An empty name resets the label
to the page number.

Bookmarks are saved separately in `~/Library/Application Support/Cove/bookmarks.json`
even when automatic position saving is disabled. Each file path has one
bookmark per page. Moving a file changes its key. Pages beyond the current
document length are hidden. A damaged bookmark file is left untouched.

Appearance follows macOS by default and can be set to Light or Dark. Night
Reading is independent. It darkens the page and canvas, lightens text and
also changes images and comics. Search and selection overlays stay unfiltered.
Turn it off to restore the original colors. Presentations use original colors.

The status bar shows layout, page or spread, total pages and zoom. Hiding it
moves the page and zoom information to the window title. The View menu and
Settings control Night Reading and the status bar across all tabs.

Use View to choose Continuous, Single Page, Two Pages or Two Pages (RTL).
In RTL spreads the lower-numbered page appears on the right. Page numbers,
search order and next/previous commands retain document order.
Default Layout in Settings applies when no saved layout exists. With reading
history enabled, Cove restores the layout along with the position and zoom.
Two Pages pairs 1–2, 3–4 and so on, centering an unpaired last page. Page keys
advance a spread. Space and the scroll wheel turn pages at the vertical edge.

**View → Crop Margins** hides 5%, 10% or 15% from each edge of every page
in the current tab. Off restores the whole page. Changing this setting
refits the width in continuous mode or the page/spread in paged modes.
Reading history remembers the setting per file. This is a fixed trim, so it
can hide content. Search still covers the entire page and marks a clipped
result as Cropped. Turn cropping off to read the full match. The source
file, presentations and printed pages keep their original margins.

Choose **View → Page Thumbnails** (⌘Shift+T) to open or close the left
sidebar. Select a page to jump to it. The selection follows the reader as
the current page changes. Thumbnails and the table of contents share the
same space. Switching panels preserves the current zoom and reading position
within the available scroll range.

Previews show the complete rotated source page in its original colors,
including margins hidden by the reader. Each open thumbnail sidebar uses
one separate render worker and an 8 MiB bitmap cache. It requests visible
rows and one neighbor on either side. Closing it releases these resources
after any active render completes.

Choose **View → Start Auto Scroll** or press A with the reader focused.
Use **View → Auto Scroll Speed** to select 15, 30, 60, 90 or 120 points per
second. The default is 30. Each tab keeps its speed until closed. During
playback, [ and ] change speed. The status bar or window title shows the
active rate. Space and Escape stop scrolling before their usual actions.

Continuous mode stops at the end. Single and paired layouts wait at the
bottom for one viewport's reading time before advancing a page or spread.
For example, a 600-point viewport at 30 pt/s waits 20 seconds. While visible
bitmaps load, motion pauses for up to 15 seconds and then stops. Clicking,
manual scrolling, resizing or leaving the active window stops playback.
Restart explicitly to continue from the current position.

Presentation shows one page at a time on a black background on the current
screen. Use the arrow keys, Space / Shift+Space, n / p, or left / right click.
Escape returns to the reader at the presented page.

Choose **File → Print…** (⌘P) to preview, choose a page range, paper size
and orientation, or use the system PDF menu. Each source page is centered
and fitted to the printable area with the reader's rotation. Spreads, screen
zoom, night colors, selection and search overlays do not affect the output.
The document decoder rasterizes each requested page at up to 300 dpi with a 16 megapixel
target limit and an 8192 pixel long-edge limit. A saved print PDF contains
page images, so the original text layer and links are not preserved.

| Key | Action |
|---|---|
| ⌘, | Open Settings |
| ⌘Shift+N | Toggle Night Reading |
| ⌘/ | Toggle the status bar |
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Continuous / single page / two pages / two pages (RTL) |
| ⌘Shift+P | Start presentation |
| ⌘P | Print the active document |
| Space / Shift+Space | Next / previous screen |
| A or ⌘Shift+A | Start or stop auto scroll |
| [ / ] | Slow down / speed up during auto scroll |
| Space or Escape | Stop auto scroll when active |
| j / k or ↓ / ↑ | Scroll down / up |
| n / p or PgDn / PgUp | Next / previous page |
| g / G or Home / End | First / last page |
| ⌘L | Go to a page by number (1 through the last page) |
| Ctrl+⌘F / F11 | Toggle full screen when macOS passes the key to Cove |
| ⌘= or ⌘+ / ⌘- / ⌘0 | Zoom in / out / actual size |
| ⌘9 / ⌘8 | Fit width / fit page |
| ⌘Shift+← / ⌘Shift+→ | Rotate left / right, preserving the current page |
| ⌘D | Add / remove the current page bookmark |
| ⌘Shift+D | Show / hide table of contents |
| ⌘Shift+T | Show / hide page thumbnails |
| ⌘C / ⌘A | Copy selection / select current page |
| ⌘F | Show search; type to search after a short delay |
| Return in search | Search, or jump to the next result |
| ⌘G / ⇧⌘G | Next / previous search result |
| ⌘X / ⌘V in a text field | Cut / paste |
| Esc | Close search and clear highlights, then leave full screen from the reader |
| ⌘O / ⌘T | Choose one or more documents to open in tabs |
| ⌘W | Close the current tab |
| ⌘Shift+[ / ⌘Shift+] | Previous / next tab |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab |

## Automated smoke tests

After building MuPDF, run the print regression without a printer or desktop.
It creates a three-page fixture, renders selected pages into an in-memory PDF
and checks the output against the original and neighboring pages. On a desktop,
also verify the native preview, range selection and cancellation.

```sh
./scripts/run-print-smoke.sh
```

Test shortcut routing and page input validation without a desktop session.
For interactive checks, try typing reading shortcuts in Find, then return
focus to the page and compare Space (one screen) with Page Down (one page).

```sh
swiftc App/Sources/CoveKeyHandler.swift Tests/CoreTests/KeyboardTests.swift -o build/keyboard-tests
build/keyboard-tests
swiftc App/Sources/CovePageLayout.swift App/Sources/CoveAutoScroll.swift \
  Tests/CoreTests/AutoScrollTests.swift -o build/auto-scroll-tests
build/auto-scroll-tests
swiftc App/Sources/CovePageLayout.swift Tests/CoreTests/LayoutTests.swift -o build/layout-tests
build/layout-tests
swiftc App/Sources/CovePageLayout.swift App/Sources/CovePageCache.swift App/Sources/CovePreferences.swift \
  Tests/CoreTests/PreferencesTests.swift -o build/preferences-tests
build/preferences-tests
swiftc App/Sources/CovePageLayout.swift App/Sources/CovePageCache.swift App/Sources/CovePreferences.swift \
  App/Sources/CoveAppearance.swift Tests/CoreTests/AppearanceTests.swift -o build/appearance-tests
build/appearance-tests
```

The appearance test checks the color matrix and reports a skip if Core Image
cannot render the unfiltered control. In a desktop session, use the layout
test below and inspect highlight colors, pinch previews and status bar changes.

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

For repeatable performance measurements, use a Release executable. Each
case starts five fresh processes with the same generated A4 PDF. The OS
file cache remains warm. Each JSON line includes raw samples, medians and
the maximum resident set size in bytes.

```sh
python3 scripts/benchmark.py "$COVE"
python3 scripts/benchmark.py "$COVE" --vector
python3 scripts/benchmark.py "$COVE" --desktop
```

Core mode measures 100 and 500 pages. It opens one document, reads every page
size and renders all pages sequentially at 1× through the 96 MiB bitmap cache.
`process_to_bitmap_ms` starts just before process creation, `open_to_bitmap_ms`
at document open and `first_render_ms` after reading page sizes. All three
end when the first bitmap returns. The vector case adds 1,000 rectangles per
page. Pass `--runs N` to change the sample count.

Desktop mode requires an interactive macOS session. It opens a 100-page PDF
with default reader settings and history disabled. It reports time to
`applicationDidFinishLaunching` and time from document open to the first
window display flush with all visible bitmaps ready (5 ms polling interval).
The flush cannot measure physical display latency. Desktop RSS covers startup
only. Use the scroll stress test below to measure sustained reader memory.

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

Compare indexed visibility against a full scan of 1,000 mixed-size pages.
The timings cover geometry queries only. The second test uses AppKit page
views without opening a window and requires the universal MuPDF build.

```sh
swiftc -O App/Sources/CovePageLayout.swift Tests/CoreTests/PageIndexTests.swift -o build/page-index-tests
build/page-index-tests
bash scripts/run-page-view-smoke.sh
```

Continuous layout keeps frames for all pages and mounts views for visible
pages and up to two neighbors on each side. Single and facing layouts mount
only pages in the active spread. The desktop scroll test checks the mounted
views at every step and reports the peak count.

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

The page view smoke script also exercises thumbnail generation on a
1,000-page PDF, including rapid jumps, rotation, cache reuse and shutdown.
The desktop layout test checks page selection in both directions and
switching between the two sidebar panels.

Test reading history without a window, then check close/reopen in a logged-in
macOS desktop session using the 100-page fixture generated above. The position test
also creates, restores and removes a bookmark. These tests use temporary
history files and skip macOS recent document updates. The tabs test also needs the navigation fixture.

```sh
swiftc App/Sources/CovePageLayout.swift App/Sources/CovePageCache.swift App/Sources/CoveReadingHistory.swift \
  Tests/CoreTests/ReadingHistoryTests.swift -o build/smoke/history-tests
build/smoke/history-tests
"$COVE" --reader-position-test build/smoke/100-page.pdf
"$COVE" --reader-layout-test build/smoke/100-page.pdf
"$COVE" --reader-tabs-test build/smoke/100-page.pdf build/smoke/p2c-navigation.pdf
```

Exercise repeated zoom/rotation, a sequential scan and re-rendering after
eviction. Use the generated fixtures with integral page sizes for this test.

```sh
python3 Tests/fixtures/make_fixture.py --pages 100 --vector --output build/smoke/vector.pdf
xcrun clang++ -std=c++17 -fobjc-arc -O2 -ICore/include -Ithird_party/mupdf/include \
  Tests/CoreTests/DisplayListTests.mm Core/src/CoveDocument.mm \
  build/mupdf/universal/libmupdf.a build/mupdf/universal/libmupdf-third.a \
  -lcompression -framework Foundation -framework CoreGraphics -o build/smoke/display-list-tests
build/smoke/display-list-tests build/smoke/vector.pdf
```

Check natural CBZ ordering, multipage EPUB and FB2 layout, concurrent rendering,
Chinese search and rotated highlights using temporary fixtures. Optionally add
`--font path/to/font.woff2` with a distinctive Latin typeface to compare renders.

```sh
python3 Tests/CoreTests/format_smoke.py "$COVE"
```

## Current limits

The display-list limit counts pages, so memory use varies with page complexity. Additional document formats remain planned. Text selection is limited to one page at a time, and search/selection operate on MuPDF-extractable text, so scanned pages without a text layer require OCR. Interactive checks for smooth scrolling, visual placeholder behavior, zoom clarity, Finder integration, drag-selection feel, and memory use with complex real-world documents still require running the AppKit UI manually.
