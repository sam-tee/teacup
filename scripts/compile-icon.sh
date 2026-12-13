#!/usr/bin/env bash
# Compile Resources/AppIcon.icon (edit it in Icon Composer) into the files the app bundle uses:
#   Resources/Assets.car    the macOS 26+ icon, with light, dark and tinted appearances
#   Resources/AppIcon.icns  the fallback for older macOS
# Needs Xcode's actool, so it can't run inside the nix build; commit both outputs.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! /usr/bin/xcrun actool "$root/Resources/AppIcon.icon" \
  --compile "$tmp" \
  --app-icon AppIcon \
  --platform macosx \
  --target-device mac \
  --minimum-deployment-target 15.0 \
  --output-partial-info-plist "$tmp/partial.plist" \
  --errors --warnings --output-format human-readable-text >"$tmp/actool.log" 2>&1; then
  cat "$tmp/actool.log" >&2
  exit 1
fi

cp "$tmp/Assets.car" "$tmp/AppIcon.icns" "$root/Resources/"
echo "updated Resources/Assets.car and Resources/AppIcon.icns"
