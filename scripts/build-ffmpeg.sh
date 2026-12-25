#!/bin/zsh
# Builds ffmpeg and ffprobe (LGPL: no --enable-gpl, no --enable-nonfree) into Vendor/bin, static, arm64.
# The app build copies them into Forma.app/Contents/Helpers and signs them. Versions: scripts/engines/sources.txt.
# H.264 and HEVC are encoded by VideoToolbox: x264 and x265 are GPL and are not included.
#   scripts/build-ffmpeg.sh
#   ENGINES_WORK=build/engines scripts/build-ffmpeg.sh   keep and reuse the sources and the libraries
source "${0:A:h}/engines/lib.sh"
source scripts/engines/webp-options.sh
echo "→ ffmpeg $(source_field ffmpeg 3)"
need_meson

b_freetype() { cmake_build "$SRC/freetype" -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_BZIP2=ON -DFT_REQUIRE_ZLIB=ON; }
b_harfbuzz() { meson_build "$SRC/harfbuzz" -Dauto_features=disabled -Dcoretext=enabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled; }
b_fribidi() { meson_build "$SRC/fribidi" -Ddocs=false -Dbin=false -Dtests=false; }
b_libass() { meson_build "$SRC/libass" -Dauto_features=disabled -Dcoretext=enabled -Dasm=enabled; }
b_dav1d() { meson_build "$SRC/dav1d" -Denable_tools=false -Denable_tests=false; }
b_opus() { cmake_build "$SRC/opus" -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF; }
b_ogg() { cmake_build "$SRC/ogg" -DINSTALL_DOCS=OFF; }
b_vorbis() { cmake_build "$SRC/vorbis"; }
b_theora() {
  "$SRC/theora/configure" --prefix="$PREFIX" --disable-shared --enable-static --disable-examples --disable-spec --disable-doc --with-ogg="$PREFIX"
  make -j$JOBS install
}
b_lame() {
  sed -i '' '/lame_init_old/d' "$SRC/lame/include/libmp3lame.sym"
  "$SRC/lame/configure" --prefix="$PREFIX" --build=aarch64-apple-darwin --disable-shared --enable-static --disable-frontend --disable-decoder
  make -j$JOBS install
}
b_libvpx() {   # it keeps its configure line, prefix included, in the library: the real folder is only given to `make install`
  "$SRC/libvpx/configure" --target=arm64-darwin25-gcc --prefix=/usr/local --disable-shared --enable-static --disable-examples --disable-tools \
    --disable-docs --disable-unit-tests --enable-pic --enable-vp9-highbitdepth --enable-runtime-cpu-detect
  make -j$JOBS DIST_DIR="$PREFIX" install
  sed -i '' "s#^prefix=.*#prefix=$PREFIX#" "$PREFIX/lib/pkgconfig/vpx.pc"
}
b_svtav1() { cmake_build "$SRC/svtav1" -DBUILD_APPS=OFF -DSVT_AV1_LTO=OFF; }
b_libwebp() { cmake_build "$SRC/libwebp" "${WEBP_OPTIONS[@]}"; }
# zimg only has an autotools build: its few files are compiled directly, with the define its configure sets on ARM.
b_zimg() {
  export ZIMG="$SRC/zimg/src/zimg"
  (cd "$ZIMG" && find . -name '*.cpp' ! -path '*/x86/*') | xargs -P $JOBS -n 1 sh -c \
    'clang++ $CXXFLAGS -std=c++17 -fPIC -arch arm64 -DNDEBUG -DZIMG_ARM -I"$ZIMG" -c "$ZIMG/$1" -o "$(echo "${1#./}" | tr "/" "_").o"' _
  libtool -static -o "$PREFIX/lib/libzimg.a" ./*.o
  cp "$ZIMG/api/zimg.h" "$PREFIX/include/"
  print -r -- "Name: zimg
Description: Scaling, colorspace conversion, and dithering library
Version: 3.0.6
Libs: -L$PREFIX/lib -lzimg -lc++
Cflags: -I$PREFIX/include" > "$PREFIX/lib/pkgconfig/zimg.pc"
}
b_ffmpeg() {
  # Not --extra-cflags: ffmpeg prints its configure line, and this folder with it.
  export CPATH="$PREFIX/include" LIBRARY_PATH="$PREFIX/lib"
  local -a flags=(
    --prefix=/usr/local --cc=clang --arch=arm64 --enable-pic --pkg-config=pkg-config --pkg-config-flags=--static
    --extra-ldflags=-Wl,-dead_strip --extra-libs=-lc++
    --disable-gpl --disable-nonfree --disable-autodetect --disable-shared --enable-static --disable-doc --disable-debug --disable-ffplay
    --disable-indevs --enable-indev=lavfi --disable-outdevs
    --enable-videotoolbox --enable-audiotoolbox --enable-securetransport --enable-zlib --enable-bzlib --enable-iconv
    --enable-libass --enable-libmp3lame --enable-libopus --enable-libvorbis
    --enable-libtheora --enable-libvpx --enable-libsvtav1 --enable-libdav1d --enable-libzimg --enable-libwebp)
  "$SRC/ffmpeg/configure" $flags
  make -j$JOBS ffmpeg ffprobe
}

JOBS_ALL=$JOBS; JOBS=$(( JOBS / 4 + 1 ))   # several libraries at once
pids=()
for lib in freetype harfbuzz fribidi dav1d opus lame libvpx svtav1 libwebp zimg; do step $lib b_$lib & pids+=($!); done
( step ogg b_ogg; step vorbis b_vorbis; step theora b_theora ) & pids+=($!)
fetch ffmpeg & pids+=($!)
fetch libass & pids+=($!)
together $pids
JOBS=$JOBS_ALL
step libass b_libass
step ffmpeg b_ffmpeg

require "ffmpeg encoders" "$("$BUILD/ffmpeg/ffmpeg" -hide_banner -encoders)" h264_videotoolbox hevc_videotoolbox prores_videotoolbox aac_at \
  libsvtav1 libvpx-vp9 libtheora libmp3lame libopus libvorbis libwebp_anim
require "ffmpeg decoders" "$("$BUILD/ffmpeg/ffmpeg" -hide_banner -decoders)" libdav1d
require "ffmpeg filters" "$("$BUILD/ffmpeg/ffmpeg" -hide_banner -filters)" subtitles zscale tonemap loudnorm xfade
deliver "$BUILD/ffmpeg/ffmpeg"
deliver "$BUILD/ffmpeg/ffprobe"
{ echo "FFmpeg $(source_field ffmpeg 3), configured with:"; "$OUT/ffmpeg" -hide_banner -buildconf; } > "$LICENSES/ffmpeg-BUILD.txt"
license ffmpeg COPYING.LGPLv2.1; license libass COPYING; license freetype docs/FTL.TXT; license fribidi COPYING
license harfbuzz COPYING; license opus COPYING; license ogg COPYING; license vorbis COPYING; license libvpx LICENSE
license svtav1 LICENSE.md; cp "$SRC/svtav1/PATENTS.md" "$LICENSES/svtav1-PATENTS.txt"
license dav1d COPYING; license zimg COPYING; license libwebp COPYING; license lame COPYING; license theora COPYING
