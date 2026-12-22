#!/bin/bash
# Builds the command-line encoders Shekel bundles, from pinned and checksummed
# sources, linked statically so the app needs nothing from Homebrew.
# Output: Vendor/bin (binaries) and Vendor/licenses.
# Needs: Xcode command line tools and CMake.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/src" PREFIX="$ROOT/Vendor/prefix"
BIN="$ROOT/Vendor/bin" LICENSES="$ROOT/Vendor/licenses"
export MACOSX_DEPLOYMENT_TARGET=14.0
[ "$(uname -m)" = arm64 ] || { echo "Shekel builds on Apple silicon only for now." >&2; exit 1; }
mkdir -p "$SRC" "$PREFIX" "$BIN" "$LICENSES"

fetch() { # name sha256 url
  local archive="$SRC/$1.tar.gz"
  [ -f "$archive" ] || curl -sSfL -o "$archive" "$3"
  echo "$2  $archive" | shasum -a 256 -c - >/dev/null || { echo "Checksum mismatch: $archive" >&2; exit 1; }
  mkdir -p "$SRC/$1"
  tar xzf "$archive" -C "$SRC/$1" --strip-components 1
}

build() { # name cmake-options…
  local name="$1"; shift
  # Pinned sources never change, so a finished build is reused.
  [ -f "$SRC/$name/_build/.done" ] && return
  # CMAKE_IGNORE_PREFIX_PATH keeps Homebrew's dynamic libraries out of the link.
  cmake -S "$SRC/$name" -B "$SRC/$name/_build" -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
    "$@" >"$SRC/$name.log" 2>&1 \
    && cmake --build "$SRC/$name/_build" -j "$(sysctl -n hw.ncpu)" --target install >>"$SRC/$name.log" 2>&1 \
    || { tail -40 "$SRC/$name.log" >&2; exit 1; }
  touch "$SRC/$name/_build/.done"
}

echo "libpng 1.6.59"
fetch libpng 2540302a1844ad2b2b501977abecfa850f265f97b78f065a712ab4074a89f5b5 \
  https://github.com/pnggroup/libpng/archive/refs/tags/v1.6.59.tar.gz
build libpng -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_FRAMEWORK=OFF

echo "MozJPEG 4.1.5"
fetch mozjpeg 9fcbb7171f6ac383f5b391175d6fb3acde5e64c4c4727274eade84ed0998fcc1 \
  https://github.com/mozilla/mozjpeg/archive/refs/tags/v4.1.5.tar.gz
build mozjpeg -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_TURBOJPEG=OFF -DPNG_SUPPORTED=ON

echo "libwebp 1.6.0"
fetch libwebp 93a852c2b3efafee3723efd4636de855b46f9fe1efddd607e1f42f60fc8f2136 \
  https://github.com/webmproject/libwebp/archive/refs/tags/v1.6.0.tar.gz
build libwebp -DBUILD_SHARED_LIBS=OFF -DWEBP_BUILD_CWEBP=ON -DWEBP_BUILD_DWEBP=OFF \
  -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF \
  -DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF -DWEBP_BUILD_EXTRAS=OFF -DWEBP_BUILD_ANIM_UTILS=OFF

echo "pngquant 2.18.0"
fetch pngquant 424ff432e51dfc3cf5ff8001ad1b64198850686c5e3c26ecd477e4b69ef4fade \
  https://github.com/kornelski/pngquant/archive/refs/tags/2.18.0.tar.gz
fetch libimagequant 790d2593a587f9a27cec6245ee7a212b34b0aa63cac6383e550eda01236be636 \
  https://github.com/ImageOptim/libimagequant/archive/refs/tags/2.18.0.tar.gz
LIQ="$SRC/libimagequant"
cc -std=c99 -O3 -fno-math-errno -DNDEBUG -arch arm64 -w -I"$LIQ" -I"$PREFIX/include" \
  "$SRC"/pngquant/{pngquant,pngquant_opts,rwpng}.c \
  "$LIQ"/{blur,kmeans,libimagequant,mediancut,mempool,nearest,pam,remap}.c \
  "$PREFIX/lib/libpng16.a" -lz -o "$BIN/pngquant" 2>"$SRC/pngquant.log" \
  || { tail -40 "$SRC/pngquant.log" >&2; exit 1; }

echo "qpdf 12.4.4 and shekel-pdf"
fetch qpdf a01a144904e591f075ffb9e9e559efb52996279badd88ac46d662d3bbc5e36ef \
  https://github.com/qpdf/qpdf/releases/download/v12.4.4/qpdf-12.4.4.tar.gz
# The crypto stays qpdf's own: OpenSSL would come from Homebrew.
build qpdf -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_DOC=OFF -DINSTALL_EXAMPLES=OFF \
  -DUSE_IMPLICIT_CRYPTO=OFF -DREQUIRE_CRYPTO_NATIVE=ON \
  -DLIBJPEG_H_PATH="$PREFIX/include" -DLIBJPEG_LIB_PATH="$PREFIX/lib/libjpeg.a"
c++ -std=c++20 -O2 -DNDEBUG -arch arm64 -I"$PREFIX/include" "$ROOT/Tools/shekel-pdf.cpp" \
  "$PREFIX/lib/libqpdf.a" "$PREFIX/lib/libjpeg.a" -lz -o "$BIN/shekel-pdf"

echo "oxipng 10.2.1"
fetch oxipng 7039fcfc78e8aa1ed2b57d848057a0296f082e92b3e1807ac65402d10d926764 \
  https://github.com/oxipng/oxipng/releases/download/v10.2.1/oxipng-10.2.1-aarch64-apple-darwin.tar.gz

cp "$PREFIX/bin/cjpeg" "$PREFIX/bin/jpegtran" "$PREFIX/bin/cwebp" "$SRC/oxipng/oxipng" "$BIN/"
cp "$SRC/libpng/LICENSE" "$LICENSES/libpng.txt"
cp "$SRC/mozjpeg/LICENSE.md" "$LICENSES/mozjpeg.md"
cp "$SRC/libwebp/COPYING" "$LICENSES/libwebp.txt"
cp "$SRC/pngquant/COPYRIGHT" "$LICENSES/pngquant.txt"
cp "$LIQ/COPYRIGHT" "$LICENSES/libimagequant.txt"
cp "$SRC/qpdf/LICENSE.txt" "$LICENSES/qpdf.txt"
cp "$SRC/oxipng/LICENSE" "$LICENSES/oxipng.txt"

for tool in "$BIN"/*; do
  # The encoders see every file, so none of them may be able to reach a network.
  if nm -u "$tool" | grep -E '_(socket|connect|sendto|getaddrinfo|gethostbyname|nw_|CFSocket|CFStream|CFHTTP)'; then
    echo "$tool can open network connections (above)" >&2; exit 1
  fi
  if otool -L "$tool" | tail -n +2 | grep -vE '^\s*(/usr/lib|/System)' ; then
    echo "$tool links outside macOS (above)" >&2; exit 1
  fi
done
echo "Encoders ready in Vendor/bin"
