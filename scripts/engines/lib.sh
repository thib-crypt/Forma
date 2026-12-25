# Shared by scripts/build-ffmpeg.sh, build-imagemagick.sh and build-whisper.sh (sourced, zsh).
# Sources are pinned in sources.txt and checked before anything is compiled. Everything is linked statically, for arm64
# only (an Intel Mac keeps using Homebrew's tools), and nothing of Homebrew's is ever linked: only its cmake, pkg-config
# and ninja are run.
#   ENGINES_WORK=<folder>   keep the sources and the built libraries there and reuse them (default: a temporary folder,
#                           removed at the end)
set -euo pipefail
ROOT="${0:A:h:h:h}"
cd "$ROOT"

if [[ "$(uname -m)" != arm64 ]]; then echo "✗ The engines are built on (and for) Apple silicon." >&2; exit 1; fi
for t in cmake ninja pkg-config python3; do
  command -v $t >/dev/null || { echo "✗ $t is missing (brew install cmake ninja pkgconf python)." >&2; exit 1; }
done

if [[ -n "${ENGINES_WORK:-}" ]]; then
  mkdir -p "$ENGINES_WORK"; WORK="${ENGINES_WORK:A}"
else
  WORK=$(mktemp -d); trap 'rm -rf "${WORK:?}"' EXIT
fi
SRC=$WORK/src; BUILD=$WORK/build; PREFIX=$WORK/prefix; LOGS=$WORK/logs
OUT=$ROOT/Vendor/bin; LICENSES=$ROOT/Vendor/licenses
mkdir -p "$SRC" "$BUILD" "$PREFIX/lib/pkgconfig" "$PREFIX/include" "$LOGS" "$OUT" "$LICENSES"

export MACOSX_DEPLOYMENT_TARGET=26.0
export SDKROOT="$(xcrun --show-sdk-path)"
# PKG_CONFIG_LIBDIR replaces the default folders: Homebrew's libraries stay invisible.
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" PKG_CONFIG_PATH=
# macOS's own libraries, which come without a pkg-config file.
system_library() { print -r -- "Name: $1
Description: the copy in macOS
Version: $2
Libs: $3
Cflags: ${4:-}" > "$PREFIX/lib/pkgconfig/$1.pc"; }
system_library zlib 1.2.12 -lz
system_library bzip2 1.0.8 -lbz2
system_library libxml-2.0 2.9.13 -lxml2 "-I$SDKROOT/usr/include/libxml2"
export CC=clang CXX=clang++
unset CPATH LIBRARY_PATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LDFLAGS CPPFLAGS 2>/dev/null || true
# No path of this Mac in the binaries (assertions carry their file name).
export CFLAGS="-O2 -ffile-prefix-map=$WORK=engines"
export CXXFLAGS="$CFLAGS" OBJCFLAGS="$CFLAGS" OBJCXXFLAGS="$CFLAGS"
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}

source_field() { awk -v n="$1" -v f="$2" '$1 == n { print $f }' scripts/engines/sources.txt; }

# fetch <name>: the pinned sources in $SRC/<name>.
fetch() {
  local name=$1 url version pin dir=$SRC/$1
  url=$(source_field $name 2); version=$(source_field $name 3); pin=$(source_field $name 4)
  [[ -n "$url" ]] || { echo "✗ $name is not in sources.txt." >&2; return 1; }
  if [[ "$pin" == sha256:* ]]; then
    [[ -f "$dir/.pin" && "$(<$dir/.pin)" == "$pin" ]] && return 0
    local archive=$WORK/$name.tar.gz
    curl -fsSL --retry 3 -o "$archive" "$url"
    [[ "sha256:$(shasum -a 256 "$archive" | cut -d' ' -f1)" == "$pin" ]] || { echo "✗ $name $version: wrong checksum, not built." >&2; return 1; }
    mkdir -p "$dir"
    tar -xzf "$archive" -C "$dir" --strip-components 1
    print -r -- "$pin" > "$dir/.pin"
  else
    [[ -d "$dir/.git" ]] || git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$version" "$url" "$dir"
    local head=$(git -C "$dir" rev-parse HEAD)
    [[ "$head" == "$pin" ]] || { echo "✗ $name $version is $head instead of $pin: not built." >&2; return 1; }
  fi
}

# step <name>[:<source>] <function>: runs it once per pinned version, its output in $LOGS/<name>.log.
step() {
  local name=${1%%:*} from=${1##*:}; shift
  local stamp="$BUILD/.$name-$(source_field $from 4)"
  [[ -f "$stamp" ]] && return 0
  local start=$SECONDS
  rm -rf "${BUILD:?}/${name:?}"; mkdir -p "$BUILD/$name"
  # Not in an `if`: there, `set -e` would be ignored and a failed configure would go on to the build.
  set +e
  ( set -e; fetch $from; cd "$BUILD/$name"; "$@" ) > "$LOGS/$name.log" 2>&1
  local code=$?
  set -e
  if (( code == 0 )); then
    touch "$stamp"; echo "  ✓ $name $(source_field $from 3) ($((SECONDS - start)) s)"
  else
    echo "✗ $name failed:" >&2; tail -25 "$LOGS/$name.log" >&2; return 1
  fi
}

# together <pid>…: waits for all of them, fails if one failed.
together() { local bad=0 p; for p in "$@"; do wait $p || bad=1; done; return $bad; }

cmake_build() { # <source> [options…]
  local src=$1; shift
  cmake -G Ninja -S "$src" -B . -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" -DCMAKE_FIND_FRAMEWORK=LAST \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_TESTING=OFF "$@"
  cmake --build . -j $JOBS
  cmake --install .
}

meson_build() { # <source> [options…]
  local src=$1; shift
  "$WORK/venv/bin/meson" setup . "$src" --prefix "$PREFIX" --libdir lib --buildtype release --default-library static \
    --wrap-mode nodownload -Db_ndebug=true "$@"
  ninja -j $JOBS install
}
need_meson() {
  [[ -x "$WORK/venv/bin/meson" ]] && return 0
  python3 -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install --quiet --disable-pip-version-check meson==1.9.1
}

license() { cp "$SRC/$1/$2" "$LICENSES/$1-LICENSE.txt"; }

# require <what> <text> <word>…: fails when one of the words is not in the text (a library the build silently left out).
require() {
  local what=$1 text=$2 w missing=(); shift 2
  for w in "$@"; do grep -qw -- "$w" <<<"$text" || missing+=($w); done
  (( ${#missing} == 0 )) || { echo "✗ $what: missing $missing" >&2; return 1; }
}

# deliver <binary> [name]: strips it, checks that it needs nothing outside the system, and puts it in Vendor/bin.
deliver() {
  local name=${2:-${1:t}}
  mkdir -p "$BUILD/deliver"
  local tmp=$BUILD/deliver/$name
  cp "$1" "$tmp"; strip -x "$tmp" 2>/dev/null; codesign --force --sign - "$tmp" 2>/dev/null
  scripts/engines/check.sh "$tmp"
  chmod 755 "$tmp"; mv -f "$tmp" "$OUT/$name"
  echo "✓ Vendor/bin/$name ($(du -h "$OUT/$name" | cut -f1 | tr -d ' '))"
}
