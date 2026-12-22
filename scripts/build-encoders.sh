#!/bin/bash
# Builds the command-line encoders Shekel bundles, from pinned and checksummed
# sources, linked statically so the app needs nothing from Homebrew. Everything is
# built twice, for Apple silicon and Intel, and joined into universal binaries.
# Output: Vendor/bin (binaries) and Vendor/licenses.
# Needs: Xcode command line tools and CMake.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCHIVES="$ROOT/Vendor/src" BIN="$ROOT/Vendor/bin" LICENSES="$ROOT/Vendor/licenses"
export MACOSX_DEPLOYMENT_TARGET=14.0
if [ $# -eq 0 ]; then
  for arch in arm64 x86_64; do "$0" "$arch"; done
  echo "Universal binaries"
  mkdir -p "$BIN"
  for tool in "$ROOT/Vendor/arm64/bin/"*; do
    name="$(basename "$tool")"
    lipo -create "$tool" "$ROOT/Vendor/x86_64/bin/$name" -output "$BIN/$name"
  done
  for tool in "$BIN"/*; do
    # The encoders see every file, so none of them may be able to reach a network.
    if nm -u "$tool" | grep -E '_(socket|connect|sendto|getaddrinfo|gethostbyname|nw_|CFSocket|CFStream|CFHTTP)'; then
      echo "$tool can open network connections (above)" >&2; exit 1
    fi
    if otool -L "$tool" | grep -E '^\s' | grep -vE '^\s*(/usr/lib|/System)'; then
      echo "$tool links outside macOS (above)" >&2; exit 1
    fi
  done
  echo "Encoders ready in Vendor/bin"
  exit
fi

ARCH="$1"
SRC="$ROOT/Vendor/$ARCH/src" PREFIX="$ROOT/Vendor/$ARCH/prefix" OUT="$ROOT/Vendor/$ARCH/bin"
mkdir -p "$ARCHIVES" "$SRC" "$PREFIX" "$OUT" "$LICENSES"
echo "== $ARCH"
# These two choose their assembly by the machine they are built on, not for.
PLAIN_PNG=() PLAIN_JPEG=()
[ "$ARCH" = arm64 ] || { PLAIN_PNG=(-DPNG_HARDWARE_OPTIMIZATIONS=OFF); PLAIN_JPEG=(-DWITH_SIMD=OFF); }

fetch() { # name sha256 url
  local archive="$ARCHIVES/$1.tar.gz"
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
    -DCMAKE_OSX_ARCHITECTURES="$ARCH" -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
    "$@" >"$SRC/$name.log" 2>&1 \
    && cmake --build "$SRC/$name/_build" -j "$(sysctl -n hw.ncpu)" --target install >>"$SRC/$name.log" 2>&1 \
    || { tail -40 "$SRC/$name.log" >&2; exit 1; }
  touch "$SRC/$name/_build/.done"
}

echo "libpng 1.6.59"
fetch libpng 2540302a1844ad2b2b501977abecfa850f265f97b78f065a712ab4074a89f5b5 \
  https://github.com/pnggroup/libpng/archive/refs/tags/v1.6.59.tar.gz
build libpng -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_FRAMEWORK=OFF ${PLAIN_PNG[@]+"${PLAIN_PNG[@]}"}

echo "MozJPEG 4.1.5"
fetch mozjpeg 9fcbb7171f6ac383f5b391175d6fb3acde5e64c4c4727274eade84ed0998fcc1 \
  https://github.com/mozilla/mozjpeg/archive/refs/tags/v4.1.5.tar.gz
build mozjpeg -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_TURBOJPEG=OFF -DPNG_SUPPORTED=ON ${PLAIN_JPEG[@]+"${PLAIN_JPEG[@]}"}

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
cc -std=c99 -O3 -fno-math-errno -DNDEBUG -arch "$ARCH" -w -I"$LIQ" -I"$PREFIX/include" \
  "$SRC"/pngquant/{pngquant,pngquant_opts,rwpng}.c \
  "$LIQ"/{blur,kmeans,libimagequant,mediancut,mempool,nearest,pam,remap}.c \
  "$PREFIX/lib/libpng16.a" -lz -o "$OUT/pngquant" 2>"$SRC/pngquant.log" \
  || { tail -40 "$SRC/pngquant.log" >&2; exit 1; }

echo "qpdf 12.4.4 and shekel-pdf"
fetch qpdf a01a144904e591f075ffb9e9e559efb52996279badd88ac46d662d3bbc5e36ef \
  https://github.com/qpdf/qpdf/releases/download/v12.4.4/qpdf-12.4.4.tar.gz
# The crypto stays qpdf's own: OpenSSL would come from Homebrew.
build qpdf -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_DOC=OFF -DINSTALL_EXAMPLES=OFF \
  -DUSE_IMPLICIT_CRYPTO=OFF -DREQUIRE_CRYPTO_NATIVE=ON \
  -DLIBJPEG_H_PATH="$PREFIX/include" -DLIBJPEG_LIB_PATH="$PREFIX/lib/libjpeg.a"
c++ -std=c++20 -O2 -DNDEBUG -arch "$ARCH" -I"$PREFIX/include" "$ROOT/Tools/shekel-pdf.cpp" \
  "$PREFIX/lib/libqpdf.a" "$PREFIX/lib/libjpeg.a" -lz -o "$OUT/shekel-pdf"

echo "oxipng 10.2.1"
if [ "$ARCH" = arm64 ]; then
  fetch oxipng 7039fcfc78e8aa1ed2b57d848057a0296f082e92b3e1807ac65402d10d926764 \
    https://github.com/oxipng/oxipng/releases/download/v10.2.1/oxipng-10.2.1-aarch64-apple-darwin.tar.gz
else
  fetch oxipng-x86_64 111883bbe42b25e01cb1ca41f39f8094e4830b173f0e42be342ecc4ca48f3131 \
    https://github.com/oxipng/oxipng/releases/download/v10.2.1/oxipng-10.2.1-x86_64-apple-darwin.tar.gz
  cp "$SRC/oxipng-x86_64/oxipng" "$OUT/oxipng"
fi

# Runs a configure script from inside its folder, so no path of this Mac ends up in
# the program.
make_in() { # name target configure-options…
  local name="$1" target="$2"; shift 2
  [ -f "$SRC/$name/.done" ] && return
  (cd "$SRC/$name" && ./configure "$@" && make -j "$(sysctl -n hw.ncpu)" "$target") >"$SRC/$name.log" 2>&1 \
    || { tail -40 "$SRC/$name.log" >&2; exit 1; }
  touch "$SRC/$name/.done"
}

echo "gifsicle 1.100"
fetch gifsicle abc59ee738c8c09d97a5b5e473d00cb43316dbe4af941c4c2840e32ca01df386 \
  https://www.lcdf.org/gifsicle/gifsicle-1.100.tar.gz
make_in gifsicle all CC="cc -arch $ARCH" --host="${ARCH/arm64/aarch64}-apple-darwin" --disable-gifview --disable-gifdiff
cp "$SRC/gifsicle/src/gifsicle" "$OUT/"

echo "FFmpeg 9.1"
# Only what it takes to move MKV and WebM into MP4, which macOS can read. No network.
fetch ffmpeg a7a5c7219a9232e2017f7584922b50e96c1d6d7b55737184f94e394a229d13c7 \
  https://ffmpeg.org/releases/ffmpeg-9.1.tar.gz
make_in ffmpeg ffmpeg --prefix=/shekel --cc="cc -arch $ARCH" --arch="$ARCH" --target-os=darwin --enable-cross-compile \
  --disable-x86asm --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
  --disable-programs --enable-ffmpeg --disable-avdevice --enable-videotoolbox \
  --enable-protocol=file --enable-demuxer=matroska --enable-muxer=mp4,matroska \
  --enable-decoder=vp8,vp9,opus,vorbis,mp3,ac3,eac3,flac,aac,pcm_s16le,pcm_s24le \
  --enable-encoder=aac,h264_videotoolbox --enable-parser=h264,hevc,vp8,vp9,av1,aac,opus,vorbis,ac3,mpegaudio,flac \
  --enable-bsf=vp9_superframe,vp9_superframe_split,av1_metadata,aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb,extract_extradata \
  --enable-filter=aresample,aformat,anull,null,scale,format,setpts,asetpts
cp "$SRC/ffmpeg/ffmpeg" "$OUT/"
strip -x "$OUT/ffmpeg" "$OUT/gifsicle"

cp "$PREFIX/bin/cjpeg" "$PREFIX/bin/jpegtran" "$PREFIX/bin/cwebp" "$OUT/"
[ "$ARCH" = arm64 ] || exit 0

cp "$SRC/oxipng/oxipng" "$OUT/"
echo "SVGO 4.1.0"
fetch svgo 6646ae27350d38dc2f08e708ee64b885b9746775ef7c8091f171d94052a333a6 \
  https://registry.npmjs.org/svgo/-/svgo-4.1.0.tgz
# JavaScriptCore runs scripts, not modules: the exports become a global.
mkdir -p "$ROOT/Vendor/js"
perl -0pe 's/export\s*\{([^}]*)\};?\s*$/globalThis.svgo={$1};\n/' "$SRC/svgo/dist/svgo.browser.js" > "$ROOT/Vendor/js/svgo.js"
grep -q 'globalThis.svgo=' "$ROOT/Vendor/js/svgo.js" || { echo "SVGO has a new layout" >&2; exit 1; }

cp "$SRC/libpng/LICENSE" "$LICENSES/libpng.txt"
cp "$SRC/mozjpeg/LICENSE.md" "$LICENSES/mozjpeg.md"
cp "$SRC/libwebp/COPYING" "$LICENSES/libwebp.txt"
cp "$SRC/pngquant/COPYRIGHT" "$LICENSES/pngquant.txt"
cp "$LIQ/COPYRIGHT" "$LICENSES/libimagequant.txt"
cp "$SRC/qpdf/LICENSE.txt" "$LICENSES/qpdf.txt"
cp "$SRC/oxipng/LICENSE" "$LICENSES/oxipng.txt"
cp "$SRC/gifsicle/COPYING" "$LICENSES/gifsicle.txt"
cp "$SRC/ffmpeg/COPYING.LGPLv2.1" "$LICENSES/ffmpeg.txt"
cp "$SRC/svgo/LICENSE" "$LICENSES/svgo.txt"
