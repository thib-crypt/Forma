#!/bin/zsh
# Build phase of the app: copies the engines of Vendor/bin into Contents/Helpers, signed, and their licences into
# Contents/Resources/Licenses. Runs with Xcode's build settings.
set -euo pipefail
source "$SRCROOT/scripts/engines/list.sh"
DEST="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
TEXTS="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Licenses"
mkdir -p "$DEST"

flags=(--force --sign -)
if [[ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" && "$EXPANDED_CODE_SIGN_IDENTITY" != "-" ]]; then
  flags=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${=OTHER_CODE_SIGN_FLAGS:-})
  [[ "${ENABLE_HARDENED_RUNTIME:-NO}" == YES ]] && flags+=(--options runtime)
fi
for name in $ENGINES; do
  src="$SRCROOT/Vendor/bin/$name"
  if [[ ! -x "$src" ]]; then
    echo "warning: Vendor/bin/$name absent : non intégré (scripts/$(engine_script $name))."
    rm -f "${DEST:?}/${name:?}"
    continue
  fi
  ditto "$src" "$DEST/$name"
  codesign $flags "$DEST/$name"
done

if [[ -d "$SRCROOT/Vendor/licenses" ]]; then
  mkdir -p "$TEXTS"
  ditto "$SRCROOT/Vendor/licenses" "$TEXTS"
  cp "$SRCROOT/docs/THIRD-PARTY.md" "$TEXTS/THIRD-PARTY.md"
fi
