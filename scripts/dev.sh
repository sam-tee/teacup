#!/usr/bin/env bash
# Signed dev run (design 6): install one app as "<App> Dev.app" with a ".dev" bundle ID, then
# run it against an in-repo config with its state in the checkout's gitignored .cache/.
#
# usage: nix run .#dev | .#dev-wm | .#dev-utils [-- CONFIG]   (default: ./dev-config.toml)
#
# Why signed and installed: a window manager can do nothing without Accessibility, and an
# unsigned store build loses its grant on every rebuild. A fixed path, a fixed bundle ID and
# the same identity as `nix run .#install` let the grant survive rebuilds, separately from
# the installed copy's.
#
# Why through `open`: macOS charges a process started from a shell to the terminal app, so a
# directly executed binary would use the terminal's Accessibility grant, not its own. `open -W`
# launches it through LaunchServices and waits; its output comes back here, and Ctrl-C asks it
# to quit.
#
# env: TEACUP_APP            path to the built app (set by the flake)
#      TEACUP_SIGN_IDENTITY  codesign identity (default: first "Apple Development" one)
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

src="${TEACUP_APP:?TEACUP_APP must point at a built Teacup.app, TeaWM.app or TeaUtils.app}"
name="$(basename "$src" .app)"
cli="$(app_cli "$name")"
display="$name Dev"
bundle_id="party.samtee.$name.dev"
dest="$HOME/Applications/$display.app"
bin="$dest/Contents/MacOS/$name"

config="${1:-dev-config.toml}"
case "$config" in /*) ;; *) config="$PWD/$config" ;; esac
if [ ! -f "$config" ]; then
  echo "error: $config not found (run from the repo root, or pass a path: nix run .#dev -- FILE)" >&2
  exit 1
fi

# The checkout we're run from (`.git` is a file in worktrees, so test -e). Its dev-config.toml
# is a cheap sign that it's teacup and not some other repo.
root="$PWD"
while [ ! -e "$root/.git" ] && [ "$root" != / ]; do
  root="$(dirname "$root")"
done
if [ ! -e "$root/.git" ] || [ ! -f "$root/dev-config.toml" ]; then
  echo "error: not inside a teacup checkout (no .git with dev-config.toml above $PWD)" >&2
  exit 1
fi

# Both XDG dirs point at .cache, so the app uses .cache/<cli>/ctl.sock and so on. They must
# be absolute: the app ignores relative XDG paths and would fall back to ~/.local.
scratch="$root/.cache"
export XDG_STATE_HOME="$scratch" XDG_DATA_HOME="$scratch"

# Unix socket paths are limited to 103 bytes; past that the app runs without a socket.
sock="$scratch/$cli/ctl.sock"
socklen=$(printf %s "$sock" | wc -c)
if [ "$socklen" -gt 103 ]; then
  echo "error: control socket path is $((socklen)) bytes, over the 103-byte limit:" >&2
  echo "       $sock" >&2
  echo "       move the checkout somewhere with a shorter path." >&2
  exit 1
fi

# Replace this app's dev instance from an earlier run of this checkout.
quit_app "$bin"

if app_has_module "$name" wm; then
  wms="$(other_wms)"
  if [ -n "$wms" ]; then
    echo "error: another window manager is running:" >&2
    echo "$wms" | indent >&2
    echo "       stop it first (for Paneru: launchctl bootout gui/\$(id -u)/com.github.karinushka.paneru)." >&2
    exit 1
  fi
fi

conflicts="$(running_conflicts "$name")"
if [ -n "$conflicts" ]; then
  echo "error: another teacup app provides a module $display needs ($(app_modules "$name")):" >&2
  echo "$conflicts" | indent >&2
  echo "       quit it first (its menu, its CLI's \`quit\`, or kill PID)." >&2
  exit 1
fi

identity="$(signing_identity)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
staged="$tmp/$display.app"
cp -R "$src" "$staged"
chmod -R u+w "$staged"
# Before signing: the signature covers Info.plist, and the bundle ID is what the
# Accessibility grant is keyed on.
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleIdentifier $bundle_id" \
  -c "Set :CFBundleName $display" \
  -c "Set :CFBundleDisplayName $display" \
  "$staged/Contents/Info.plist"
sign_app "$identity" "$staged"
mkdir -p "$HOME/Applications"
rm -rf "$dest"
mv "$staged" "$dest"

mkdir -p "$scratch"
if [ -t 1 ]; then
  out="$(tty)"
else
  out="$scratch/$cli-dev.log"
  : >"$out"
fi

cat <<EOF
$display (dev build)
  app:      $dest (signed: $identity)
  config:   $config (passed as --config; reloads on save)
  scratch:  $scratch (gitignored)
  CLI:      XDG_STATE_HOME=$scratch nix run .#$cli -- status
  logs:     /usr/bin/log stream --level debug --predicate 'subsystem == "$bundle_id"'
  keybinds: [keybinds] commands run with XDG_STATE_HOME=$scratch; their output is in the log
  output:   $out
Accessibility is granted to "$display" separately from the installed $name.app.
Ctrl-C to stop.
EOF

stop() {
  trap - INT TERM HUP
  echo
  echo "stopping $display..."
  "$bin" quit >/dev/null 2>&1 || true
}
trap stop INT TERM HUP

# Run in the background so this shell can catch Ctrl-C; a non-interactive shell's background
# jobs ignore SIGINT, so `open` keeps waiting until the app has quit.
/usr/bin/open -W \
  --env "XDG_STATE_HOME=$scratch" --env "XDG_DATA_HOME=$scratch" \
  --stdout "$out" --stderr "$out" \
  "$dest" --args --config "$config" &
opener=$!

# Show that it came up: the socket answers once the start-up checks have passed.
for _ in $(seq 1 50); do
  if "$bin" status 2>/dev/null; then break; fi
  kill -0 "$opener" 2>/dev/null || break
  sleep 0.1
done

# `wait` returns early when a trapped signal arrives; keep waiting until `open` exits.
while kill -0 "$opener" 2>/dev/null; do
  wait "$opener" || true
done
echo "$display has quit"
