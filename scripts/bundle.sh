#!/usr/bin/env bash
# Assemble one of the three app bundles from a built executable.
# usage: bundle.sh <executable> <output-dir> <app-name> <bundle-id> [version]
#   e.g. bundle.sh .build/release/TeaWMApp out TeaWM party.samtee.TeaWM 0.1.0
#
# The SwiftPM products are called TeaWMApp and TeaUtilsApp so they don't clash with the
# library modules TeaWM and TeaUtils; inside the bundle the executable takes the app's name.
set -euo pipefail

bin="$1"
dest="$2"
name="$3"
bundle_id="$4"
version="${5:-0.1.0}"
root="$(cd "$(dirname "$0")/.." && pwd)"

app="$dest/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/$name"
sed -e "s/@VERSION@/$version/g" -e "s/@NAME@/$name/g" -e "s/@BUNDLE_ID@/$bundle_id/g" \
  "$root/Resources/Info.plist" >"$app/Contents/Info.plist"
printf 'APPL????' >"$app/Contents/PkgInfo"
# Compiled from Resources/AppIcon.icon by scripts/compile-icon.sh.
cp "$root/Resources/Assets.car" "$root/Resources/AppIcon.icns" "$app/Contents/Resources/"
