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

**Deferred at your request:** there's no second monitor to test with. Not done; it comes back when one is to hand. Step 6 doesn't depend on it.

- Global workspaces shown on one monitor each.
- Optional pinning to a monitor.
- `super-tab` and `super-shift-tab`.
- Moving workspaces when a monitor is unplugged, and back when it returns.
- Parking that never shows up on the neighbouring display.

## 6. Utilities, then retire mac-utils

Rebuild on TeaKit in `TeaUtils`, copying from mac-utils where the code is good, in three batches. Each ports the pure logic and its tests into `TeaUtilsCore`, replaces its free-form config sections with typed ones, and adds typed nix-darwin options. The utilities refuse to run while mac-utils does (design 7), so each batch is tested with mac-utils stopped.

### 6a. Input utilities (built; hand-tested except reverse scroll, testing-stage-6 section 4)

- Caps Lock tap-hold (`hold = "super"`): its own HID tap, the F18 `UserKeyMapping` with the replaced mapping put back, crash recovery.
- Reverse mouse scroll: a scroll rewriter in TeaKit's session tap, after the WM's swallowing.
- Keyboard cleaner: its own HID tap while on, mac-utils' exits, an AppKit overlay.
- The mac-utils guard, the menu's *Utilities* section, `status` lines, `caps-lock`, `scroll` and `clean` commands.
- `[caps_lock]`, `[scroll]` and `[cleaner]`, typed, in `dev-config.toml`, the README and the nix-darwin module.

**Done when:** every section of [testing-stage-6.md](testing-stage-6.md) passes with `TeaUtils Dev` next to `TeaWM Dev`. In particular: Caps Lock's hold drives `super` bindings and `super` + wheel, before and after a sleep; quitting and a crash both leave `hidutil property --get UserKeyMapping` as it was; and starting mac-utils turns the utilities off without breaking its Caps Lock.

### 6b. Clipboard history (built; hand-testing next, testing-stage-6b)

- History (SQLite), the popup with exact, fuzzy and regexp search, pinning, ignore rules, and `clip …`.
- Its hotkey (`ctrl-shift-v` in your setup) as a TeaKit binding, checked for clashes: `[clipboard] hotkey`, bound only while the utilities may run.
- `clip import-mac-utils`, opt-in: reads a copy of mac-utils' database, never the database itself.
- `[clipboard]`, typed, in `dev-config.toml`, the README and the nix-darwin module; the menu's *Clipboard History…*, *Record Clipboard* and *Ignore Next Copy*; `status` lines.

**Done when:** a working day on the clipboard history of `TeaUtils Dev` (with mac-utils stopped) loses nothing you'd have found in mac-utils', and the history migrates from mac-utils' database, or you decide to start afresh. [testing-stage-6b.md](testing-stage-6b.md) walks through both.

### 6c. Colour picker, sleep suspend, launcher keybinds and the nix options (built; hand-testing next, testing-stage-6c)

- Colour picker (`colour …`, the menu, `[colour] hotkey` = `ctrl-cmd-p`, Screen Recording never prompted for) and sleep suspend (`suspend …`, the menu's switch, `[suspend] hotkey`, an IOKit assertion). The toast's colour swatch is back.
- `[cleaner] hotkey`, so every mac-utils `[hotkeys]` entry has its place, each in its utility's section, all checked for clashes and bound only while mac-utils isn't running.
- The launcher keys (`super-enter/e/b/t/z`) can move into `[keybinds]`; `dev-config.toml` has them commented out while mac-utils runs. In the split pair, `TeaUtils.app` runs `[keybinds]`, and `TeaWM.app` only while it runs alone (design 2.4).
- TeaKit: the HID gesture tap and MultitouchSupport run only while a module subscribes to gestures (the WM), so `TeaUtils.app` has neither (design 2.2).
- Typed nix-darwin options for every section (`colour`, `suspend`, `cleaner.hotkey`), with the split pair's config also checked by Teacup's CLI so a clash across modules fails the build. [dendrix.md](dendrix.md) is the module to paste.

**Done when:** `TeaUtils.app` does everything mac-utils does for you, and a dendrix config with `services.teacup` only builds and passes `config check` (the second half was checked with the module in [dendrix.md](dendrix.md), combined and split). [testing-stage-6c.md](testing-stage-6c.md) walks through the first, including a swipe-and-sleep check that the WM is unchanged.

**Then the switch is yours to apply:** in dendrix, enable `services.teacup` with both modules (the combined `Teacup.app`, or `split = true` for the pair), remove `services.mac-utils`, and archive the mac-utils repo.

## Back burner

Swipe preview overlay · workspace overlay when switching by key · animations · swipes that follow your fingers · event stream · tabbed columns and height presets · overview · always-centre · live previews.
