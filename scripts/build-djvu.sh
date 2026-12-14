#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
out="$root/build/djvu"
version=3.5.30.1
mkdir -p "$out"
cd "$out"
if [[ ! -f djvu.tar.xz ]]; then
  curl -fL --retry 2 "https://deb.debian.org/debian/pool/main/d/djvulibre/djvulibre_${version}.orig.tar.xz" -o djvu.tmp
  mv djvu.tmp djvu.tar.xz
fi
echo "e38eae20427fa7b17787482f1dd00e88b173913d59f5f8bc5175ee40a02872f2  djvu.tar.xz" | shasum -a 256 -c -
tar xf djvu.tar.xz
src="$out/djvulibre-$version/libdjvu"
# Fixed macOS 13+ feature set for both target slices. Reuse MuPDF's JPEG library.
cat > config.h <<CONFIG
#define DJVULIBRE_VERSION "$version"
#define DIR_DATADIR "/usr/share"
#define UNIX 1
#define AUTOCONF 1
#define HAS_WCHAR 1
#define HAS_WCTYPE 1
#define HAS_MBSTATE 1
#define HAS_MEMMAP 1
#define HAS_CTRL_C_IN_ERR_MSG 1
#define NEED_JPEG_DECODER 1
#define HAVE_OS_APPLE 1
#define HAVE_NAMESPACES 1
#define HAVE_EXCEPTIONS 1
#define HAVE_STDINCLUDES 1
#define HAVE_PTHREAD 1
#define HAVE_INTEL_ATOMIC_BUILTINS 1
#define HAVE_GCCTLS 1
#define HAVE_STDINT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_WCHAR_H 1
#define HAVE_MBSTATE_T 1
#define HAVE_LONG_LONG_INT 1
#define HAVE_DIRENT_H 1
#define HAVE_SYS_TIME_H 1
#define HAVE_GETPWUID 1
#define HAVE_SNPRINTF 1
#define HAVE_VSNPRINTF 1
#define HAVE_STRERROR 1
#define HAVE_JPEG 1
CONFIG
for arch in arm64 x86_64; do
  mkdir -p "$out/$arch"
  cd "$out/$arch"
  export CXXFLAGS="-arch $arch -mmacosx-version-min=13.0 -std=c++17 -O2 -DHAVE_CONFIG_H"
  export src out root
  printf '%s\0' "$src"/*.cpp | xargs -0 -n1 -P "${JOBS:-6}" bash -c '
    xcrun clang++ $CXXFLAGS -I"$out" -I"$src" -I"$root/third_party/mupdf/scripts/libjpeg" \
      -I"$root/third_party/mupdf/thirdparty/libjpeg" -c "$1" -o "$(basename "$1" .cpp).o"
  ' _
  xcrun libtool -static -o libdjvu.a ./*.o
done
lipo -create "$out/arm64/libdjvu.a" "$out/x86_64/libdjvu.a" -output "$out/libdjvu.a"
lipo -info "$out/libdjvu.a"
