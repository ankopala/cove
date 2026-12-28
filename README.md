<img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" height="112" alt="Cove app icon">

# Cove

Cove is a keyboard-driven document reader for macOS 13 and later. Open PDFs,
DjVu books, EPUB, FB2, CBZ comics, XPS/OXPS and images in native tabs.
Read continuously or in single and paired pages, including right-to-left
spreads. Save bookmarks, crop margins for reading or follow a document with
adjustable auto scroll.

Cove uses AppKit, MuPDF and DjVuLibre. The current build is intended for
local testing. It uses an ad hoc signature and has not been notarized.

**License:** [AGPL-3.0](LICENSE). MuPDF is statically linked; Cove preserves the MuPDF/Artifex copyright and license notices. The app also links DjVuLibre (GPL-2.0-or-later) and bundles its COPYING and COPYRIGHT files.

## Build

Requirements: macOS 13 or newer, Xcode with the macOS SDK, Python 3, Git, and GNU Make.

```sh
git submodule update --init --depth 1 third_party/mupdf
./scripts/build-mupdf.sh
./scripts/build-djvu.sh
./scripts/run-core-smoke.sh

xcodebuild -project App/Cove.xcodeproj -scheme Cove \
  -configuration Release -derivedDataPath build/DerivedData \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
```

Release uses `com.ankopala.cove.reader` and Debug uses `com.ankopala.cove.debug`.
The first Release launch imports reader settings from `com.ankopala.cove`
if the new domain has none. Both configurations still use the same files in
`~/Library/Application Support/Cove/` for reading positions, bookmarks and sessions.
Avoid running both at once when saving a session.

Check the compiled app icon, notices, CPU architectures and local signature
integrity after building. This check does not establish Developer ID signing
or notarization.

```sh
python3 Tests/CoreTests/app_bundle.py build/DerivedData/Build/Products/Release/Cove.app
```

MuPDF is pinned to tag `1.28.7`. The build produces `arm64`, `x86_64`, and universal static libraries under `build/mupdf/`.

Rebuild MuPDF and then the app after pulling changes to EPUB navigation, page progression, search, Chinese line breaking, font handling, ruby or vertical layout.
The build applies `scripts/mupdf/epub-navigation.patch` to a build-directory
copy of the pinned parser. The MuPDF checkout stays unchanged.

FreeType decodes WOFF2 through the macOS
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
python3 -B Tests/CoreTests/epub_fonts.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_ruby.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_vertical.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_search.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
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

Pinch gestures resize the existing page bitmaps around a fixed point. Each
gesture starts at the exact scale left by the previous one. Only the bitmap
resolution is rounded to a 25-percentage-point step during a pinch. New
renders are requested after the gesture, when the visible pages or resolution
have changed. The old bitmaps stay visible while replacements arrive.

P2c adds a hierarchical table-of-contents sidebar, internal-link hit testing and
destination navigation, and mouse text selection with quad-accurate highlighting
and clipboard copying. Drag across pages in continuous mode or across a
two-page spread. Hold the pointer beyond the viewport to scroll while selecting.
⌘C copies in document order even when dragging backwards. ⌘A selects the current
page. HTTP(S) and mailto links open
externally; unsupported external schemes are ignored.

P2d saves the current page, page-relative scroll position, zoom and rotation on
window close or normal quit. Records are keyed by local file path in
`~/Library/Application Support/Cove/recent.json`. Moving a file starts a new
record. Missing history or an out-of-range page uses the default zoom.

P2e keeps the four most recently rendered MuPDF display lists per worker.
Zoom and rotation reuse drawing commands independently of the bitmap cache.
If recording or replay fails, Cove retries with direct page rendering.

P2f adds CBZ comics, EPUB and FictionBook (.fb2) to the open panel and Finder
document declarations alongside PDF, XPS/OXPS and images. EPUB and FB2 open
at A5 with 11 pt base type. FB2 keeps its A5 pagination.

Cove uses macOS ImageIO to decode WebP images, both standalone and inside
CBZ archives. WebP pages follow the same natural filename order as JPEG and
PNG pages. Animated WebP images display their first frame.

Cove reads enhanced EPUBs as static pages. When the package declares
audio, video, synchronized narration or scripted content, hover over
**Static EPUB** on the left of the status bar for details. This label
describes playback and scripting limitations. Text can still reflow.

- Video posters, author-provided transcripts and `noscript` content remain
  readable. Cove does not play audio or video, follow SMIL timing, or run
  JavaScript. Media without a poster or fallback can show a placeholder.
- For a media chapter, Cove follows up to 16 manifest fallback references
  to find a readable HTML or image alternative. A missing alternative
  leaves a notice at that chapter's position.
- Cove cannot unlock protected books. If the package is readable, chapters
  identified as protected by the archive show a notice so other chapters
  remain accessible. A protected package document prevents opening the book.

EPUB image chapters follow the book’s spine order. Cove does not insert a
separate page for cover metadata alone. External SVG files resolve linked
images relative to the SVG file, while inline SVG uses the chapter directory.
Images honor CSS `max-width` and `max-height` while retaining the proportions
of the requested image box. Percentage limits use the available content
width and page height. Background and border colors accept comma-separated
RGB/RGBA and space-separated RGB with slash alpha. Block and table-cell backgrounds support one image layer, resolved relative
to the linked stylesheet or the chapter. Use standard positions, explicit
sizes, `contain`, `cover`, `repeat`, `repeat-x`, `repeat-y` or `no-repeat`.
A missing image leaves the background color visible.

In horizontal left-to-right text, a single leading image with `float:left`
or `float:right` can wrap text in its own paragraph. Positive margins are
included. If the image or the first word does not fit, Cove uses the normal
flow. The next paragraph starts below the image. Multiple simultaneous floats,
cross-paragraph wrapping and layered backgrounds are not supported.

Tables resolve percentage columns against the table width after cell spacing.
Fixed column widths can shrink to accommodate neighboring text and images.
Rows taller than a page can continue across page breaks. Very long unbreakable
words can still force a table beyond the available width.

Rebuild MuPDF before rebuilding the app after updating these patches.

Use **View → EPUB Page Size** to choose how an EPUB is paginated.

- **Adaptive Width** (default) fits the reading area horizontally and keeps
  the page height at 595 pt.
- **Adaptive Width & Height** fits both dimensions to the reading area.
- **A4**, **A5**, **A6** and **Custom…** keep the page size fixed when the
  window or sidebar changes size. Custom width and height each accept whole
  numbers from 100 to 4096 pt.

Adaptive sizing waits 180 ms after resizing stops. If a queued or running
reflow takes longer than 150 ms after that delay, **Reflowing…** appears in
the status bar or, when the bar is hidden, the window title. You can keep
reading the existing pages. A newer request cancels obsolete work between
chapters during pagination and between pages during size collection. A long
single chapter can still take time to finish.

Adaptive sizing accounts for zoom,
cropping and the gutter between facing pages. At 90° and 270° rotation,
adaptive sizing pauses until the pages are upright or upside down again.
With **Remember reading position and zoom** enabled, Cove remembers each
book's page size (including custom dimensions) and the four **View** settings
below. Changes apply to the active book. When the preference is off, Cove
skips reading and saving these choices.

| Control | Options |
| --- | --- |
| EPUB Text Size | 9, 11, 14, 18 or 22 pt |
| EPUB Line Spacing | Book Default, 1.2×, 1.5×, 1.8× or 2× |
| EPUB Page Margins | Book Default, 8, 16, 24 or 32 pt on all four sides |
| EPUB First Line Indent | Book Default, None, 1 em or 2 em |

Line spacing sets the line height relative to the text size in common body
elements. Page margins control the outer page box. First Line Indent applies
to the first line of each HTML paragraph (`p`) and scales with its font size.
It preserves literal spaces in the text, which can add to the indentation.
Each **Book Default** option resets only that setting. Choose **View → Reset
EPUB Typography** to return to 11 pt and the book's line spacing, margins
and indentation in one step. This keeps the page size and zoom. Books without
saved typography use these defaults. Cove uses the saved text anchor to find
your place again.

When a chapter's HTML root has neither `lang` nor `xml:lang`, it inherits
the first nonblank `dc:language` in the EPUB package. Language tags on
paragraphs and spans override the inherited language. In Chinese text,
Cove treats “ and ” as opening and closing punctuation and keeps · and ・
off the start of a wrapped line.

For Chinese font fallback, an explicit Hans or Hant script takes precedence
over the region. CN and SG select Simplified Chinese, while TW, HK and MO
select Traditional Chinese. A bare `zh` leaves the script unspecified.

Cove matches embedded `@font-face` family names case-insensitively and
tries font URLs in order, skipping missing or invalid files. It skips
`local()` without looking up installed fonts. If an embedded Latin font
lacks Chinese glyphs, the bundled Source Han Serif supplies them.

Cove places simple ruby readings above horizontal text and to the right
of vertical text in either column order. Set `ruby-position: under` on
`ruby` or an ancestor to place readings below or to the left instead.
`over` restores the default side. Cove also accepts the `-epub-` and
`-webkit-` prefixes and the legacy values `before` and `after`.
Each line reserves space on both sides when it contains both placements.

For example, `<ruby>重庆<rt>chóng qìng</rt></ruby>` keeps 重庆 together
when wrapping. Search and copy use the base text. A ruby element can
contain several such pairs, with optional `rb` and `rp` tags. Each base
supports up to eight Han characters and each plain-text reading up to
128 UTF-8 bytes. Longer or more complex sequences fall back to inline
content.

EPUB chapters can set `writing-mode: vertical-rl` or `vertical-lr` on
`html` or `body`. Cove also recognizes the `-epub-` and `-webkit-` prefixes.
Text flows down the page, with columns starting on the right or left.
Han characters and images stay upright, and Latin runs turn sideways.
Cove uses the font's OpenType vertical alternates for common punctuation
and Japanese kana. For punctuation without an alternate, it tries the
corresponding Unicode vertical form in the same font, then a fallback
font. In vertical Chinese text, Cove displays curly quotes around Han
text as corner marks. For example, “外‘内’文” appears as 「外『内』文」.
Search and copy keep the original curly quotes. The conversion uses
nearby text and language tags, so quotes split across markup or spaces
may be ambiguous.
A middle dot between Han characters in one text run uses a full-width
centered mark in vertical text. Search and copy preserve the original dot.

Vertical chapters honor CSS `letter-spacing` lengths such as `0.25em` and
`2pt`. Use `normal` to reset inherited spacing. Spacing applies between
glyph clusters, with each combined number or inline horizontal label
counting as one cell. Cove limits spacing to −0.5em through 4em and
limits negative spacing further for narrow glyphs. Horizontal chapters
keep their existing spacing.

Search, selection and links follow the columns. Different chapters can use
different writing modes.

In vertical chapters, a short inline label such as
`<span style="writing-mode:horizontal-tb">EPUB</span>` reads left to right.
The label keeps its natural width and widens the column as needed. It stays
together when wrapping. A label can contain one to six ASCII letters and
digits or one to six Han characters. For example,
`<span style="writing-mode:horizontal-tb">E<b>PU</b>B</span>` keeps the
middle letters bold. The six-character limit applies to the entire label
unless the book specifies a wrapping width as described below.

For longer horizontal passages in a vertical chapter, Cove reads a
positive font-relative width up to 12 em on an inline or inline-block
element. For example,
`<span style="writing-mode:horizontal-tb;width:2em">天地玄黃宇宙洪荒</span>`
normally puts two Han characters on each row. Rows fill the column from
top to bottom and can continue in the next column or on the next page.
Cove uses glyph advances to fit each row and always places at least one
character. A single row can therefore exceed a very narrow width.

This wrapping accepts Han characters mixed with ASCII letters, digits
and common punctuation. Cove can wrap between Han characters and English
words even without spaces. A trailing space at an automatic break remains available to
search and copy without affecting the visible alignment. Search and copy
can span automatic column breaks within a page. Search is still page by page.

In horizontal chapters, an inline or inline-block element can contain a
vertical label of up to six cells. A positive fixed or font-relative
height lets up to twelve cells wrap as a unit. Labels can mix Han
characters, hiragana, katakana and common CJK punctuation.
For example, `<span style="writing-mode:vertical-rl;height:2em">甲乙丙丁</span>`
puts 甲乙 on the right and 丙丁 on the left. Use `vertical-lr` to start
on the left. Without a positive fixed or font-relative height, the label
occupies one column. Cove tries to keep opening brackets with the
following character and closing marks, small kana and long vowel marks
with the preceding character. When no such break fits, the height limit
takes priority. The surrounding line grows to fit the label, which wraps
as a unit. Search highlights follow the displayed columns, and selection
copies the original text.

For vertical passages longer than twelve cells, use a positive
font-relative height up to 12 em. Cove fills complete
columns, then wraps between columns onto the next line or page. Each
line starts on the right for `vertical-rl` and on the left for
`vertical-lr`. A short final column aligns to the top. Highlighting and
copying follow the source order in both directions. Longer passages with
fixed point heights or percentage heights keep the
surrounding layout.

A kana followed by a combining dakuten or handakuten (U+3099 or U+309A)
occupies one cell when Unicode defines a composed form. For example,
`が` and `か` followed by U+3099 look the same and match the same search.
Copying preserves the original code points. Unsupported combinations
retain the normal layout. In a vertical passage with the height described
above, each ASCII letter or digit occupies one upright cell.

Both wrapping directions support changes in font family, weight or style
inside `span`, `b`, `strong`, `i` and `em`. With `white-space: normal`,
Cove collapses runs of ASCII spaces, tabs and source line endings, even
across style boundaries. A space occupies one cell in vertical text.

In both directions, Cove tries to keep an opening bracket with the next
character and a closing mark with the preceding one. It keeps English
words, contractions such as `don't` and numbers such as `3.14` together
when they fit. If no legal break fits, the size limit takes priority.

A `<br/>` between text runs starts a new local row or column.
For example, `<span style="writing-mode:horizontal-tb;width:6em">天A2<br/>B3地</span>`
keeps both rows in the surrounding vertical column when they fit. Search
and copy treat a break as a space. Each additional consecutive break
leaves one blank row or column. Leading or trailing breaks use ordinary
HTML layout. These rules require the font-relative width or height
described above.

Both kinds of label allow a single text node inside nested inline elements
(`span`, `a`, `em`, `strong`, `b` and `i`). For example,
`<span style="writing-mode:vertical-rl;height:2em"><b>甲乙丙丁</b></span>`
keeps the two columns and bold type. The nearest explicit writing mode
takes precedence. A height in em uses the font size of the element that
establishes the vertical label.

Both directions support adjacent runs. In a vertical label such as
`<span style="writing-mode:vertical-rl;height:2em">甲<b>乙丙</b>丁</span>`,
the bold text spans two columns. The runs can vary in font family, weight
and style. A link can wrap the whole label. Runs with separate links,
fragment targets, colors or font sizes keep their ordinary HTML layout.

For tate-chu-yoko, a simple inline element with `text-combine-upright: all`
can place one to four ASCII letters or digits in a single upright cell.
For example, `第<span style="text-combine-upright:all">12</span>章` keeps
12 horizontal. The older `-epub-text-combine: horizontal` and
`-webkit-text-combine: horizontal` forms also work. Use
`text-combine-upright: digits 4` to combine decimal runs of up to four
digits within a text node. The limit can be 2, 3 or 4 and defaults to 2.
Longer runs keep their normal orientation. Use `none` to disable inherited
combining. Horizontal chapters are unaffected.

Cove reads `page-progression-direction="rtl"` from the EPUB spine.
In these books, ⌘3 puts the earlier page on the right and ⌘4 puts it on
the left. The Two Pages default follows the book, while Two Pages (RTL)
always opens right-to-left. Saved layouts take precedence. Other books
use left-to-right progression unless you choose a right-to-left spread.

With the EPUB reader focused, the left arrow advances in a right-to-left
book and the right arrow goes back. In a spread the arrows follow its
visible direction, including manual overrides. Presentation uses the
same mapping. Page Down and n always advance in document order.

EPUB search can match a phrase split by automatic wrapping on the same
page, including Chinese text with ruby. Each matching line is highlighted
as part of one result. Spaces, explicit line breaks and paragraph boundaries
still separate words. Search does not span pages.

Cove prepares the new pagination in the background. You can continue
reading while it works. Only the latest request can replace the current
pages. When the layout changes, Cove restores the position you reached,
clears the text selection and reruns an open search without jumping to
the first result.

EPUB support is under active development. EPUB 3 prefers the XHTML table
of contents and EPUB 2 prefers NCX. If the preferred navigation file is
missing or yields no entries, Cove tries the alternative. A missing table
of contents can leave the sidebar empty while the chapters remain readable.
Use View → Back (⌘[) after following a footnote, even when the book
has no return link. View → Forward (⌘]) revisits the position you left.
Each tab remembers up to 64 jumps until it closes. Ordinary scrolling
does not add entries.

EPUB history and bookmarks store a chapter and content offset alongside
the page and viewport. Older history gains an anchor on the next save.
Editing bookmarks upgrades eligible older marks for that book in the same
write. Pages without a usable anchor retain their page-based position.
Anchors assume unchanged chapter order and content.

The reader passes the same page dimensions, base font size, line spacing,
margins and first-line indent to its independent rendering, search and thumbnail workers.
Each worker opens its own MuPDF document using an in-memory index of chapter
page counts from that layout. Changing layout produces a new index. If the
file identity, size or timestamps change, workers fall back to normal pagination.
The index is never written to disk.
Complex layouts and multilingual typography still need further testing.

Cove reads EPUB 3 `rendition:layout` and spine overrides. A pre-paginated
XHTML chapter with a numeric viewport keeps one page at the declared size.
Use zoom to resize that page. Font and page presets still apply to flowing
chapters in the same book. Fixed image chapters use intrinsic dimensions.
Missing or invalid sizes fall back to reflow. Each axis must be between
72 and 16,384 units and the canvas may contain at most 32 million square
units. Content beyond a fixed page is clipped. Complex CSS positioning
and scripted pages may not match the publisher's layout.

In horizontal EPUB chapters, Cove lays out basic Presentation MathML inline
or as centered display equations. Supported elements include token text,
rows, fractions, square roots, subscripts and superscripts. The first child
of a supported `semantics` expression supplies the visible and searchable
content. Vertical writing, unsupported elements such as matrices, and
malformed expressions use the standard HTML text layout. The MathML
test checks rendered geometry and text search in generated EPUBs.

To audit a local book, append its path to the `epub_audit.py` command below.
The audit also compares every cached page size with the bounds of the loaded
page under both layouts.
The test compares A5 at 11 pt with a 320 × 480 pt page at 14 pt. It samples
one eligible internal link per source page and checks Back and Forward
after remapping the navigation history to the new layout. It also checks
outline destinations, resolves midpoint anchors after reflow and compares
the letters and numbers returned by Select All across every page. Pages
without anchors are counted separately. The comparison ignores punctuation
and whitespace. It detects changes between layouts, so content missing
from both layouts still needs independent checks against the source.
A multi-column table split across pages can change the selection order.
The audit reports the first differing pages even if character counts match.
For inspection, `--core-render-test` accepts a book, output PNG, scale,
rotation, page width, page height, one-based page number and base font size.

Test navigation, nested Chinese headings, encoded relative links, fallback
and final chapter search with generated EPUB 2 and 3 books. The EPUB 3
footnote fixture checks same-page anchors, cross-chapter notes and backlinks.
Additional cases place raised text, image links and wrapped references at
page boundaries. The table test checks each column across page breaks in
both layouts. To inspect internal links use `--core-links-json BOOK [narrow]`.
An unresolved link reports page -1 and a null destination coordinate.
It also serializes a reading position, reopens the book with every menu
preset and two additional page sizes, and compares the restored line
against independent text search results.
For each layout it verifies the background search page count and hit
coordinates, then compares full-page and thumbnail pixels with direct
renders at the corresponding scales.

```sh
python3 -B Tests/CoreTests/epub_audit.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_media.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_fixed.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_mathml.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_tables.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_backgrounds.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_css.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 -B Tests/CoreTests/epub_images.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
python3 Tests/CoreTests/epub_navigation.py build/DerivedData/Build/Products/Release/Cove.app/Contents/MacOS/Cove
```

P3a groups documents into native macOS tabs. Select multiple files in Open or
drop another file on a reader. Reopening a path selects its existing tab.
Use Window → Move Tab to New Window to separate documents.

EPUB files open in a loading tab while Cove paginates up to two books in
the background. Reopening the same path selects its loading tab. Use Cancel
or Escape to stop opening a book, or close its tab with ⌘W. Cancelling the
only pending book with Cancel or Escape returns to the welcome window.
Session restoration reserves tab positions before pagination finishes.
Successful opens replace the loading view in place without selecting the
tab again.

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
even when automatic position saving is disabled. If EPUB reflow brings
several bookmarks onto one page, each has a numbered menu entry. Rename
and Remove let you choose which one to edit. Moving a file changes its key.
Cove resolves anchors before hiding out-of-range bookmarks. A damaged
bookmark file is left untouched.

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
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Continuous / single page / two pages in book order / opposite spread direction |
| ⌘Shift+P | Start presentation |
| ⌘P | Print the active document |
| Space / Shift+Space | Next / previous screen |
| A or ⌘Shift+A | Start or stop auto scroll |
| [ / ] | Slow down / speed up during auto scroll |
| Space or Escape | Stop auto scroll when active |
| j / k or ↓ / ↑ | Scroll down / up |
| ← / → | Turn EPUB pages according to the reading direction |
| n / p or PgDn / PgUp | Next / previous page |
| g / G or Home / End | First / last page |
| ⌘[ / ⌘] | Back / forward after following a link, outline entry, bookmark or page-number jump |
| ⌘L | Go to a page by number (1 through the last page) |
| Ctrl+⌘F / F11 | Toggle full screen when macOS passes the key to Cove |
| ⌘= or ⌘+ / ⌘- / ⌘0 | Zoom in / out / actual size |
| ⌘9 / ⌘8 | Fit width / fit page |
| ⌘Shift+← / ⌘Shift+→ | Rotate left / right, preserving the current page |
| ⌘D | Add / remove the current page bookmark |
| ⌘Shift+D | Show / hide table of contents |
| ⌘Shift+T | Show / hide page thumbnails |
| ⌘C / ⌘A | Copy selection / select current page |
| ⌘F | Show search. Type to search after a short delay. Click × at the far right or press Esc to close. |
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
case starts five fresh processes with the same input by default. The OS
file cache remains warm. Each JSON line includes raw samples, medians and
the maximum resident set size in bytes.

```sh
python3 scripts/benchmark.py "$COVE"
python3 scripts/benchmark.py "$COVE" --vector
python3 scripts/benchmark.py "$COVE" --desktop
python3 scripts/benchmark.py "$COVE" --epub "$BOOK" --query "$TERM" --runs 3
```

Core mode measures 100 and 500 pages. It opens one document, reads every page
size and renders all pages sequentially at 1× through the 96 MiB bitmap cache.
`process_to_bitmap_ms` starts just before process creation, `open_to_bitmap_ms`
at document open and `first_render_ms` after reading page sizes. All three
end when the first bitmap returns. The vector case adds 1,000 rectangles per
page. Pass `--runs N` to change the sample count.

For EPUB, set `BOOK` to a local EPUB path and `TERM` to a search term.
`open_ms` includes opening the document and paginating its chapters.
`sizes_ms` measures collecting page sizes from the chapter bounds computed
during pagination. These include margins, fixed canvases and vertical text
transforms. `first_render_ms` measures rendering the first page. These three
intervals add up to `open_to_bitmap_ms` for each run. After the first bitmap,
`worker_open_ms` and `unindexed_worker_open_ms` time one additional document
open with and without the chapter index, respectively. Both check the page
count and exclude rendering, thread startup and UI work. `reflow_ms`
measures a second pagination at 320 × 480 pt with 14 pt type while keeping
the original document open. `search_ms` scans the original pages synchronously
and counts hits. The script checks that both page counts and the hit count
stay consistent across runs. These timings exclude AppKit display, search
result presentation and scroll performance.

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

Simulate 60 incremental pinch events in a desktop window. Check for no
renders during the gesture, one final render generation, anchor preservation
and continuous scale across small consecutive gestures. For a trackpad check,
stop between zoom steps, lift both fingers, then pinch again at the same point.
Check the first frame and the release at a page edge as well as in the center.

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

The page view smoke script checks adaptive and fixed EPUB page sizes, recovery after a
failed request, rapid resizes, cancellation before delivery and relocation
in a generated book. It measures line height, page insets and footnote
destinations against a chapter with its own styles. A Chinese fixture checks
punctuation at line boundaries, nested language changes and first-line
indentation at 12 and 18 pt. The script also exercises thumbnail generation on a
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
# Also compare peak memory for 12 and 36 long WebP pages in fresh processes.
python3 Tests/CoreTests/format_smoke.py "$COVE" --webp-memory
```

## Current limits

The display-list limit counts pages, so memory use varies with page complexity. Additional document formats remain planned. Search and selection operate on MuPDF-extractable text, so scanned pages without a text layer require OCR. Interactive checks for smooth scrolling, visual placeholder behavior, zoom clarity, Finder integration, drag-selection feel, and memory use with complex real-world documents still require running the AppKit UI manually.
