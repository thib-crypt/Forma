#!/bin/zsh
# Builds whisper-cli (whisper.cpp, MIT) into Vendor/bin: static, arm64, Metal with its shaders inside the binary.
# The app build copies it into Forma.app/Contents/Helpers and signs it. Version: scripts/engines/sources.txt.
#   scripts/build-whisper.sh
source "${0:A:h}/engines/lib.sh"
echo "→ whisper.cpp $(source_field whisper 3)"

# GGML_NATIVE is off: a binary tuned for the Mac that builds it would crash on an M1.
b_whisper() {
  cmake -G Ninja -S "$SRC/whisper" -B . -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH=armv8.2-a+dotprod+fp16 \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_ACCELERATE=ON -DGGML_BLAS=ON -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_SDL2=OFF -DWHISPER_CURL=OFF
  cmake --build . -j $JOBS --target whisper-cli
}
step whisper b_whisper
deliver "$BUILD/whisper/bin/whisper-cli"
license whisper LICENSE
