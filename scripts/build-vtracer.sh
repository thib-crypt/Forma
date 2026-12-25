#!/bin/zsh
# Builds vtracer (MIT, https://github.com/visioncortex/vtracer), the tracer behind « Vectoriser », as a universal
# binary in Vendor/bin/vtracer (not in git). The app build copies it into Forma.app/Contents/Helpers and signs it.
#   scripts/build-vtracer.sh                 clone the pinned tag into a temporary folder, build it, remove the folder
#   VTRACER_SRC=<checkout> scripts/build-vtracer.sh   build from an existing checkout (the pinned commit is checked out there)
# The tag must point to the pinned commit: if it was moved, nothing is built until the new commit is checked and
# COMMIT below updated.
# Needs rustup with the pinned toolchain: rustup toolchain install 1.98.0 && rustup target add x86_64-apple-darwin aarch64-apple-darwin --toolchain 1.98.0
set -euo pipefail
cd "${0:A:h}/.."

TAG=1.0.0
COMMIT=f045d9e93ad89cbd0339d998a5337d3c8d937a75
TOOLCHAIN=1.98.0
REPO=https://github.com/visioncortex/vtracer.git
OUT=Vendor/bin/vtracer

if [[ -n "${VTRACER_SRC:-}" ]]; then
  SRC="${VTRACER_SRC:A}"
  git -C "$SRC" fetch --tags --quiet 2>/dev/null || true
else
  WORK=$(mktemp -d)
  trap 'rm -rf "$WORK"' EXIT
  SRC=$WORK/vtracer
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$REPO" "$SRC"
fi

TAGGED=$(git -C "$SRC" rev-parse --verify --quiet "refs/tags/$TAG^{commit}" || true)
if [[ "$TAGGED" != "$COMMIT" ]]; then
  echo "✗ vtracer $TAG points to ${TAGGED:-nothing} instead of $COMMIT: not built." >&2
  echo "  Check that commit, then update COMMIT in ${0:t}." >&2
  exit 1
fi
git -C "$SRC" -c advice.detachedHead=false checkout --quiet "$COMMIT"
if [[ "$(git -C "$SRC" rev-parse HEAD)" != "$COMMIT" ]]; then
  echo "✗ Could not check out $COMMIT in $SRC." >&2
  exit 1
fi
echo "→ vtracer $TAG (${COMMIT:0:12}) · rust $TOOLCHAIN"

TARGET_DIR="$SRC/target-forma"
# No path of this Mac in the binary (panics carry their file name).
export RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo --remap-path-prefix=$SRC=vtracer"
for triple in aarch64-apple-darwin x86_64-apple-darwin; do
  rustup run "$TOOLCHAIN" cargo build --manifest-path "$SRC/Cargo.toml" -p vtracer-cli --release --locked \
    --target "$triple" --target-dir "$TARGET_DIR"
done

mkdir -p "${OUT:h}"
lipo -create -output "$OUT" \
  "$TARGET_DIR/aarch64-apple-darwin/release/vtracer" \
  "$TARGET_DIR/x86_64-apple-darwin/release/vtracer"
chmod 755 "$OUT"
mkdir -p Vendor/licenses
cat "$SRC"/LICENSE* > Vendor/licenses/vtracer-LICENSE.txt
lipo -info "$OUT"
"$OUT" --version 2>/dev/null || true
echo "✓ $OUT"
