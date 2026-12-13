#!/usr/bin/env bash
# Copy one built teacup app to ~/Applications, sign it with a stable identity, link its CLI
# and (re)start it. Adapted from mac-utils' install.sh.
#
# A stable signing identity + fixed install path is what lets macOS keep the Accessibility
# grant across rebuilds.
#
# env: TEACUP_APP            path to the built Teacup.app, TeaWM.app or TeaUtils.app (set by the flake)
#      TEACUP_SIGN_IDENTITY  codesign identity (default: first "Apple Development" one)
#      TEACUP_BIN_DIR        where to symlink the CLI (default ~/.local/bin, "" to skip)
#      TEACUP_CONFIG         a config.toml to symlink into place (the nix-darwin module sets this)
#      TEACUP_IF_CHANGED     1 = do nothing to the app if this exact build is already installed
#                            and signed (so activations don't restart it every time)
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

src="${TEACUP_APP:?TEACUP_APP must point at a built Teacup.app, TeaWM.app or TeaUtils.app}"
name="$(basename "$src" .app)"
cli="$(app_cli "$name")"
dest="$HOME/Applications/$name.app"
bin="$dest/Contents/MacOS/$name"
bindir="${TEACUP_BIN_DIR-$HOME/.local/bin}"

config="${TEACUP_CONFIG:-}"
# One config file for all three apps (design 2.4).
config_dest="$(xdg_dir XDG_CONFIG_HOME .config)/teacup/config.toml"
stamp="$(xdg_dir XDG_STATE_HOME .local/state)/$cli/installed-from"

link_config() {
  [ -n "$config" ] || return 0
  mkdir -p "$(dirname "$config_dest")"
  # Keep a hand-written config once rather than silently replacing it.
  if [ -e "$config_dest" ] && [ ! -L "$config_dest" ] && [ ! -e "$config_dest.bak" ]; then
    mv "$config_dest" "$config_dest.bak"
    echo "moved existing $config_dest to $config_dest.bak"
  fi
  ln -sfn "$config" "$config_dest"
}

link_cli() {
  [ -n "$bindir" ] || return 0
  mkdir -p "$bindir"
  ln -sfn "$bin" "$bindir/$cli"
  echo "linked $bindir/$cli"
  case ":$PATH:" in
    *":$bindir:"*) ;;
    *) echo "note: $bindir is not on your PATH" ;;
  esac
}

# Starts the app unless another teacup app already provides one of its modules; the app
# would refuse anyway, but with an alert rather than a message here.
start_app() {
  local conflicts
  conflicts="$(running_conflicts "$name")"
  if [ -n "$conflicts" ]; then
    echo "note: not starting $name: another teacup app provides the same module:"
    echo "$conflicts" | indent
    echo "      quit it, then: open -g '$dest'"
    return 0
  fi
  # Fails without a GUI session (e.g. activation over ssh); the login agent starts it later.
  /usr/bin/open -g "$dest" || echo "note: could not start $name now; it will start at next login"
}

identity="$(signing_identity)"

link_config

if [ "${TEACUP_IF_CHANGED:-0}" = 1 ] && [ -d "$dest" ] &&
  [ "$(cat "$stamp" 2>/dev/null)" = "$src|$identity" ] &&
  /usr/bin/codesign --verify --strict "$dest" 2>/dev/null; then
  echo "$name: $dest is up to date"
  link_cli
  # It may have been stopped to make way for another teacup app (say, after switching the
  # nix-darwin module's `split`); start it again if so.
  pgrep -f "^$bin( |\$)" >/dev/null || start_app
  exit 0
fi

quit_app "$bin"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp -R "$src" "$tmp/$name.app"
chmod -R u+w "$tmp/$name.app"
sign_app "$identity" "$tmp/$name.app"

mkdir -p "$HOME/Applications"
rm -rf "$dest"
mv "$tmp/$name.app" "$dest"
mkdir -p "$(dirname "$stamp")"
echo "$src|$identity" >"$stamp"
echo "installed $dest (signed: $identity)"

link_cli
start_app
