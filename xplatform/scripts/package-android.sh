#!/usr/bin/env bash
# Build the Flutter Android split-per-ABI APKs and copy them into xplatform/dist
# using the release naming convention:
#   echoleaf-<version>-android-<abi>.apk
#
# Usage (from repo root or anywhere):
#   xplatform/scripts/package-android.sh                   # build release + copy
#   xplatform/scripts/package-android.sh --skip-build      # copy existing APKs
#   xplatform/scripts/package-android.sh --debug           # build/copy debug APKs
#   xplatform/scripts/package-android.sh --version 0.2.0   # override version
#   xplatform/scripts/package-android.sh --out-dir DIR     # override output dir
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
XPLATFORM_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APK_DIR="$XPLATFORM_DIR/build/app/outputs/flutter-apk"
OUT_DIR="$XPLATFORM_DIR/dist"
MODE="release"
VERSION=""
skip_build=0

if ! command -v flutter >/dev/null 2>&1; then
  export PATH="$PATH:$HOME/flutter/bin"
fi

while [ "$#" -gt 0 ]; do
  case "$1" in
    --skip-build) skip_build=1 ;;
    --release) MODE="release" ;;
    --debug) MODE="debug" ;;
    --version)
      shift
      [ "$#" -gt 0 ] || { echo "missing value for --version" >&2; exit 2; }
      VERSION="$1"
      ;;
    --out-dir)
      shift
      [ "$#" -gt 0 ] || { echo "missing value for --out-dir" >&2; exit 2; }
      OUT_DIR="$1"
      ;;
    *)
      echo "unknown arg: $1" >&2
      exit 2
      ;;
  esac
  shift
done

if [ -z "$VERSION" ]; then
  VERSION="$(awk -F'[ :+]+' '/^version:/ {print $2; exit}' "$XPLATFORM_DIR/pubspec.yaml")"
fi
[ -n "$VERSION" ] || { echo "could not read version from pubspec.yaml" >&2; exit 1; }
echo "==> version $VERSION ($MODE)"

if [ "$skip_build" -eq 0 ]; then
  echo "==> flutter build apk --$MODE --split-per-abi"
  (cd "$XPLATFORM_DIR" && flutter pub get && flutter build apk "--$MODE" --split-per-abi)
fi

shopt -s nullglob
apks=("$APK_DIR"/app-*-"${MODE}".apk)
shopt -u nullglob

if [ "${#apks[@]}" -eq 0 ]; then
  echo "no split APKs matching $APK_DIR/app-*-${MODE}.apk" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
copied=()
for f in "${apks[@]}"; do
  base="${f##*/}"
  abi="${base#app-}"
  abi="${abi%-${MODE}.apk}"
  dest="$OUT_DIR/echoleaf-${VERSION}-android-${abi}.apk"
  cp "$f" "$dest"
  copied+=("$dest")
done

echo
echo "==> done. APKs in $OUT_DIR"
ls -lh "${copied[@]}"
