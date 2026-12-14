#!/usr/bin/env bash
# Sign, check and zip the three built apps for a release. Run by .github/workflows/release.yml,
# and locally to test it (with no signing variables set it makes an ad-hoc release, which
# touches no keychain).
#
# usage: release.sh [-o OUTDIR] [-n NOTES] VERSION SOURCE...
#   VERSION  the release version, e.g. 0.2.0; every app's CFBundleShortVersionString must match
#   SOURCE   a nix output holding Applications/*.app (`nix build .#all`), or an .app itself
#            (`nix build .#teacup .#tea-wm .#tea-utils` gives result, result-1, result-2)
#   -o       where the zips go (default: dist); it must not exist yet or be empty
#   -n       also write the release notes, in Markdown, to this file
#
# Writes OUTDIR/Teacup-VERSION.zip, TeaWM-VERSION.zip, TeaUtils-VERSION.zip, SHA256SUMS, and
# OUTDIR/signing-level (one word, for the workflow; not a release asset).
#
# The signing level comes from the environment, never from a search of your keychains:
#   developer-id  TEACUP_SIGN_IDENTITY is a "Developer ID Application" identity and notary
#                 credentials are set: signed with a secure timestamp, notarised and stapled.
#   certificate   TEACUP_SIGN_IDENTITY is set, but there are no notary credentials or it isn't a
#                 Developer ID identity: signed with a secure timestamp, not notarised.
#   ad-hoc        TEACUP_SIGN_IDENTITY is unset, empty or "-": ad-hoc signed.
#
# env: TEACUP_SIGN_IDENTITY  codesign identity (name or SHA-1) in a keychain on the search list
#      NOTARY_KEY_P8         App Store Connect API key (.p8 contents, raw or base64), with
#      NOTARY_KEY_ID         its key ID and
#      NOTARY_ISSUER_ID      its issuer ID (preferred), or instead
#      APPLE_ID              an Apple ID,
#      APPLE_TEAM_ID         its team ID and
#      APPLE_APP_PASSWORD    an app-specific password for it
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
  sed -n 's/^# \{0,1\}//; 6,11p' "${BASH_SOURCE[0]}" >&2
  exit 2
}

die() {
  echo "error: $*" >&2
  [ "${GITHUB_ACTIONS:-}" != true ] || echo "::error title=release.sh::$*"
  exit 1
}

# Loud in a terminal, and an annotation on the run's summary page in GitHub Actions.
warn() {
  echo "warning: $*" >&2
  [ "${GITHUB_ACTIONS:-}" != true ] || echo "::warning title=Release signing::$*"
}

out=dist
notes=
while getopts o:n:h opt; do
  case "$opt" in
    o) out="$OPTARG" ;;
    n) notes="$OPTARG" ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))
[ $# -ge 2 ] || usage
version="$1"
shift

case "$version" in
  v*) die "give the version without the 'v' ($version)" ;;
  [0-9]*) ;;
  *) die "'$version' doesn't look like a version" ;;
esac

# --- Find the three apps --------------------------------------------------------------------

found=""
add_app() {
  local app="$1" name
  name="$(basename "$app" .app)"
  app_cli "$name" >/dev/null || die "$app is not one of the teacup apps"
  case " $found " in *" $name "*) die "$name.app was given twice" ;; esac
  found="$found $name"
  eval "src_$name=\"\$app\""
}
for s in "$@"; do
  s="${s%/}"
  if [ -d "$s" ] && [ "${s%.app}" != "$s" ]; then
    add_app "$s"
  elif [ -d "$s/Applications" ]; then
    for a in "$s"/Applications/*.app; do
      if [ -d "$a" ]; then add_app "$a"; fi
    done
  else
    die "$s is neither an .app nor a directory with Applications/*.app in it"
  fi
done
for name in $all_apps; do
  case " $found " in *" $name "*) ;; *) die "no $name.app among: $*" ;; esac
done

# --- Choose the signing level ---------------------------------------------------------------

identity="${TEACUP_SIGN_IDENTITY:-}"
[ "$identity" != - ] || identity=""

notary=""
if [ -n "${NOTARY_KEY_P8:-}${NOTARY_KEY_ID:-}${NOTARY_ISSUER_ID:-}" ]; then
  [ -n "${NOTARY_KEY_P8:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ] ||
    die "an App Store Connect API key needs all of NOTARY_KEY_P8, NOTARY_KEY_ID and NOTARY_ISSUER_ID"
  notary=api-key
elif [ -n "${APPLE_ID:-}${APPLE_TEAM_ID:-}${APPLE_APP_PASSWORD:-}" ]; then
  [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ] ||
    die "notarising with an Apple ID needs all of APPLE_ID, APPLE_TEAM_ID and APPLE_APP_PASSWORD"
  notary=apple-id
fi

if [ -z "$identity" ]; then
  level=ad-hoc
  sign_with=-
  # A secure timestamp needs a real certificate; ad-hoc signatures don't have one.
  timestamp=--timestamp=none
  [ -z "$notary" ] || warn "notary credentials are set but there is no certificate, so they are ignored"
else
  # The identity's full name, to tell what kind of certificate it is. Only valid identities
  # are listed, so an expired or untrusted certificate fails here rather than in codesign.
  line="$(/usr/bin/security find-identity -v -p codesigning | grep -F -- "$identity" | head -n 1 || true)"
  [ -n "$line" ] || die "TEACUP_SIGN_IDENTITY matches no valid code-signing identity in the keychain search list"
  identity_name="$(printf '%s\n' "$line" | awk -F'"' '{ print $2 }')"
  sign_with="$identity"
  timestamp=--timestamp
  case "$identity_name" in
    "Developer ID Application:"*) developer_id=1 ;;
    *) developer_id=0 ;;
  esac
  if [ -n "$notary" ] && [ "$developer_id" = 1 ]; then
    level=developer-id
  else
    level=certificate
    if [ -n "$notary" ]; then
      warn "notarisation needs a 'Developer ID Application' certificate, and this one isn't; signing without notarisation"
    fi
  fi
fi

echo "teacup $version: signing level '$level'"

# --- Stage, sign and check ------------------------------------------------------------------

if [ -e "$out" ] && [ -n "$(ls -A "$out")" ]; then
  die "$out already exists and isn't empty"
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
work="$tmp/apps"
mkdir -p "$work"

for name in $all_apps; do
  eval "src=\"\$src_$name\""
  app="$work/$name.app"
  # shellcheck disable=SC2154 # set by the eval above
  cp -R "$src" "$app"
  chmod -R u+w "$app"
  # Extended attributes would make codesign refuse ("resource fork, Finder information, or
  # similar detritus not allowed").
  /usr/bin/xattr -cr "$app"
  got="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
  [ "$got" = "$version" ] || die "$name.app is version $got, not $version (the version is set in nix/package.nix)"
  # A Mac without nix has no /nix/store, so the app must only load system libraries. (Its
  # rpath into the store is harmless: nothing is loaded through it.)
  if /usr/bin/otool -L "$app/Contents/MacOS/$name" | grep -q /nix/store; then
    die "$name.app links a library in /nix/store, so it won't run without nix"
  fi
  echo "signing $name.app"
  sign_app "$sign_with" "$app" "$timestamp"
  /usr/bin/codesign --verify --strict --deep --verbose=2 "$app"
done

# --- Notarise -------------------------------------------------------------------------------

notarise() {
  local zip="$tmp/notarise.zip" result="$tmp/notary.json" status id
  local -a auth
  if [ "$notary" = api-key ]; then
    local key="$tmp/AuthKey.p8"
    (
      umask 077
      case "$NOTARY_KEY_P8" in
        *"-----BEGIN"*) printf '%s\n' "$NOTARY_KEY_P8" >"$key" ;;
        *) printf '%s' "$NOTARY_KEY_P8" | /usr/bin/base64 --decode >"$key" ;;
      esac
    )
    grep -q -- "-----BEGIN PRIVATE KEY-----" "$key" ||
      die "NOTARY_KEY_P8 is neither a .p8 key nor the base64 of one"
    auth=(--key "$key" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
  else
    auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
  fi

  # One submission for all three apps; each gets its own ticket.
  /usr/bin/ditto -c -k --keepParent "$work" "$zip"
  echo "submitting to Apple's notary service (this usually takes a few minutes)"
  # The exit status alone doesn't say whether Apple accepted it, so read the result.
  /usr/bin/xcrun notarytool submit "$zip" "${auth[@]}" --wait --timeout 1h \
    --output-format json >"$result" || true
  status="$(/usr/bin/plutil -extract status raw -o - "$result" 2>/dev/null || echo unknown)"
  id="$(/usr/bin/plutil -extract id raw -o - "$result" 2>/dev/null || true)"
  echo "notarisation: ${status} ${id:+(submission $id)}"
  if [ "$status" != Accepted ]; then
    cat "$result" >&2 || true
    if [ -n "$id" ]; then
      echo "Apple's log for the submission:" >&2
      /usr/bin/xcrun notarytool log "$id" "${auth[@]}" >&2 || true
    fi
    die "notarisation failed (status: $status)"
  fi
  rm -f "$zip" "$tmp/AuthKey.p8"

  for name in $all_apps; do
    /usr/bin/xcrun stapler staple "$work/$name.app"
    /usr/bin/xcrun stapler validate "$work/$name.app"
    /usr/bin/codesign --verify --strict --deep --verbose=2 "$work/$name.app"
    # Gatekeeper's own verdict, as a downloaded copy would get it.
    /usr/sbin/spctl -a -vv -t exec "$work/$name.app"
  done
}
[ "$level" != developer-id ] || notarise

# --- Zip, then check the zips ---------------------------------------------------------------

# After stapling: the ticket goes inside the bundle, so it must be in the zip.
for name in $all_apps; do
  zip="$name-$version.zip"
  /usr/bin/ditto -c -k --keepParent "$work/$name.app" "$out/$zip"
  check="$tmp/check-$name"
  /usr/bin/ditto -x -k "$out/$zip" "$check"
  /usr/bin/codesign --verify --strict --deep "$check/$name.app" ||
    die "$zip doesn't unpack to a validly signed $name.app"
  echo "wrote $out/$zip"
done
(cd "$out" && /usr/bin/shasum -a 256 -- *.zip >SHA256SUMS)
echo "$level" >"$out/signing-level"

# --- Release notes --------------------------------------------------------------------------

docs="https://git.samtee.uk/Cuppa/teacup/src/branch/main/docs/getting-started.md"

write_notes() {
  cat <<EOF
Three apps, each a zip with the app and its command-line tool inside. Teacup.app is the usual choice.

| Download | Contains | CLI |
| --- | --- | --- |
| \`Teacup-$version.zip\` | The window manager and the utilities | \`teacup\` |
| \`TeaWM-$version.zip\` | The window manager only | \`tea-wm\` |
| \`TeaUtils-$version.zip\` | The utilities only | \`tea-utils\` |

Needs a Mac with Apple silicon, running macOS 15 or later.

## Signing

EOF
  case "$level" in
    developer-id)
      cat <<'EOF'
**Signed with a Developer ID certificate and notarised by Apple.** macOS opens it straight away, and because every release has the same signature, Accessibility carries over when you update.
EOF
      ;;
    certificate)
      cat <<'EOF'
**Signed, but not notarised.** macOS will block the app the first time you open it ("Apple could not verify…"). Choose *Done*, then go to System Settings › Privacy & Security, scroll down and choose *Open Anyway*. You only need to do this once per app. Releases are signed with the same certificate, so Accessibility carries over when you update.
EOF
      ;;
    ad-hoc)
      cat <<'EOF'
**Not signed with a certificate (ad-hoc signature), and not notarised.** macOS will block the app until you approve it: open it, choose *Done*, then go to System Settings › Privacy & Security, scroll down and choose *Open Anyway*. Each release has a different signature, so **after every update you need to approve it again and re-grant Accessibility**: in System Settings › Privacy & Security › Accessibility, remove the old entry with **−** and switch the new one on.
EOF
      ;;
  esac
  cat <<EOF

## Install

1. Download the zip for the app you want and open it, which unpacks the app.
2. Move the app to \`~/Applications\` (or \`/Applications\`), replacing any earlier version. Quit the old one first with \`teacup quit\` or its menu.
3. Open it. It appears in the menu bar.
4. Grant Accessibility: choose *Grant Accessibility…* in its menu, or System Settings › Privacy & Security › Accessibility.
5. Optionally, put the CLI on your \`PATH\`:
   \`\`\`sh
   ln -s ~/Applications/Teacup.app/Contents/MacOS/Teacup ~/.local/bin/teacup
   \`\`\`

[Getting started]($docs#install-a-release) has the details and the first steps.

To check the downloads, put them next to \`SHA256SUMS\` and run \`shasum -a 256 -c SHA256SUMS --ignore-missing\`.
EOF
}
if [ -n "$notes" ]; then
  write_notes >"$notes"
  echo "wrote $notes"
fi

# --- Say what happened ----------------------------------------------------------------------

echo
echo "================================================================"
case "$level" in
  developer-id)
    echo "teacup $version: signed with a Developer ID, notarised and stapled"
    ;;
  certificate)
    echo "teacup $version: SIGNED BUT NOT NOTARISED"
    warn "signed with a certificate but not notarised: macOS will block the apps until they're approved in System Settings › Privacy & Security"
    ;;
  ad-hoc)
    echo "teacup $version: AD-HOC SIGNED (no certificate, not notarised)"
    warn "ad-hoc signed: macOS will block the apps until they're approved, and Accessibility must be re-granted after every update"
    ;;
esac
echo "signing level: $level"
echo "================================================================"
