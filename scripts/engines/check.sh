#!/bin/zsh
# Checks engine binaries: arm64 present, no library outside /usr/lib and /System, no Homebrew rpath, no path
# of the build Mac, not a GPL or nonfree ffmpeg.
#   scripts/engines/check.sh <binary>…
set -euo pipefail
bad=0
for b in "$@"; do
  lipo -archs "$b" | grep -w arm64 >/dev/null || { echo "✗ ${b:t}: no arm64 code" >&2; bad=1; }
  foreign=$(otool -L "$b" | grep '^	' | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/)' || true)
  [[ -z "$foreign" ]] || { echo "✗ ${b:t} links libraries outside the system:\n$foreign" >&2; bad=1; }
  rpaths=$(otool -l "$b" | grep -A2 LC_RPATH | grep -E '/opt/homebrew|/usr/local|/opt/local' || true)
  [[ -z "$rpaths" ]] || { echo "✗ ${b:t}: Homebrew rpath" >&2; bad=1; }
  personal=$(strings -a "$b" | grep -E '/Users/|/opt/homebrew/' || true)
  [[ -z "$personal" ]] || { echo "✗ ${b:t} holds paths of the Mac that built it:\n${personal[1,400]}" >&2; bad=1; }
  case ${b:t} in ff*)
    gpl=$(strings -a "$b" | grep -E -- '--enable-(gpl|nonfree)' || true)
    [[ -z "$gpl" ]] || { echo "✗ ${b:t}: GPL or nonfree build" >&2; bad=1; } ;;
  esac
done
exit $bad
