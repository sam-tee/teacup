#!/usr/bin/env bash
# Enforce the module boundaries in docs/design.md 2.1 that SwiftPM can't.
#
# `--explicit-target-dependency-import-check error` already rejects an import of a package
# target that isn't a declared dependency, but system frameworks are always importable, and
# the rule must not depend on someone remembering that flag.
#
# usage: check-imports.sh [repo-root]
set -euo pipefail

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
status=0

# forbid DIR REGEX WHY
forbid() {
  local dir="$root/Sources/$1"
  [ -d "$dir" ] || return 0
  local hits
  if hits="$(grep -rnE "^[[:space:]]*(@[_a-zA-Z]+[[:space:]]+)*import[[:space:]]+(class |struct |enum |func |protocol |var |let |typealias )?($2)([.[:space:]]|$)" "$dir")"; then
    echo "error: $1 $3:" >&2
    echo "$hits" >&2
    status=1
  fi
}

# The pure core: no UI, no Accessibility, no window server. Keeps it testable without
# permissions and stops macOS types leaking into the model.
forbid TeaWMCore 'AppKit|Cocoa|ApplicationServices|Carbon|SwiftUI|TeaKit|TeaWM|TeaUtils' \
  "must stay pure (no UI, Accessibility or teacup modules)"
# The utilities' pure core, the same rule: it's tested without permissions or a window server.
forbid TeaUtilsCore 'AppKit|Cocoa|ApplicationServices|Carbon|IOKit|SwiftUI|TeaKit|TeaWM|TeaWMCore|TeaUtils' \
  "must stay pure (no UI, event taps, HID or teacup modules)"
# The two feature sets only meet in an executable.
forbid TeaWM 'TeaUtils' "must not depend on TeaUtils"
forbid TeaUtils 'TeaWM|TeaWMCore' "must not depend on TeaWM"
forbid TeaKit 'TeaWM|TeaWMCore|TeaUtils' "is the foundation and must not depend on a feature module"
# AppKit only (design 1): SwiftUI's macros need a compiler plugin the nix toolchain lacks.
forbid '' 'SwiftUI' "must not use SwiftUI"

exit "$status"
