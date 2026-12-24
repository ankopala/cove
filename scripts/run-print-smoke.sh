#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build/smoke
python3 Tests/fixtures/make_fixture.py --pages 3 --navigation --output build/smoke/print-source.pdf

xcrun clang++ -std=c++17 -fobjc-arc -O2 -ICore/include -Ithird_party/mupdf/include \
  -c Core/src/CoveDocument.mm -o build/smoke/print-document.o
xcrun swiftc -O -module-cache-path build/smoke/PrintModules \
  -I Core -Xcc -fmodule-map-file=Core/module.modulemap \
  App/Sources/CovePrintView.swift Tests/CoreTests/PrintTests.swift build/smoke/print-document.o \
  -Lbuild/mupdf/universal -lmupdf -lmupdf-third -lc++ -lcompression -framework ImageIO -framework CoreGraphics -framework CoreFoundation -o build/smoke/print-tests

build/smoke/print-tests build/smoke/print-source.pdf
