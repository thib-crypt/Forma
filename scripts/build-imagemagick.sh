#!/bin/zsh
# Builds ImageMagick (`magick`), cwebp and cjxl into Vendor/bin, static, arm64. The app build copies them into
# Forma.app/Contents/Helpers and signs them. Versions: scripts/engines/sources.txt.
# One `magick` binary: no modules, and its configuration files are inside (zero configuration). HEIC, AVIF, JPEG 2000,
# OpenEXR and camera RAW are read by macOS, so libheif, OpenJPEG, OpenEXR and LibRaw are left out.
#   scripts/build-imagemagick.sh
#   ENGINES_WORK=build/engines scripts/build-imagemagick.sh   keep and reuse the sources and the libraries
source "${0:A:h}/engines/lib.sh"
source scripts/engines/webp-options.sh
echo "→ ImageMagick $(source_field imagemagick 3)"

b_freetype() { cmake_build "$SRC/freetype" -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_BZIP2=ON -DFT_REQUIRE_ZLIB=ON; }
b_libwebp() { cmake_build "$SRC/libwebp" "${WEBP_OPTIONS[@]}"; }
b_lcms2() { "$SRC/lcms2/configure" --prefix="$PREFIX" --disable-shared --enable-static --without-tiff --without-jpeg; make -j$JOBS install; }
b_jpeg() { cmake_build "$SRC/libjpeg-turbo" -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_JPEG8=ON; }
b_png() { cmake_build "$SRC/libpng" -DPNG_SHARED=OFF -DPNG_FRAMEWORK=OFF -DPNG_TESTS=OFF -DPNG_TOOLS=OFF; }
b_tiff() {
  cmake_build "$SRC/libtiff" -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-contrib=OFF -Dtiff-docs=OFF -Dlzma=OFF -Dzstd=OFF -Dwebp=OFF \
    -Djbig=OFF -Dlerc=OFF -Dlibdeflate=OFF
}
b_jxl() {
  git -C "$SRC/libjxl" submodule update --quiet --init --depth 1 third_party/highway third_party/brotli third_party/skcms
  cmake_build "$SRC/libjxl" -DJPEGXL_STATIC=OFF -DJPEGXL_ENABLE_TOOLS=ON -DJPEGXL_ENABLE_SKCMS=ON -DJPEGXL_BUNDLE_LIBPNG=OFF \
    -DJPEGXL_ENABLE_DOXYGEN=OFF -DJPEGXL_ENABLE_MANPAGES=OFF -DJPEGXL_ENABLE_BENCHMARK=OFF -DJPEGXL_ENABLE_EXAMPLES=OFF \
    -DJPEGXL_ENABLE_JNI=OFF -DJPEGXL_ENABLE_SJPEG=OFF -DJPEGXL_ENABLE_OPENEXR=OFF -DJPEGXL_ENABLE_PLUGINS=OFF -DJPEGXL_ENABLE_JPEGLI=OFF \
    -DJPEGXL_ENABLE_VIEWERS=OFF -DJPEGXL_ENABLE_DEVTOOLS=OFF -DJPEGXL_ENABLE_TCMALLOC=OFF -DJPEGXL_FORCE_SYSTEM_BROTLI=OFF
}
b_cwebp() {   # WEBP_LINK_STATIC=OFF: otherwise libwebp drops TIFF, the format Forma gives to cwebp
  cmake -G Ninja -S "$SRC/libwebp" -B . -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" \
    -DCMAKE_FIND_FRAMEWORK=LAST -DCMAKE_OSX_ARCHITECTURES=arm64 -DBUILD_SHARED_LIBS=OFF "${WEBP_OPTIONS[@]}" -DWEBP_BUILD_CWEBP=ON -DWEBP_LINK_STATIC=OFF \
    -DCMAKE_EXE_LINKER_FLAGS="-L$PREFIX/lib" -DCMAKE_CXX_STANDARD_LIBRARIES="-ltiff -ljpeg -lz" -DCMAKE_C_STANDARD_LIBRARIES="-ltiff -ljpeg -lz"
  cmake --build . -j $JOBS --target cwebp
}
b_magick() {
  export PKG_CONFIG="$(command -v pkg-config) --static" CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib -Wl,-dead_strip"
  local -a off=(modules x perl magick-plus-plus gcc-arch autotrace dps djvu dmr fftw flif fontconfig fpx gslib gvc heic jbig lqr ltdl lzma openexr
    openjp2 pango raqm raw rsvg uhdr wmf zip zstd jemalloc tcmalloc mtmalloc umem)
  "$SRC/imagemagick/configure" --prefix=/usr/local --disable-shared --enable-static --disable-docs --disable-openmp --disable-opencl \
    --disable-installed --enable-zero-configuration --enable-hdri --with-quantum-depth=16 --with-xml --with-freetype --with-jpeg --with-png \
    --with-tiff --with-lcms --with-webp --with-jxl --with-zlib --with-bzlib ${off/#/--without-}
  make -j$JOBS utilities/magick
}

JOBS_ALL=$JOBS; JOBS=$(( JOBS / 3 + 1 ))
pids=()
step freetype b_freetype & pids+=($!)
step libwebp b_libwebp & pids+=($!)
step lcms2 b_lcms2 & pids+=($!)
( step libjpeg-turbo b_jpeg; step libtiff b_tiff ) & pids+=($!)
step libpng b_png & pids+=($!)
fetch imagemagick & pids+=($!)
fetch libjxl & pids+=($!)
together $pids
JOBS=$JOBS_ALL
step libjxl b_jxl
step cwebp:libwebp b_cwebp
step imagemagick b_magick

require "ImageMagick delegates" "$("$BUILD/imagemagick/utilities/magick" -version)" bzlib freetype jng jpeg jxl lcms png tiff webp xml zlib
deliver "$BUILD/imagemagick/utilities/magick"
if strings -a "$BUILD/cwebp/cwebp" | grep "TIFF support not compiled" >/dev/null; then echo "✗ cwebp: no TIFF" >&2; exit 1; fi
deliver "$BUILD/cwebp/cwebp"
deliver "$BUILD/libjxl/tools/cjxl"
license imagemagick LICENSE; license libjxl LICENSE; cp "$SRC/libjxl/PATENTS" "$LICENSES/libjxl-PATENTS.txt"
cp "$SRC/libjxl/third_party/brotli/LICENSE" "$LICENSES/brotli-LICENSE.txt"; cp "$SRC/libjxl/third_party/highway/LICENSE" "$LICENSES/highway-LICENSE.txt"
cp "$SRC/libjxl/third_party/skcms/LICENSE" "$LICENSES/skcms-LICENSE.txt"
license lcms2 LICENSE; license libjpeg-turbo LICENSE.md; cp "$SRC/libjpeg-turbo/README.ijg" "$LICENSES/libjpeg-turbo-IJG.txt"
license libpng LICENSE; license libtiff LICENSE.md; license freetype docs/FTL.TXT; license libwebp COPYING
