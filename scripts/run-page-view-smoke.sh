#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build/smoke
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
  -Lbuild/mupdf/universal -lmupdf -lmupdf-third -lc++ -lcompression -o build/smoke/page-view-tests
build/smoke/page-view-tests
