# shellcheck shell=bash
# Helpers shared by install.sh, dev.sh and release.sh. Sourced, not run.
#
# The app table must match AppSpec in Sources/TeaKit/AppSpec.swift.

all_apps="Teacup TeaWM TeaUtils"

app_cli() {
  case "$1" in
    Teacup) echo teacup ;;
    TeaWM) echo tea-wm ;;
    TeaUtils) echo tea-utils ;;
    *)
      echo "error: unknown app '$1' (expected one of: $all_apps)" >&2
      return 1
      ;;
  esac
}

app_modules() {
  case "$1" in
    Teacup) echo "wm utils" ;;
    TeaWM) echo wm ;;
    TeaUtils) echo utils ;;
  esac
}

app_has_module() {
  case " $(app_modules "$1") " in *" $2 "*) return 0 ;; esac
  return 1
}

# xdg_dir VAR DEFAULT: the XDG directory as the app sees it. Relative values are ignored, as
# the spec says and the app does, so the script and the app agree on where the socket is.
xdg_dir() {
  local v="${!1:-}"
  case "$v" in
    /*) echo "$v" ;;
    *) echo "$HOME/$2" ;;
  esac
}

# Prints "PID  COMMAND" for every running teacup app, installed or dev, that shares a module
# with app $1. The installed and dev builds have the same executable name, so one pgrep each
# finds both. The app runs the same check itself at start-up; this one gives a clearer error
# before anything is signed or launched.
running_conflicts() {
  local me="$1" other m pid
  for other in $all_apps; do
    for m in $(app_modules "$me"); do
      if app_has_module "$other" "$m"; then
        for pid in $(pgrep -x "$other" || true); do
          echo "$pid  $(ps -o command= -p "$pid" 2>/dev/null || echo '?')"
        done
        break
      fi
    done
  done
}

# Prints "PID NAME" for other window managers that would fight teacup's over every window.
other_wms() {
  pgrep -il -x 'paneru|aerospace|yabai|amethyst' || true
}

# The codesign identity: $TEACUP_SIGN_IDENTITY, else the first "Apple Development" one.
signing_identity() {
  local identity="${TEACUP_SIGN_IDENTITY:-}"
  if [ -z "$identity" ]; then
    identity="$(/usr/bin/security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')"
  fi
  if [ -z "$identity" ]; then
    echo "error: no valid 'Apple Development' signing identity found." >&2
    echo "       Create one in Xcode (Settings › Accounts) or set TEACUP_SIGN_IDENTITY." >&2
    return 1
  fi
  echo "$identity"
}

# sign_app IDENTITY APP [TIMESTAMP]: signed with the hardened runtime, as macOS expects of an app
# that asks for Accessibility. A stable identity at a fixed path keeps the grant across rebuilds.
# TIMESTAMP is codesign's timestamp flag: `--timestamp=none` (the default, for local installs,
# which then need no network) or `--timestamp` for a release, which notarisation requires and
# which keeps the signature valid after the certificate expires. These are the only signing
# flags; install.sh, dev.sh and release.sh all sign through here.
sign_app() {
  /usr/bin/codesign --force --options runtime "${3:---timestamp=none}" --sign "$1" "$2"
  /usr/bin/codesign --verify --strict "$2"
}

# quit_app BIN: asks a running copy to quit over its socket (the CLI never starts the app) and
# waits up to five seconds for it to go.
quit_app() {
  local bin="$1"
  [ -x "$bin" ] || return 0
  "$bin" quit >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do
    pgrep -f "^$bin( |\$)" >/dev/null || return 0
    sleep 0.1
  done
  echo "warning: $bin is still running" >&2
}

# Indents a list of processes under an error message.
indent() {
  sed 's/^/       /'
}
