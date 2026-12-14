# teacup: roadmap

The build order for [design.md](design.md). Each step ends with something usable and gets its own commits. You switch dendrix from Paneru to teacup's window manager after step 3 or 4, whichever is when it's good enough for daily use.

## 1. Skeleton and tests

**Goal:** the project builds, installs signed, and the risky assumptions are checked before any real code depends on them.

- **Build setup:**
  - `flake.nix` (aarch64-darwin, nixos-unstable, Swift 6.4, `apple-sdk_27`, alejandra);
  - `nix/package.nix` with `doCheck`;
  - `Package.swift` with the `TeaKit`, `TeaWMCore`, `TeaWM` and `TeaUtils` library targets, plus **three thin executable targets** (`Teacup`, `TeaWMApp`, `TeaUtilsApp`, see design 2.4), and a test target for each pure module.
- **App bundles:** one Info.plist template and one bundle script, parameterised by app name and bundle ID. The teacup icon is copied from mac-utils.
- **Install and dev targets, one per app:**
  - `nix run .#install`, `.#install-wm` and `.#install-utils` sign the chosen app and install it to `~/Applications/`.
  - `nix run .#dev`, `.#dev-wm` and `.#dev-utils` sign the chosen app and install it as `<App> Dev.app` with a `.dev` bundle ID. It runs against `dev-config.toml` with state in `.cache/`, and refuses to start next to Paneru, AeroSpace or another teacup app providing the same module.
- **`nix/darwin-module.nix`** outline: `services.teacup.enable`, per-module `wm.enable` and `utils.enable`, `split`, `settings`, `launchAtLogin`, signed install on activation.
- **Tests** (small throwaway programs under `spikes/`, deleted or folded in once answered; results written to `docs/spikes.md`):
  1. **Caps Lock and modifiers:** with mac-utils' Caps Lock hold running, does a session-level `CGEventTap` see ⌃⌘+key? Also check that `RegisterEventHotKey` isn't needed anywhere.
  2. **Parking:** how far off-screen can a window go via AX before macOS moves it back? Check left and right edges and bottom corners, with "Displays have separate Spaces" on and the menu bar and Dock hidden.
  3. **Fullscreen placeholder:** from the main Space, does `AXRaise` + app activation switch to a native-fullscreen window's Space? Try the green button and **Helium video fullscreen**. Does the `CGWindowID` stay the same across entering and leaving, and which notifications fire?
  4. **Native tabs:** what AX reports for a Finder window with several tabs.
  5. **Gestures:** read three-finger swipe deltas and phases from the event tap, given dendrix's current trackpad settings.

**Done when:** all three apps build. `nix run .#dev-wm` launches a signed, do-nothing menubar app whose Accessibility grant survives a rebuild. `TeaWM.app` and `TeaUtils.app` run side by side, while `Teacup.app` refuses to start next to either. `docs/spikes.md` answers all five tests. If test 3 fails, design 4.4 falls back to the "fullscreen entry" design.

## 2. TeaKit

- TOML config: parsing (copied and adapted from mac-utils), live reload, `teacup config check`, falling back to the last good config.
- `[keys] super` alias, and key-combo parsing with AeroSpace-style names.
- The input centre: one session tap on its own thread, self-healing, which modules register bindings and gesture handlers with.
- `[keybinds]` shell commands.
- Unix socket and the CLI framework (`teacup status`, `teacup quit`, `teacup config check`).
- Menubar host with module sections, permission checks, logging, and one-off startup notifications for warnings.

**Done when:** `teacup status` works, a `[keybinds]` entry fires from `dev-config.toml`, and editing the config reloads it live.

## 3. Window manager on one monitor

Build `TeaWMCore` first, test-first. Then build the `TeaWM` adapter.

- **Core:**
  - workspaces 1–9;
  - the strip and columns;
  - focus and swap;
  - width presets, full width and fill-screen;
  - centring;
  - stacking into and out of columns (equal heights);
  - hybrid sizing on open and close, without overriding your own widths;
  - minimal scrolling and partly visible columns;
  - floating and sticky windows;
  - rules, and home workspaces with the same-app exception and the saved record of handled windows;
  - previous workspace;
  - skip-empty, no-wrap navigation;
  - focus after close;
  - saving and restoring the layout.
- **Adapter:**
  - watching apps and windows;
  - one AX worker thread per app with a timeout;
  - `_AXUIElementGetWindow`;
  - frame writes (size, position, size) with `AXEnhancedUserInterface` handling;
  - parking;
  - focus and raising;
  - external focus changes;
  - focus follows mouse and lazy mouse follows focus, without the two triggering each other;
  - three-finger swipes and `super`+scroll;
  - restoring windows on quit, and `teacup wm rescue`.
- **CLI:** every action, plus the `--json` queries.
- **Hand-testing:** `docs/testing.md` checklist.

**Done when:** you can drive a normal working day on the laptop with `TeaWM.app` via `nix run .#dev-wm`. Then the nix-darwin module is ready, and dendrix switches from Paneru to `TeaWM.app`, alongside mac-utils.

## 4. Robustness

- Native fullscreen placeholder columns (or the fallback).
- Minimised and hidden windows, native tabs.
- Sleep and wake, screen parameter changes.
- Warnings: separate Spaces, edge-drag tiling, system swipes, another WM running.
- Performance pass with Electron-heavy workspaces (T3 Code, Spotify).

**Done when:** every row of `docs/testing.md` sections 5, 7 and 8, and the ⌘Q and ⌘H rows of section 4, passes by hand, with the results recorded there. After a working day with T3 Code and Spotify, `tw status` shows `budgets: … all met`, or the budgets have been changed on purpose with the numbers recorded.

## 5. Multiple monitors

- Global workspaces shown on one monitor each.
- Optional pinning to a monitor.
- `super-tab` and `super-shift-tab`.
- Moving workspaces when a monitor is unplugged, and back when it returns.
- Parking that never shows up on the neighbouring display.

## 6. Utilities, then retire mac-utils

Rebuild on TeaKit, one module at a time, copying from mac-utils where the code is good:

1. Caps Lock tap-hold (`hold = "super"`);
2. reverse mouse scroll;
3. clipboard history (SQLite, popup, fuzzy, regexp);
4. colour picker;
5. sleep suspend;
6. keyboard cleaner.

At the same time, move the launcher keybinds into teacup's `[keybinds]`. Then switch dendrix to `services.teacup` only, with the combined `Teacup.app` or the split pair as you prefer. Remove `services.mac-utils` and archive the mac-utils repo.

## Back burner

Swipe preview overlay · workspace overlay when switching by key · animations · swipes that follow your fingers · event stream · tabbed columns and height presets · overview · always-centre · live previews.
