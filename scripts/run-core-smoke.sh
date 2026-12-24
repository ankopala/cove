#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB_DIR="$ROOT_DIR/build/mupdf/universal"
SMOKE_DIR="$ROOT_DIR/build/smoke"
INPUT="${1:-$ROOT_DIR/Tests/fixtures/p0-smoke.pdf}"
OUTPUT="${2:-$SMOKE_DIR/p0-page-1.png}"

for LIB in libmupdf.a libmupdf-third.a; do
  if [[ ! -s "$LIB_DIR/$LIB" ]]; then
    echo "Missing $LIB_DIR/$LIB. Run scripts/build-mupdf.sh first." >&2
    exit 1
  fi
done

mkdir -p "$SMOKE_DIR"

xcrun clang \
  -std=c11 \
  -O2 \
  -arch arm64 \
  -arch x86_64 \
  -mmacosx-version-min=13.0 \
  -I"$ROOT_DIR/third_party/mupdf/include" \
  "$ROOT_DIR/Tests/CoreTests/cove_render_smoke.c" \
  "$LIB_DIR/libmupdf.a" \
  "$LIB_DIR/libmupdf-third.a" \
  -lc++ -lcompression -framework ImageIO -framework CoreGraphics -framework CoreFoundation \
  -lm \
  -o "$SMOKE_DIR/cove-render-smoke"

lipo "$SMOKE_DIR/cove-render-smoke" -verify_arch arm64
lipo "$SMOKE_DIR/cove-render-smoke" -verify_arch x86_64
"$SMOKE_DIR/cove-render-smoke" "$INPUT" "$OUTPUT"

test -s "$OUTPUT"
sips --getProperty format --getProperty pixelWidth --getProperty pixelHeight "$OUTPUT"
