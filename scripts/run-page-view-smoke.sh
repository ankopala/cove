#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build/smoke
python3 Tests/fixtures/make_fixture.py --pages 1000 --output build/smoke/thumbnail-pages.pdf
python3 -B - <<'PYTHON'
import sys
sys.path.insert(0, "Tests/CoreTests")
from epub_navigation import make_book
from epub_vertical import make_vertical
for mode in ("vertical-rl", "vertical-lr"):
    paragraph = ''.join('水' * 29 + f'<span style="writing-mode:horizontal-tb">W<b>iM</b><i>i</i>{n:02}</span>'
                        for n in range(45))
    make_vertical(f"build/smoke/{mode}.epub", f"body{{writing-mode:{mode}}}",
                  '<p><a href="#note">开篇</a>山川河流标记<br/>另一列'
                  '<a href="#note" style="writing-mode:horizontal-tb">E<b>PU</b>B</a></p>'
                  + '<p>' + paragraph + '<span id="note">注释</span></p>', linked=True)
    # Cross style boundaries inside a word and across automatic breaks.
    words = '<br/><br/>'.join([' '.join(['天<b>地  \t玄</b>黃'] * 10)] * 70)
    columns = '<br/><br/>'.join(['天<b>地玄</b>黃' * 10] * 70)
    make_vertical(f"build/smoke/wrapped-{mode}.epub",
                  f"body{{writing-mode:{mode}}}a{{writing-mode:horizontal-tb;width:2em}}",
                  '<p><a href="#last">' + words + '</a></p><p id="last">末尾</p>', linked=True)
    make_vertical(f"build/smoke/columns-{mode}.epub",
                  f"a{{writing-mode:{mode};height:2em}}",
                  '<p><a href="#last">' + columns + '</a></p><p id="last">末尾</p>', linked=True)
    label = ('<a class="label" href="#target"><b><i>甲乙丙丁</i></b></a>' if mode == "vertical-rl"
             else '<span class="label"><a href="#target"><strong>甲乙丙丁</strong></a></span>')
    make_vertical(f"build/smoke/inline-{mode}.epub",
                  f".label{{display:inline-block;writing-mode:{mode};height:2em}}",
                  f'<p>读{label}志</p>'
                  '<p id="target">正文<span class="label"><em>春か\u3099ハ\u309a秋</em></span></p>'
                  '<p><a class="label" href="#target">天地<b>玄黃宇宙</b>洪荒<em>日月</em>盈昃</a></p>', linked=True)
make_book("build/smoke/reflow.epub", notes=True, progression="rtl")
for direction in ("ltr", "default", "invalid"):
    make_book(f"build/smoke/{direction}.epub", progression=direction)
make_book("build/smoke/typography.epub", typography=True)
PYTHON
objects=()
for source in Core/src/Cove*.mm; do
  object="build/smoke/page-view-$(basename "$source" .mm).o"
  xcrun clang++ -std=c++17 -fobjc-arc -O2 -ICore/include -Ithird_party/mupdf/include \
    -c "$source" -o "$object"
  objects+=("$object")
done
xcrun swiftc -O -module-cache-path build/smoke/PageViewModules \
  -I Core -Xcc -fmodule-map-file=Core/module.modulemap \
  App/Sources/Cove*.swift Tests/CoreTests/PageViewTests.swift "${objects[@]}" \
  -Lbuild/mupdf/universal -lmupdf -lmupdf-third -lc++ -lcompression -framework ImageIO -framework CoreGraphics -framework CoreFoundation -o build/smoke/page-view-tests
build/smoke/page-view-tests build/smoke/thumbnail-pages.pdf build/smoke/reflow.epub build/smoke/typography.epub
