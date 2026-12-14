# teacup: design

teacup is a single macOS menubar app containing two independent feature sets:

- **tea-wm**: a scrolling tiling window manager (niri-style columns on a horizontal strip) with fixed, numbered workspaces.
- **utilities**: the tools that live in mac-utils today (clipboard history, Caps Lock tap-hold, reverse mouse scroll, colour picker, sleep suspend, keyboard cleaner, shell-command keybinds).

It replaces both Paneru/AeroSpace and mac-utils on `mba`. It is a personal daily driver, built to the standard of mac-utils (signed install, nix-darwin module, live-reloading config, CLI, tests, a README that explains behaviour). It is not aimed at a public release, so options exist only where they are actually used.

This document records every decision made while designing it, with the reasoning. The build order is in [roadmap.md](roadmap.md).

Status: steps 1–4 of the [roadmap](roadmap.md) are built; step 5 (multiple monitors) is deferred; step 6's three batches (the input utilities, clipboard history, then the colour picker, sleep suspend, launcher keybinds and the nix options) are built, the last two awaiting hand-testing. Sections changed by what building found say so.

---

## 1. Platform and toolchain

| Decision | Choice | Why |
| --- | --- | --- |
| Language | Swift 6 throughout | mac-utils already proves Swift 6.4 + `apple-sdk_27` build cleanly from nixpkgs. AeroSpace and OmniWM (Swift) are the most useful references. A Swift menubar UI was wanted anyway, and a Rust core would need a Swift bridge and two toolchains. |
| UI toolkit | AppKit only, no SwiftUI | In the macOS 27 SDK, SwiftUI's `@State` is a macro whose compiler plugin ships only with Xcode. dendrix's `aerospace-tiling` build had to patch around this. AppKit needs no macros, and mac-utils is already pure AppKit (menu, clipboard panel, colour picker), so nothing you use changes. Menus are native `NSMenu` either way. SwiftUI would mainly have made a settings window quicker to write, and settings live in TOML. |
| Platform | `aarch64-darwin` only | A macOS window manager can't run on Linux. This deliberately overrides the global "three systems" flake rule, as mac-utils does. |
| Packaging | `flake.nix` on nixos-unstable, `alejandra` formatter | Global conventions. Same layout as mac-utils: `nix/package.nix`, `nix/darwin-module.nix`, `scripts/`. |
| Signing | Your *Apple Development* identity, applied outside the nix build by `nix run .#install` | macOS keeps Accessibility grants only across rebuilds signed by the same identity at the same path. The build sandbox can't reach the keychain. A self-signed or free certificate is fine. |
| Repo | Forgejo, `Cuppa/teacup` (for now) | Same owner as mac-utils. Nothing is pushed until you say so. |
| Name | `teacup`: `Teacup.app`, `teacup` CLI, bundle ID `party.samtee.Teacup`, logging subsystem `party.samtee.Teacup` | Keeps the teacup icon and the Cuppa naming. Plain `tea` is the Gitea/Forgejo CLI. Split apps are named in 2.4. |

## 2. Architecture

### 2.1 One process, separate modules

One app and one process, made of Swift modules whose boundaries the compiler enforces:

```
TeaKit        shared foundation, no features of its own
  ├─ TeaUtils    clipboard, caps lock, scroll reverse, colour picker, suspend, cleaner
  └─ TeaWM       window manager (macOS layer)
       └─ TeaWMCore   pure layout model, no AppKit/AX, fully unit-tested
Teacup        executable: wires modules together; app when launched as an app, CLI otherwise
```

- `TeaWM` may not import `TeaUtils`, and `TeaUtils` may not import `TeaWM`. Each module depends only on `TeaKit`.
- Each module is switched on and off in the config (`[wm] enabled = false`). To use the utilities with AeroSpace or another WM, turn the WM off.
- Because the sources are separate, the same repo also builds **WM-only and utils-only apps** (see 2.4).
- Trade-off accepted for the combined app: a crash in the WM also restarts the utilities. launchd `KeepAlive` restarts the app, and the WM restores its saved layout (see 4.9). Running the two split apps instead gives crash isolation, at the cost of two permission grants.

**Rejected alternatives:**
- **Two repos:** copied infrastructure kept in step by hand.
- **Three repos with a shared `tea-kit` flake input:** three flakes to keep in step, for a single developer.

### 2.2 TeaKit responsibilities

- **Config:** one TOML file, `~/.config/teacup/config.toml`, with a section per module. It reloads live on save and is validated with `teacup config check`. An invalid file falls back to the last good config and the error is reported.
- **Keys:** key-combo parsing, plus a **`super` alias** defined once (`[keys] super = "ctrl-cmd"`). Every binding can say `super-h`, and Caps Lock's hold can send `super`. The built-in default is `ctrl-alt-cmd`; your config sets `ctrl-cmd`.
- **Data:** `$XDG_DATA_HOME/teacup` (`~/.local/share/teacup`), shared by the three apps like the config, for what should outlive a crash or a switch between them: the clipboard history (7).
- **Input:** two event taps that every module registers with. A session-level tap on its own thread handles keys, mouse movement and clicks: its callback only matches the event and hands the action on, so typing never waits behind the main thread. A HID-level tap on the main run loop handles scrolling and gesture events, as Paneru's and AeroSwipe's do: it swallows a swipe's gesture and scroll events. The fingers themselves come from the trackpad (MultitouchSupport, 2.5), because touches decoded from gesture events stopped after sleep. It's rebuilt on every wake. Both re-enable themselves when macOS disables them for timeout, using mac-utils' self-healing approach. Carbon hotkeys aren't used: the taps are needed anyway for gestures, hover focus and modal bindings, and Accessibility is required anyway.
  - **Caps Lock tap-hold** stays a separate HID-level tap inside `TeaUtils`, on its own thread as in mac-utils. It has to run before the session tap so that the WM sees the modifiers Caps Lock adds. It adds them to scrolling too, so the WM's gesture tap is appended at the **tail** of the HID taps (step 6; it was at the head): every head-inserted HID tap, Caps Lock's in this app or in `TeaUtils.app`, runs before it, and Caps Lock + wheel is `super` + scroll. Without that, the order of two head-inserted taps is whichever was created last, and the WM's is rebuilt on every wake.
  - **The Caps Lock → F18 mapping** (each keyboard's HID `UserKeyMapping`) is read through IOKit but written by `/usr/bin/hidutil property --set` (step 6, found in testing): on macOS 27 an app can't set it itself, because `IOHIDServiceClientSetProperty` needs the private `com.apple.private.hid.client.admin` entitlement and without it only logs in WindowServer, while hidutil carries Apple's own. Each keyboard is picked out for hidutil by its `VendorID`, `ProductID`, `LocationID`, `Transport` and its own `PrimaryUsagePage`/`PrimaryUsage` (the registry ID can't be matched on, and without the usage it would also hit the trackpad and other services of the same device); a write that would also change a keyboard that wants a different list is skipped. A write is never taken on trust: the lists are read again afterwards, the mapping is only claimed (and recorded for crash recovery) for keyboards that carry it, and if none does, `status` says `inactive (…)` with hidutil's output or "the keyboard mapping didn't take", and the 15 s check keeps trying. A removal that doesn't take keeps the record, so the next start tries again.
  - **Reverse mouse scroll** has no tap of its own. TeaKit's session tap takes a **scroll rewriter** from one module, which says which axes of each scroll event to flip; TeaKit flips them. Being in the session tap, it runs after every HID tap, so the WM has already swallowed `super` + scroll and swipe scrolling, and only what passes is reversed. That holds whether the WM and the utilities share one app or not, which a rewriter in the HID gesture tap couldn't promise (two apps' HID taps run in creation order). It also keeps scrolling off the main thread, as mac-utils' own scroll thread did, and sees events a mouse driver posts at session level. The WM therefore always reads deltas as macOS made them, never reversed.
  - **The keyboard cleaner** swallows every key, which the session tap must never do (spike 1). It's a mode of its own: a HID tap created when cleaning starts, at the head of the HID taps, and removed when it ends, with mac-utils' exits (both ⌘ keys held, the timeout, an Unlock button).
  - **Order, then:** Caps Lock, the cleaner while it's on, the WM's gesture tap, then the session tap (bindings, then the scroll rewriter).
  - **The gesture tap only when wanted** (step 6c): the HID gesture tap and MultitouchSupport, with their wake rebuilds, re-attaches, device watcher and health checks, run only while some module subscribes to gestures and scrolling, which is the WM while it runs. A process with the utilities alone (`TeaUtils.app`) has no gesture tap and reads no trackpad frames, where before it did both at trackpad frame rate for nobody. They start once the session tap is in and a subscriber is there, whichever comes second, and stop when the last subscriber goes (the WM switched off, or another WM running). The mechanics while they run are unchanged: the WM subscribes in its `start`, before the input centre's, so it gets them at start as before, and its resubscribing on every check and reload is a no-op. Reverse mouse scroll doesn't need them: it's on the session tap.
- **`[keybinds]`:** shell-command bindings, for example `super-enter = "open -a Ghostty"`. These live in TeaKit, not TeaUtils, because they're useful with either module. Which app runs them in the split pair is in 2.4.
- **IPC and CLI:** a Unix socket at `$XDG_STATE_HOME/teacup/ctl.sock`. The same binary runs as the CLI client.
- **Menubar host:** modules contribute menu sections. Your menu bar is hidden (`_HIHideMenuBar`), so the menu is secondary. Anything important is also available from `teacup status`.
- **Permissions:** checks the Accessibility state (and the utilities check Screen Recording, for the colour picker) and reports it in `teacup status`. Neither is ever prompted for.
- **Logging:** `os_log` / `Logger` under the `party.samtee.Teacup` subsystem.
- **Install and dev scripts:** signed install, signed dev run (see 6), and the nix-darwin module.

### 2.3 TeaWM layering

- **`TeaWMCore`** is pure Swift with value types. It holds workspaces, columns, windows, rules, sizing policy and focus history. Its interface is roughly:

  ```
  (state, event or command) → (new state, [effect])
  ```

  Effects include "set frame of window W to R", "focus W", "raise W" and "park W". It knows nothing about AX, AppKit or threads, and is tested exhaustively with `swift test` against fake screens and windows.
- **`TeaWM`** is the macOS adapter:
  - it watches apps and windows (NSWorkspace notifications and AX observers);
  - it turns what it sees into core events;
  - it applies effects through the AX layer;
  - it owns the gesture and focus-follows-mouse logic, and the menubar section.
- **Threading:** the model lives on the main actor. Every app gets **its own AX worker thread** with a short messaging timeout (`AXUIElementSetMessagingTimeout`, around 0.25 s), as AeroSpace does. A hung Chrome then delays only Chrome's windows, while keys, swipes and other apps stay responsive. Effects are batched per app, and newer frame requests replace queued ones for the same window.
### 2.4 Three apps from one repo

Added after review. The repo builds three apps, each a thin executable target that wires up a different set of modules:

| App | Modules | CLI | Bundle ID |
| --- | --- | --- | --- |
| `Teacup.app` | TeaKit + TeaWM + TeaUtils | `teacup` | `party.samtee.Teacup` |
| `TeaWM.app` | TeaKit + TeaWM | `tea-wm` | `party.samtee.TeaWM` |
| `TeaUtils.app` | TeaKit + TeaUtils | `tea-utils` | `party.samtee.TeaUtils` |

- **Same command tree:** every CLI accepts the same subcommands (`wm …`, `clip …`, `status`, `config check`). Commands for a module an app doesn't contain fail with a clear message.
- **Shared config:** all three read `~/.config/teacup/config.toml` and ignore sections for modules they don't contain. `[keys] super` is therefore defined once even when the split apps run side by side.
- **`[keybinds]` in the split pair** (step 6c): `TeaUtils.app` runs them, and `TeaWM.app` only while no `TeaUtils.app` runs next to it. They were mac-utils', and `TeaUtils.app` is also used on its own next to another WM, so it always has them; a lone `TeaWM.app` still has them too. TeaWM looks at start, whenever a teacup app launches or quits, and every 5 s in case that wasn't announced; `status` says which app runs them. Only apps of the same kind count: a dev app reads `dev-config.toml` and an installed one `~/.config/teacup/config.toml`. TeaWM defers even while TeaUtils waits for its Accessibility grant, so until then nobody runs them. Before this, both apps registered them. A press should still have run one command, since a session tap that matches a binding swallows the key before the other app's tap sees it, but which app ran it was down to tap order, and both menus listed them. The same swallowing should keep it to one during the few seconds TeaWM takes to notice TeaUtils starting; testing-stage-6c section 5 checks both.
- **Clashes across modules:** each split app checks only its own sections, so neither sees a utility's hotkey on a key the WM binds. `Teacup.app`'s check reads both, and the nix-darwin module runs it too when `split = true`.
- **Separate everything else:** each app has its own control socket and state directory, so `TeaWM.app` and `TeaUtils.app` can run together. Each needs its own Accessibility grant.
- **No double running:** an app refuses to start a module that another running teacup app already provides. For example, `Teacup.app` won't start next to `TeaWM.app`.
- **Nix:** the flake has a package and an install target for each app (`nix run .#install`, `.#install-wm`, `.#install-utils`). The nix-darwin module picks the app from which modules are enabled. Both modules on gives `Teacup.app` by default, and a `split = true` option gives the two separate apps instead.
- **Use without the WM:** `TeaUtils.app` is the drop-in replacement for mac-utils next to AeroSpace, Paneru or anything else.

### 2.5 Private APIs

- **Private APIs** are allowed and kept in one wrapper (`TeaWM/Private/`). They include `_AXUIElementGetWindow` (AX element to `CGWindowID`) and, where they help, a few SkyLight read and notify calls (window lists, ordering, faster window events). There is no code injection and SIP stays on. The window manager must still work, more slowly, if a SkyLight call is missing.
- **MultitouchSupport** (private framework, opened at run time in `TeaKit/Multitouch.swift`) is where swipes are read: raw contact frames from the trackpad with stable finger IDs, as MiddleClick, Jitouch and je-boska's aeroswipe read them. The public route, touches from gesture events through `NSEvent(cgEvent:)`, decoded every gesture with no fingers after the Mac had slept, on any tap or thread, until teacup restarted (step 4). Devices are re-attached 1.5 s after wake and whenever a multitouch device appears. If the framework can't be loaded, teacup falls back to gesture events.

## 3. Layout model

### 3.1 Strip and columns (niri-style)

- Each workspace is an endless horizontal **strip of columns**. A column usually holds one window, but can stack several vertically.
- **Stacked columns:** windows in a column always share its height **equally**. Height presets and tabbed columns are back-burnered (you rarely stack).
- **Width presets:** `super-r` cycles them. The built-in presets are ⅓, ½ and ⅔; your config sets `[1/2]`, as in Paneru.
- **Full width:** `super-f` toggles the column between full width and its previous width.
- **Fill screen:** `super-shift-f` makes the column fill the whole screen within the strip, without touching native fullscreen. With your menu bar and Dock hidden this is visually the same as full width; it exists for setups that have a visible menu bar or Dock.
- **Centre:** `super-m` centres the focused column.
- **Scrolling:** the strip moves only as far as needed to bring the focused column fully into view. A "always centre the focused column" mode is a possible later option.
- **Spacing:** gaps and outer padding default to **0**, and there are no borders. Both are configurable only because zero has to be represented somewhere.
- **Usable area:** taken from `NSScreen.visibleFrame`. With the menu bar and Dock auto-hidden, windows use the full screen height.

### 3.2 Hybrid sizing on open and close (`new_column_width = "auto"`)

- **On open:** a new window becomes a new column immediately right of the focused column, and takes focus.
  - If it's the only window on the workspace, it is full width.
  - If it's the second, both columns become ½.
  - If it's the third or later, the new column is ½ and the others are left alone.
- **On close:** the rule runs in reverse. One window left goes back to full width; two left both become ½; three or more are left alone.
- **Your own widths win:** a width you set yourself (by cycling presets or toggling full width) is never changed by the automatic rule. The rule only touches widths it set.
- **Plain niri behaviour:** `new_column_width = "1/2"` or any other fixed preset turns the rule off.

### 3.3 Off-screen columns

- **Partly visible:** a column that only partly fits stays partly visible at the screen edge, as in niri. Hovering it focuses it where it is, without scrolling (confirmed after the first test day). Clicking it focuses it and scrolls it into view, and so does any command run on it.
- **Fully off-screen:** macOS won't place a window fully off-screen, so these columns sit at the left or right edge with a **1 px sliver** visible (AeroSpace, rift and OmniWM use 1 px; Paneru uses 5). Windows can be pushed down or sideways but never up, because apps keep their title bar below the menu bar.
- **Windows of hidden workspaces** are parked in a bottom corner, AeroSpace-style, with 1 px visible.
- **Hover focus** ignores slivers and parked windows: a sliver would hand the keyboard to a window you can't see.

### 3.4 Windows that won't fit

Some windows refuse the size they're given (minimum sizes, fixed-size panels).
- **Too big for its column:** the window keeps its own size, is left-aligned in the column, and the column takes the window's real width so that neighbours don't overlap it.
- **Fixed-size windows** are floated automatically (see 3.6).

### 3.5 Workspaces

- **Fixed numbered workspaces 1–9,** each with its own strip and its own remembered focused window.
- **Fake workspaces:** everything lives in one macOS Space, and inactive workspaces' windows are parked off-screen. SIP stays on, switching is instant, and behaviour is predictable. The costs: Mission Control looks messy (parked windows show as tiny), and native fullscreen leaves the Space (see 4.4).
  - Rejected: real Spaces, yabai-style. That needs SIP partly disabled and Dock injection, and breaks with macOS updates.
- **Switching** to a workspace restores its last focused window.
- **Sending** a window to a workspace takes you with it by default (`follow = true`), as in your AeroSpace config.
- **Previous workspace:** a key jumps back to the previous workspace (default `super-backtick`).
- **"Displays have separate Spaces"** must be **on**, which is the macOS default (Paneru, OmniWM and glide need it too). tea-wm checks it at startup and warns if it's off.

### 3.6 Floating, sticky and rules

- **Auto-float:** dialogs, sheets, palettes, utility panels and fixed-size windows (no zoom button, or min size equal to max size) float automatically. **Caveat:** these checks will misjudge some apps. AeroSpace misjudged Ghostty, which is why your config forced it to tile, so rules can override them.
- **Toggle:** `super-v` switches the focused window between floating and tiled.
- **Position:** floating windows belong to a workspace and remember their position there. New ones are centred on the screen.
- **Stacking order:** floating windows are kept on top by **raising them when they get focus and after each layout change**. Other apps' window levels can't be changed with SIP on, so a tiled window you click will come in front of a floating one, as on stock macOS.
  - **Exception, found in step 3:** floating windows that belong to the **focused app** aren't raised over its focused window, because raising them stole focus. They sit just below it instead.
- **Sticky windows** appear on every workspace. A built-in rule makes picture-in-picture windows (title matching `Picture.*(in)?.*[Pp]icture`, your Paneru regex) **floating and sticky**. Chrome and Helium's PiP window already floats above everything on its own. Safari's PiP is drawn by macOS and is already on every Space.
- **Rules** (`[[wm.rules]]`) match on app bundle ID, plus an optional title regex and subrole (standard windows only, by default). They can set:
  - `layout = "tile" | "float"`, which covers your Ghostty case;
  - `sticky = true`;
  - `workspace = N` (see 3.7);
  - `native_fullscreen = "placeholder" | "ignore"`.

### 3.7 Home workspaces (`workspace = N` rules)

This builds in the behaviour of your Paneru Lua `home_workspace` / `has_sibling`:

- **Once per window:** a rule applies once, when the window first appears. After that you can move the window to any workspace and it won't be dragged back.
- **Survives restarts:** the set of windows already handled is saved, keyed by window ID plus process ID, so restarting the WM doesn't re-home anything. Window IDs are reused after a reboot, which is why the process ID is included.
- **Same-app exception:** if the app already has a window on the current workspace, the new window stays there. That covers native tabs and apps you deliberately moved.
- **PiP:** sticky windows are never homed.

Your `vars/workspaces.nix` maps straight onto this: 1 Helium, 2 Zed, 3 Ghostty, 4 T3 Code (title regex), 5 Spotify.

## 4. Behaviour

### 4.1 Default key bindings

These are taken from your Paneru bindings, all on `super`, and every one can be remapped in `[wm.bindings]`.

| Key | Action |
| --- | --- |
| `super-h/j/k/l` | Move focus left, down, up or right (down and up move within a stacked column) |
| `super-shift-h/j/k/l` | Swap: move the column left or right, or the window down or up within its column |
| `super-m` | Centre the column |
| `super-r` | Cycle width presets |
| `super-f` | Full width on or off |
| `super-shift-f` | Fill the screen in the strip |
| `super-v` | Floating on or off |
| `super-period` | Pull the next column's window into this column |
| `super-comma` | Pop the window out of its column |
| `super-tab` | Focus the next display |
| `super-shift-tab` | Send the window to the next display |
| `super-backtick` | Previous workspace |
| `super-1…9` | Switch to that workspace |
| `super-shift-1…9` | Send the window to that workspace, and follow it |

Your config changes the workspace keys to `ctrl-1…9` and `ctrl-shift-1…9`.

### 4.2 Trackpad and mouse

- **Gestures:**
  - **Three-finger horizontal swipe:** moves focus **one column per swipe**, using Paneru's natural direction: fingers left focus the column to the **right**. `direction = "reversed"` flips it.
  - **Three-finger vertical swipe:** up goes to the **next** workspace, down to the previous one.
  - **Mouse:** `super` + scroll wheel does the same for a mouse. Its direction follows macOS's Natural scrolling setting and isn't changed by reverse mouse scroll (2.2).
- **Next and previous workspace** (from swipes or keys) **skip empty workspaces and stop at the ends** rather than wrapping. *Settled by default, not explicitly confirmed.* Both are configurable.
- **Recognising a swipe** (found in the first test day): three-finger gesture events have no phase, and once macOS turns the swipe into scrolling, events with no touches arrive between them. The recogniser skips other finger counts rather than ending the swipe on them, and a swipe ends when three-finger events stop for 150 ms. That scrolling also reaches the app under the pointer, so the tap swallows any scroll gesture that begins within 100 ms of a three-finger event, through to the end of its momentum. The gesture events themselves pass through. Touches are read on the main thread with `NSEvent.allTouches()`, leaving out resting fingers, as the spike and AeroSwipe do: read on the tap's own thread, no three-finger touches came through at all. `status` shows the finger counts it saw and the swipes it recognised.
- **Requirement:** macOS's own three-finger swipes must be off. They already are in dendrix (`TrackpadThreeFinger*SwipeGesture = 0`), and tea-wm warns if they're on.
- **Following your fingers** (continuous swipe) is back-burnered: it means moving every window on every frame, and the research found that slow and jittery for Chrome and Electron apps. So is an overlay that previews where a swipe will land.

### 4.3 Focus

- **Focus follows mouse: on.** It waits about 100–150 ms (to be tuned) before focusing what's under the pointer. It focuses partly visible columns without scrolling them (3.3), ignores slivers and parked windows, and ignores pointer movement that tea-wm caused itself when warping the mouse. That last point stops the two options below from triggering each other in a loop.
- **Mouse follows focus: on, lazy.** When you focus a window by keyboard or swipe, the pointer moves to its centre, but only if it isn't already inside that window (AeroSpace's `window-lazy-center`). The same goes for a command that moves the focused window out from under the pointer, such as a swap: otherwise the next nudge of the mouse would hover-focus the neighbour now under it.
- **Focus changed outside tea-wm** (⌘-Tab, a Dock click, `open -a` from a launcher key, a notification click): tea-wm switches to the workspace holding that window and scrolls it into view. *Assumed, not asked.* The exception is the close case below.
- **After closing the focused window, focus stays on the current workspace** (confirmed). It goes to the previously focused window on that workspace if it's still there, otherwise the column to the left, otherwise the one to the right. If the workspace is now empty, nothing is focused and you stay there.
  - **Why the exception matters:** when you close an app's last window, macOS activates some other app on its own, often one whose windows are parked on another workspace. tea-wm treats an app activation that follows a window closing within a short window of time (about 300 ms, to be tuned) as macOS's doing, not yours. It then puts focus back on the current workspace instead of switching away.
  - **⌘Q:** quitting an app activates the next one before macOS reports the quit, so no window has closed yet as far as tea-wm knows. Before following an activation to another workspace, tea-wm checks the current workspace's windows against the window server and treats any that have gone as just closed.
  - **⌘H** has the same race. Hidden windows stay in the window server, so tea-wm also checks whether their app is hidden, and treats them as hidden if so.
  - **Slow quits** (added in step 4): an app can close its window and take a while to exit, and macOS activates the next app only then. So for up to 1.5 s after a close that left the workspace empty, an activation still counts as macOS's if you haven't pressed a key or clicked since, and its window was already open before the close. `quit_activation_window = 0` turns this off. ⌘-Tab, a Dock click or a launcher key all count as input, so they're followed as usual. *Not yet seen live:* the log says when this rule keeps you on a workspace.

### 4.4 Native fullscreen: placeholder column (trial)

The problem this solves: in Paneru and AeroSpace, a window that goes native fullscreen (for example, a video in Helium) moves to its own macOS Space and drops off the WM's workspaces, so the only way back is clicking the app's Dock icon.

- **Placeholder:** when a window enters native fullscreen, its column **stays in the strip as an empty slot**, and tea-wm records the window as focused on that workspace.
- **Leaving it:** keys and swipes work as usual. Focusing another window brings it forward, and macOS slides back to the main Space.
- **Getting back:** switching to that workspace, or moving focus onto the slot, brings the fullscreen window forward, and macOS slides to its Space.
- **Exiting fullscreen** puts the window back in its column at its old width.
- **Visibility:** `teacup wm windows --json` and the menu show the window as fullscreen.
- The slide between Spaces is macOS's own animation. Reduce Motion turns it into a fade.

Option (b), switching native fullscreen off and filling the screen in the strip instead, is **rejected**: browser video fullscreen is built on native fullscreen, and turning it off makes the video shrink back.

**Test results** (spike 3 in [spikes.md](spikes.md)):

- **Helium video fullscreen** keeps the same window and ID.
- **Bringing the window back** with `AXRaise` + `AXMain` + the app's `AXFrontmost` reliably switches to its fullscreen Space. `NSRunningApplication.activate()` was less reliable.
- **Detecting fullscreen:** entering it fires no notification on the window, so teacup **re-reads `AXFullScreen`** whenever the app is activated or deactivated, its focused or main window changes, or the active Space changes.
- **Step 4 additions,** because the Space-change notification may never come (spike 3 never saw it; `status` counts it):
  - a window that is moved or resized without teacup asking has its `AXFullScreen` read again, since entering and leaving fullscreen resize the window;
  - while any window is fullscreen, its app's windows have `AXFullScreen` polled every 2 s, so leaving fullscreen is noticed within 2 s whatever else happens;
  - a window back from fullscreen in the frontmost app is reported as focused, since nothing else may say so.
- **A sync** (startup, wake) that finds a window already fullscreen doesn't focus it, so the saved focus wins. Only if the fullscreen window was the saved focus is its Space brought forward.
- **`native_fullscreen = "ignore"`:** the window leaves the strip, and the strip closes up behind it. teacup then sends no focus, raise or pointer warp, because any of them would slide macOS back off the window's Space.
- **The menu's *Fullscreen* entry** always sends focus to the window, even when teacup still thinks it's focused, so it brings the Space back after you left it some other way.
- **Still to check by hand:** leaving fullscreen, the green button, and switching to an empty workspace while a fullscreen window has focus (teacup takes focus itself, which may leave you on the fullscreen Space).

**Fallback,** only needed if leaving fullscreen can't be detected: keep the window listed as "fullscreen on workspace N", with `teacup wm focus-fullscreen` to bring it forward.

### 4.5 Other macOS window states

- **Minimised and hidden (⌘H) windows** leave the strip and return to their old position when restored.
- **Native tabs:** a tab group is one column. Each tab is a separate window with its own ID, AX lists only the selected tab, and switching tabs fires only `AXMainWindowChanged` with the new tab's ID (spike 4). So:
  - the column keeps a set of IDs;
  - a main window teacup hasn't seen before, with the same frame as a known group's window, counts as that group's tab;
  - teacup re-reads `AXWindows` on each main or focused window change, so a dragged-out tab, which fires no `AXWindowCreated`, gets its own column.
- **Only `AXStandardWindow`s are managed.** Transient helper windows (`AXUnknown` fullscreen transitions, "press Esc" bubbles, `AXHelpTag` tooltips, drag images) are ignored.
- **Sleep and wake, display changes:** tea-wm re-reads the screens and re-applies the layout. It also asks every app for its windows again, in case notifications were missed. Woken to the lock screen, apps listed only some of their windows (the first test lost every window parked on another workspace), so that re-sync waits until the screen is unlocked. And a re-sync never forgets a window the window server still has: only a window that's really gone leaves the layout.
  - **Bursts:** display changes come as several notifications, so it waits 0.25 s for them to stop.
  - **Then:** it re-reads the screens, re-sends every frame and re-syncs every app's windows.
  - **Settling:** macOS moves windows again a moment after waking, so 2 s later it reads the screens and sends every frame once more.
  - **An app whose AX doesn't answer** during the re-sync keeps its windows, rather than having them forgotten.
  - **A different visible frame** (resolution, the Dock shown) keeps the same columns in view, scaled to the new width, and floating windows that would be off it come back onto it. The same display again changes no target.

### 4.6 Multiple monitors (later)

- **i3/Hyprland model:** one global set of workspaces 1–9, each shown on one monitor at a time.
- **Switching** to a workspace on another monitor moves focus there rather than pulling it over.
- **Pinning:** workspaces can optionally be pinned to a monitor.
- **Unplugging** a monitor moves its workspaces to the remaining one; plugging it back in returns them.
- **Priority:** you mostly work on one monitor, so this comes after the single-monitor WM is in daily use.

### 4.7 Animation

There is **no animation in the first version**: windows jump straight to their target frames, as in AeroSpace. The core already produces target frames, so animated scrolling can be added later as an option, off by default. Paneru ships with animation off for the same reasons.

### 4.8 Chrome and Electron slowness

Before writing a frame, the AX layer switches off `AXEnhancedUserInterface` on the target app if it's on, then restores it after a short delay (Paneru uses 250 ms). Every serious WM does this. It also writes **size, then position, then size again**, because AeroSpace found the order matters.

### 4.9 Startup, quit and crash

- **On startup:** restore the saved layout (`$XDG_STATE_HOME/teacup/wm-layout.json`) for windows that still match (window ID plus process ID). Any other window goes through the rules, or joins the current workspace.
- **On quit,** including turning the WM module off: every parked and off-screen window is moved back on screen.
- **Rescued windows keep their tiled size.** Only their position is changed so they're fully on screen; teacup doesn't remember or restore each window's size from before it managed it.
- **After a crash:** launchd restarts the app and it takes the windows back. `teacup wm rescue` brings every window on screen by hand.

### 4.10 Warnings

These conditions are reported in `teacup status`, in the WM's menu section, and **as a one-off notification at startup**, because your menu bar is hidden. They're checked at startup, on wake, after a config reload, when the menu's switch is used, and every 5 s, and each clears when the next check finds it fixed:

- Accessibility not granted;
- "Displays have separate Spaces" off;
- macOS edge-drag tiling on (`EnableTilingByEdgeDrag`). Already switched off in dendrix;
- three-finger system swipes on;
- another WM running (Paneru, AeroSpace, yabai, Amethyst, Rectangle's snapping). Rectangle isn't checked yet: it's a snapping tool, and its own setting decides whether it fights.
  - While another WM runs, teacup's stays off. The check every 5 s starts it again within 5 s of the other one quitting.

## 5. Config and CLI

### 5.1 Config sketch

```toml
[keys]
super = "ctrl-cmd"

[keybinds]                     # TeaKit: shell commands
super-enter = "open -a Ghostty"

[wm]
enabled = true
new_column_width = "auto"      # or "1/2", "1/3", ...
width_presets = ["1/2"]
gaps = 0
focus_follows_mouse = true
mouse_follows_focus = "lazy"   # "off" | "lazy" | "always"
follow_moved_window = true

[wm.swipe]
fingers = 3
direction = "natural"          # or "reversed"
skip_empty = true
wrap = false

[wm.bindings]
super-h = "focus left"
ctrl-1 = "workspace 1"
ctrl-shift-1 = "move-to-workspace 1"

[[wm.rules]]
bundle = "com.mitchellh.ghostty"
layout = "tile"
workspace = 3

[clipboard]                    # TeaUtils
hotkey = "ctrl-shift-v"        # mac-utils' [hotkeys] clipboard; "" for none
search_mode = "fuzzy"

[caps_lock]
enabled = true
tap = "escape"
hold = "super"

[scroll]
reverse_mouse = true

[cleaner]
timeout = 60
exit_hold = 2
hotkey = ""                    # mac-utils' [hotkeys] cleaner

[colour]
format = "hex"
hotkey = "ctrl-cmd-p"          # mac-utils' [hotkeys] colour; super-p with super = ctrl-cmd

[suspend]
prevent_display_sleep = true
hotkey = ""                    # mac-utils' [hotkeys] suspend
```

The nix-darwin module (`services.teacup`) gives every key a typed option with the app's default, checks the generated file at build time with `teacup config check`, and runs the signed install on activation, as mac-utils does.

### 5.2 CLI

- **Actions:** every WM action is a CLI command, for example `teacup wm focus left`, `teacup wm workspace 3`, `teacup wm move-to-workspace 4`, `teacup wm toggle-float` and `teacup wm rescue`. Key bindings call the same command parser.
- **Queries print JSON:** `teacup wm windows --json`, `teacup wm workspaces --json`, `teacup wm state --json` (full model dump, for debugging).
- **General:** `teacup status`, `teacup config check`, `teacup quit`, and the utilities' subcommands (`teacup clip …`, `teacup colour …`, `teacup suspend …`).
- **Event stream** (`teacup wm subscribe`) for status bars is back-burnered, since you don't use one.

## 6. Development and testing

- **`TeaWMCore` unit tests** use `swift test` and run in the nix build (`doCheck`). They cover:
  - hybrid sizing on open and close;
  - user-set widths surviving the automatic rule;
  - scrolling;
  - stacking into and out of columns, and swapping;
  - home-workspace rules and the same-app exception;
  - sticky windows;
  - skip-empty, no-wrap navigation;
  - focus after close;
  - placeholder columns;
  - saving and restoring the layout.
- **Signed dev run (`nix run .#dev`):** a WM can do nothing without Accessibility, and an unsigned store build re-prompts on every rebuild (mac-utils' `.#test` README says exactly this). So the dev target:
  - signs the build with the same Apple Development identity;
  - installs it at a **fixed dev path** (`~/Applications/Teacup Dev.app`, bundle ID `party.samtee.Teacup.dev`), so its grant is separate from the installed copy's and survives rebuilds;
  - runs it against an in-repo `dev-config.toml`;
  - keeps its socket and state in the gitignored `.cache/`;
  - **refuses to start** if Paneru, AeroSpace or another teacup app with the WM enabled is running.
  - takes `.#dev`, `.#dev-wm` or `.#dev-utils` to pick which of the three apps to build (`Teacup Dev.app`, `TeaWM Dev.app`, `TeaUtils Dev.app`).
- **Hand-testing checklist:** `docs/testing.md` lists what to check by hand after changes to the macOS layer. It covers Helium, Zed, Ghostty, T3 Code (Electron), Spotify, Finder, System Settings, and PiP and video fullscreen in Helium.

## 7. Running alongside mac-utils during migration

Until the utilities are rebuilt (roadmap step 6), **`TeaWM.app`** runs **next to mac-utils**:

- **Caps Lock:** mac-utils' HID tap makes held Caps Lock send ⌃⌘ and re-posts the events. teacup's session tap must see ⌃⌘+key. This is verified in step 1 because it changes the input design if it fails.
- **Launcher keys:** `super-enter/e/b/t/z` stay in mac-utils until step 6, and teacup's `[keybinds]` stays empty in your config, so nothing fires twice. They move over together with the utilities ([dendrix.md](dendrix.md)). A teacup binding on the same keys as a mac-utils Carbon hotkey would take them over, since the session tap swallows them first, so `dev-config.toml` keeps them commented out while TeaWM Dev runs next to mac-utils.
- **Switching over:** once `TeaUtils.app` matches mac-utils, you can either keep the split pair (`TeaWM.app` + `TeaUtils.app`) or move to the combined `Teacup.app`. The config is the same file either way.
- **Hotkeys:** teacup's WM bindings (`super-h`, `ctrl-1` and so on) don't overlap with mac-utils' (`ctrl-shift-v`, launchers).

**The utilities never run next to mac-utils** (added in step 6). The two would fight over the same things: both map Caps Lock to F18 with the identical `UserKeyMapping` entry, so the HID property can't say whose it is, both reverse the wheel, which cancels out, and both would record every copy and want `ctrl-shift-v`. So `TeaUtils` refuses to start any utility while a `MacUtils` process runs, as the WM does next to Paneru (4.10):

- **Checked** at start, when an app launches or quits (mac-utils is an app, so NSWorkspace announces it), and every 5 s; the utilities start within 5 s of mac-utils quitting.
- **Reported** in `status`, the menu and a one-off notification.
- **The clipboard history is off too:** no polling, no hotkey (it's unbound, so `ctrl-shift-v` reaches mac-utils' own), and its database closed, so nothing is read or written. When mac-utils quits, whatever is on the clipboard then isn't recorded; only later copies are.
- **The Caps Lock mapping is left alone** while the guard holds: nothing writes it at start, at quit or from the record a crash left. If mac-utils starts while teacup's Caps Lock is on, teacup stops its tap and forgets the mapping *without* removing it: mac-utils has already taken over the same entry (its add saw nothing to change), and removing it would break mac-utils' Caps Lock. mac-utils then removes it when it quits.
- **Not guarded:** the window manager, which has lived next to mac-utils since step 3.

**Clipboard history** (step 6, second batch) is mac-utils' with three changes:

- **Its hotkey is a TeaKit key binding** (`[clipboard] hotkey`), matched in the session tap like any other, not a Carbon hotkey (2.2). It's declared when the config is read, so `config check` reports a clash with `[keybinds]` or the WM's keys, and it's registered only while the history runs. mac-utils' `[hotkeys]` section has no counterpart: each module keeps its keys in its own section, as the WM does with `[wm.bindings]`, so the others are `[colour] hotkey`, `[suspend] hotkey` and `[cleaner] hotkey` (step 6c).
- **Its database is teacup's own**, `$XDG_DATA_HOME/teacup/clipboard/history.sqlite` (the dev run's is in the checkout's `.cache/teacup/`), with mac-utils' schema, WAL and `secure_delete`, owner-only. One for all three apps, like the config: only one app at a time may run the utilities (2.4), and a switch from `TeaUtils.app` to `Teacup.app` keeps the history. SQLite is the one macOS ships, loaded at run time, because the nix SDK has no `sqlite3.h` for `import SQLite3`.
- **mac-utils' history comes over only when you ask:** `clip import-mac-utils` copies its database, `-wal` and `-shm` into a private temporary directory and reads the copy, so nothing touches mac-utils' files (even a read-only connection to a WAL database writes its `-shm`). It refuses while mac-utils runs, skips items already here (by mac-utils' own content hash, which teacup keeps), keeps dates, copy counts and pins, and then prunes to `history_size` as after any copy.

**The colour picker and sleep suspend** (step 6, last batch) are mac-utils' too:

- **The colour picker** (`colour …`, the menu, `[colour] hotkey`, default `ctrl-cmd-p`, mac-utils' own: `super-p` with your `super`, and on no key the WM binds by default whatever `super` is) needs **Screen Recording**. Like Accessibility, it's never asked for: mac-utils called `CGRequestScreenCaptureAccess`, teacup only checks `CGPreflightScreenCaptureAccess` and keeps every ScreenCaptureKit call behind it, since those can prompt too. `status` always says whether it's granted, the menu offers *Grant Screen Recording…* (it only opens System Settings), and a pick without it says how to grant it and raises a warning until it's granted. macOS may want the app restarted after the grant.
- **Sleep suspend** (`suspend …`, the menu's switch, `[suspend] hotkey`, none by default) is an IOKit power assertion, `PreventUserIdleDisplaySleep` (or `…SystemSleep` with `prevent_display_sleep = false`), named `teacup: sleep suspended`. It's off at every start, as in mac-utils. teacup never runs `pmset`.
- **Next to mac-utils** both are off with the rest: the hotkeys are unbound, so mac-utils' ⌃⌘P reaches it, an open picker closes, and the assertion is let go until mac-utils quits.

**The switch-over** (step 6, last batch) is yours to apply in dendrix: drop `services.mac-utils` (and Paneru), turn on `services.teacup` with both modules, and move the launcher keys into `[keybinds]`. [dendrix.md](dendrix.md) has the module, the steps and the way back. Until then, testing the utilities means stopping mac-utils first ([testing-stage-6.md](testing-stage-6.md)). `remapCapsLockToEscape` in dendrix can stay: teacup puts its Caps Lock → Escape back when its own mapping comes off, and re-applies F18 within 15 s if an activation overwrites it.

## 8. Back burner

Swipe preview overlay (mini-map) · workspace overlay when switching by key · animations · swipes that follow your fingers · `teacup wm subscribe` event stream · tabbed columns and height presets · overview mode · always-centre focused column · live screenshot previews.

## 9. Assumed, not explicitly asked

These were filled in with defaults during writing. Object to any of them:

1. **External focus changes** (⌘-Tab, Dock, `open -a`) switch workspace and scroll to the window (4.3).
2. **Focus after close** stays on the current workspace (*confirmed*). The order within it (previously focused, then left, then right) and the ~300 ms rule for telling macOS's activations from yours are assumed (4.3).
3. **Previous-workspace key** defaults to `super-backtick` (4.1).
4. **Skip-empty and no-wrap** for next and previous workspace, settled by silence (4.2).
5. **Windows larger than their column** keep their size and widen the column (3.4).
6. **Floating windows stay on top only by being raised**, not by window level, and not over the focused app's own focused window (3.6).
7. **Hover-focus delay** is about 100–150 ms, tuned by hand.
8. **New floating windows** open centred.
