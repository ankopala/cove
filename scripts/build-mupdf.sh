#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MUPDF_DIR="$ROOT_DIR/third_party/mupdf"
BUILD_DIR="$ROOT_DIR/build/mupdf"
DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

REQUIRED_SUBMODULES=(
  thirdparty/jbig2dec
  thirdparty/mujs
  thirdparty/freetype
  thirdparty/gumbo-parser
  thirdparty/harfbuzz
  thirdparty/libjpeg
  thirdparty/lcms2
  thirdparty/openjpeg
  thirdparty/zlib
  thirdparty/cmark-gfm
)

if [[ ! -f "$MUPDF_DIR/Makefile" ]]; then
  echo "MuPDF source not found. Run: git submodule update --init third_party/mupdf" >&2
  exit 1
fi

for tool in xcrun make git lipo; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Required tool not found: $tool" >&2
    exit 1
  fi
done

if [[ "${COVE_SKIP_SUBMODULE_UPDATE:-0}" != "1" ]]; then
  git -C "$MUPDF_DIR" -c http.version=HTTP/1.1 \
    submodule update --init --depth 1 "${REQUIRED_SUBMODULES[@]}"
fi

mkdir -p "$BUILD_DIR"

for ARCH in arm64 x86_64; do
  ARCH_DIR="$BUILD_DIR/woff2/$ARCH"
  ARCH_FLAGS="-arch $ARCH -isysroot $SDK_PATH -mmacosx-version-min=$DEPLOYMENT_TARGET"

  echo "==> Building MuPDF $ARCH (macOS $DEPLOYMENT_TARGET+)"
  mkdir -p "$ARCH_DIR"

  FREETYPE_BUILD_CFLAGS="-DFT_CONFIG_OPTION_USE_BROTLI -I$ROOT_DIR/scripts/freetype" \
  make -C "$MUPDF_DIR" -j"$JOBS" \
    OS=Darwin \
    build=release \
    shared=no \
    OUT="$ARCH_DIR" \
    CC="$(xcrun --find clang)" \
    CXX="$(xcrun --find clang++)" \
    AR="$(xcrun --find ar)" \
    RANLIB="$(xcrun --find ranlib)" \
    XCFLAGS="$ARCH_FLAGS" \
    XCXXFLAGS="$ARCH_FLAGS" \
    XLDFLAGS="$ARCH_FLAGS" \
    HAVE_X11=no \
    HAVE_GLUT=no \
    HAVE_CURL=no \
    HAVE_LIBCRYPTO=no \
    USE_SYSTEM_LIBS=no \
    USE_TESSERACT=no \
    USE_ZXINGCPP=no \
    barcode=no \
    extract=no \
    brotli=no \
    libs

  for LIB in libmupdf.a libmupdf-third.a; do
    test -s "$ARCH_DIR/$LIB"
    lipo "$ARCH_DIR/$LIB" -verify_arch "$ARCH"
  done
done

UNIVERSAL_DIR="$BUILD_DIR/universal"
mkdir -p "$UNIVERSAL_DIR"

for LIB in libmupdf.a libmupdf-third.a; do
  rm -f "$UNIVERSAL_DIR/$LIB"
  lipo -create \
    "$BUILD_DIR/woff2/arm64/$LIB" \
    "$BUILD_DIR/woff2/x86_64/$LIB" \
    -output "$UNIVERSAL_DIR/$LIB"
  lipo "$UNIVERSAL_DIR/$LIB" -verify_arch arm64
  lipo "$UNIVERSAL_DIR/$LIB" -verify_arch x86_64
  lipo -info "$UNIVERSAL_DIR/$LIB"
done

echo "Universal MuPDF libraries are ready in $UNIVERSAL_DIR"
