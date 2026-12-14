# teacup: step 1 spikes

The five checks from [roadmap.md](roadmap.md) step 1, to be answered before any real code depends on them. The programs are in `spikes/`, a separate Swift package that the apps never build against. Delete it, along with the `spikes` entries in `flake.nix`, once every result below is filled in.

## Running them

```sh
nix run .#spikes -- help
nix run .#spikes -- <test> [args]
```

`nix develop -c swift run --package-path spikes spike <test> …` also works.

- **Accessibility:** every test needs it. The spikes run unsigned from a terminal, and macOS charges a process started from a shell to the terminal app, so it's **the terminal's grant that counts** (Ghostty, say), not the spike's. Grant it under System Settings › Privacy & Security › Accessibility and restart the terminal. Remove the grant afterwards if you don't want the terminal to keep it. Each test prints `accessibility: trusted` or `NOT trusted` first.
- **Paneru:** stop it for tests 2 and 3, or it will move the windows back: `launchctl bootout gui/$(id -u)/com.github.karinushka.paneru`. Start it again with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.github.karinushka.paneru.plist`.
- **Output:** every line starts with seconds since the spike started.
- **Apps:** `APP` is a name (`Finder`, `Helium`), a bundle ID or a pid.

## 1. Caps Lock and modifiers

**Question:** with mac-utils' Caps Lock hold running, does a session-level `CGEventTap` see ⌃⌘+key? Can that tap replace `RegisterEventHotKey` entirely?

**Before:** mac-utils is running with `caps_lock.enabled = true` and a hold that includes ⌃⌘.

**Command:**

```sh
nix run .#spikes -- taps
nix run .#spikes -- taps --swallow
```

**By hand:**

1. Without `--swallow`, press ⌃⌘H on the real modifier keys. This is the baseline.
2. Hold Caps Lock and press H. Then do it again quickly, pressing H within the 200 ms tap timeout.
3. Tap Caps Lock on its own. It should show up as Escape (keycode 53), with no ⌃⌘.
4. Focus a password field (a browser login, or Terminal with Secure Keyboard Entry on), then hold Caps Lock and press H.
5. With `--swallow`, hold Caps Lock and press H in a text editor. Then press a mac-utils launcher key, such as ⌃⌘↩.

**What answers it:**

- **Step 2 matches step 1:** a `keyDown keycode=4` line marked `⌃⌘ CHORD` means the session tap sees mac-utils' modifiers, so design 7 holds.
  - Note `source-pid`: it shows whether mac-utils re-posts the event or rewrites it in place.
- **Fast chords:** if the first press in step 2 arrives without ⌃⌘, the tap-hold timing matters for the WM.
- **Step 4:** no lines means secure input hides keys from the tap. Only `RegisterEventHotKey` would still get them, so decide whether that matters for WM keys.
- **Step 5:**
  - If the editor doesn't get the key, a tap can consume bindings, so no hotkey API is needed.
  - Whether mac-utils' Carbon hotkey still fires tells us whether Carbon hotkeys are matched before or after a session tap. That matters while both run side by side.

**Result:**

Run on 2026-12-13 with mac-utils' Caps Lock hold sending ⌃⌘.

- **Steps 1–3:** reported as matching expectations. The session tap sees ⌃⌘+key from Caps Lock's hold just as it does from the real modifier keys, and a Caps Lock tap arrives as Escape. **Design 7 holds:** `TeaWM.app` can sit alongside mac-utils.
- **Step 5:** with `--swallow`, the mac-utils launcher (⌃⌘↩) **did not fire**. So a session tap that swallows an event stops it before Carbon hotkeys are matched. A tap can consume bindings, and no hotkey API is needed.
  - **Consequence for TeaKit:** the input tap must pass through every event that isn't one of teacup's own bindings. Otherwise it silently breaks other apps' hotkeys, including mac-utils' during the migration.
- **Step 4 (secure input):** no separate result recorded. To confirm later: whether WM keys still work while a password field has focus.

## 2. Parking

**Question:** how far off-screen can a window go via AX before macOS moves it back? Check the left and right edges and the bottom corners.

**Before:**

- One display.
- "Displays have separate Spaces" on.
- Menu bar and Dock auto-hidden.
- Paneru stopped.
- A normal window open in the test app.

**Command:** this **moves a real window**, then puts it back.

```sh
nix run .#spikes -- park Finder
nix run .#spikes -- park Ghostty
nix run .#spikes -- park Helium
nix run .#spikes -- park Finder -1500,200 3000,200   # your own X,Y positions
```

- **Positions:** given in AX coordinates, with the origin at the top left of the primary display and y running down.
- **Presets:** with no positions, the program tries a 1 px sliver at the left and right edges, the bottom-left and bottom-right corners, then fully beyond the left, right and bottom edges, and above the top.
- **Options:** `--settle 0.5` waits longer before reading back; `--no-restore` leaves the window where it last went.

**By hand:**

1. Watch the window during each move.
2. Repeat with an app that has a large minimum size, such as System Settings.

**What answers it:**

- **Each line** shows `asked`, `got`, and how much of the window is still on the primary display (`visible-on-primary`).
- **`CORRECTED BY macOS`** marks a line where the window didn't end up where asked.
- **The answer** is the smallest visible sliver macOS allows at each edge and corner, and whether "below the bottom" and "above the top" are refused. That sets the parking offsets in design 3.3.

**Result:**

Run on 2026-12-13 on the built-in display: 1680×1050 points, menu bar and Dock hidden, so the visible frame is the full screen.

| Test | Finder (840 wide) | Ghostty (1680 wide) | Helium (1680 wide) |
| --- | --- | --- | --- |
| 1 px sliver, left or right | exact, 1 px visible | exact | exact |
| Bottom-left or bottom-right corner | moved up, leaving **1×52** visible | **1×32** | **1×34** |
| Fully beyond left or right | moved back, leaving **40 px** visible | 40 px | 40 px |
| Below the bottom | moved up, leaving 52 px visible | 32 px | 34 px |
| Above the top | moved down to y=0 | y=0 | y=0 |

Your own positions (Finder, -1500,200 and 3000,200) were also pulled back to 40 px visible.

**Conclusions:**

- **Horizontally,** macOS accepts any position that leaves at least 1 px on screen. A request that would put the window fully off-screen isn't refused: it's **moved back so 40 px show**. So teacup must always ask for exactly 1 px (`x = -width + 1` or `x = screenWidth - 1`), never further.
- **Vertically,** a window can't go lower than its **title-bar height** above the bottom edge: 52 px for Finder, 32–34 px for Ghostty and Helium. The value differs per app, so parking must read back the real position and not assume one.
- **Corner parking** therefore leaves a 1 px wide by title-bar-high sliver. **Side parking** leaves a 1 px wide, full-height sliver. Both are fine.
  - **Decision:** windows of hidden workspaces park in the **bottom-right corner**, AeroSpace-style. Strip columns that scroll fully out of view sit at the **left or right edge** with 1 px showing. This matches design 3.3.
- **Above the top** is clamped to y=0, so parking upwards is impossible, as expected.
- **Not tested yet:** an app with a large minimum size (System Settings), and multiple displays (roadmap step 5).

## 3. Fullscreen placeholder

**Question:** from the main Space, does `AXRaise` plus app activation switch to a native-fullscreen window's Space? Does this work for the green button and for **Helium video fullscreen**? Does the `CGWindowID` stay the same when entering and leaving fullscreen, and which notifications fire?

**Before:** Paneru stopped. A terminal on the main Space, and Helium with one window.

**Command:**

```sh
nix run .#spikes -- fullscreen watch Helium
```

While it runs, type commands into it: `list`, `raise ID`, `raise ID ax`, `raise ID nsapp`, `quit`.

- **`ax`:** `AXRaise`, then `AXMain`, then the app's `AXFrontmost`.
- **`nsapp`:** `AXRaise`, then `NSRunningApplication.activate()`.
- **Default:** both.

`fullscreen raise Helium ID --delay 5` does the same as a one-off: it raises after 5 s, which leaves time to switch Space first.

**By hand:**

1. Note the window's `id`.
2. Click the green button. Watch for `AXWindowResized`, `AXFullScreen=yes`, `ACTIVE SPACE CHANGED`, and whether the `id` is the same.
3. Go back to the main Space (⌃←, or Mission Control), then type `list`.
   - Is the fullscreen window still listed?
   - Is it `onscreen=no`?
4. Type `raise ID ax`. Does macOS slide to the fullscreen Space? Go back, then try `raise ID nsapp`.
5. Leave fullscreen. Watch the notifications and the `id`.
6. Repeat steps 2 to 5 with **video fullscreen**: play a YouTube video in Helium and press `f`.
   - Does a new window appear (`AXWindowCreated` with a new `id`)?
   - Or does the same window go fullscreen?
   - Which `id` does `raise` need?

**What answers it** (design 4.4's three conditions):

1. **Raising:** a `raise` that reliably slides to the fullscreen Space. Record which method works: `ax`, `nsapp` or both.
2. **Video fullscreen:** the same raise working for video fullscreen, plus what happens to the window ID.
3. **Noticing:** entering and leaving fullscreen both produce a notification teacup can act on. Record which ones, and whether `AXFullScreen` can be read at that moment.

**If 1 or 2 fails**, design 4.4 falls back to the "fullscreen entry" design.

**Result:**

Run on 2026-12-13 with Helium video fullscreen (YouTube, `f`), starting from the window `id=11487`. A first attempt failed only because `raise` was typed with the word `ID` instead of the number.

- **Same window, same ID.** Video fullscreen made **the existing window** fullscreen: `id=11487` stayed, `AXFullScreen=yes`, `onscreen=no` from the main Space. No new standard window appeared. **The placeholder design (4.4) works** for your actual case.
- **Raising works with `ax`.** `AXRaise`, then `AXMain=true`, then the app's `AXFrontmost=true` brought the window back on screen both times (`onscreen=yes` within about 0.3 s, with Helium frontmost), so macOS switched to the fullscreen Space.
  - `nsapp` (`AXRaise` + `NSRunningApplication.activate()`) worked once in two attempts. The first time the window was still `onscreen=no` a second later.
  - **Decision:** teacup uses the `ax` method.
- **Entering fullscreen gives no clear signal on the window itself.** There was no `AXWindowResized` and no fullscreen notification for `11487`, because the window was already screen-sized. What did appear:
  - throwaway helper windows: `AXUnknown` subrole, a full-screen transition window, the small "press Esc" bubble at the top, and `AXHelpTag` tooltips. All were created and destroyed within about a second;
  - app activation and deactivation.
- **Decision:** teacup re-reads `AXFullScreen` for an app's windows whenever that app is activated or deactivated, its focused or main window changes, or the active Space changes. It never adopts windows whose subrole isn't `AXStandardWindow`, which also keeps the throwaway windows out of the layout.
- **Space-change notifications:** `ACTIVE SPACE CHANGED` never printed. That's probably because the spike is a plain command-line process, not an `NSApplication`, and NSWorkspace notifications need one. To be checked in the real app.
- **Not yet observed:** **leaving** fullscreen (the window was still `fullscreen=yes` at the last `list`), and the **green button**. Both get checked when placeholder columns are built (roadmap step 4). The polling above should catch leaving fullscreen either way.

## 4. Native tabs

**Question:** what does AX report for a Finder window with several tabs?

**Command:** read-only.

```sh
nix run .#spikes -- tabs Finder
nix run .#spikes -- tabs Ghostty
```

**By hand:**

1. Open one Finder window with three tabs and run the command.
2. Switch to another tab and run it again.
3. Drag a tab out into its own window and run it again.

**What answers it:**

- **AX window count:** how many AX windows the tabbed window shows as. One means the whole group behaves as one window.
- **Window IDs:** whether the `id` changes when you switch tabs.
- **Window server:** whether background tabs appear in the window server list. They would show as extra `layer=0` windows that are `onscreen=false`.
- **Tab group:** whether a tab group with tab titles is reported.

These decide how design 4.5 counts a tab group as one window.

**Result:**

**Partial** (2026-12-13): step 1 only, Finder with three tabs.

- **AX** reports **one** window (`id=11506`) containing an `AXTabGroup` of three `AXRadioButton` tabs, with the selected one marked. The tab buttons don't give their own window IDs: all three report the containing window's ID.
- **Window server:** **each tab is its own window**. Three `layer=0` windows share the same frame: `11506` is on screen, and `11505` and `11484` are off screen.
- **The ID changes:** the same Finder window was `id=11484` during test 2, before the extra tabs were added, and is `11506` now. The AX window's `CGWindowID` is the ID of the **currently selected tab**, so it changes when tabs are added or switched.
- **Consequence for design 4.5:** teacup can't identify a tab group's column by `CGWindowID` alone. When a new window appears for the same app with the same frame and an `AXTabGroup`, it must count as the same column, not a new window. That still needs confirming with steps 2–3 and the notifications seen while switching tabs.
- **Ghostty** had a single window with no tab group.

**Steps 2–3** (2026-12-13), watching Finder while switching tabs and then dragging a tab out:

- **Switching tabs** fires only `AXMainWindowChanged`, with the **ID of the tab's own window**: `11505`, `11484`, `11506` in turn. Nothing is created or destroyed. AX lists only the selected tab's window, so a background tab's ID first appears when it's switched to.
- **Dragging a tab out** creates only a throwaway drag-image window (`AXUnknown`, destroyed straight away). The tab that becomes a standalone window (`11505`) **fires no `AXWindowCreated`**. It just turns up in `AXWindows` next to the remaining group (`11506`, now with 2 tabs), and gets focus.
- **Decisions for design 4.5:**
  - A column holding a tab group keeps a **set of window IDs**.
  - When a main or focused window that teacup hasn't seen before has the same frame as a known tab group's window, it's that group's tab. The column's current ID is updated, and the window doesn't get a column of its own.
  - teacup **re-reads `AXWindows`** on every main or focused window change, so a dragged-out tab is found even without `AXWindowCreated`. Then it's split off into its own column.
  - Only `AXStandardWindow`s are managed.
- **Not checked:** what IDs the tabs keep after a tab group is closed. It doesn't matter for the design.

## 5. Gestures

**Question:** can teacup read three-finger swipe deltas and phases from the event tap, given dendrix's current trackpad settings?

**Before:**

- **Check the system swipes are off.** Each of these should print 0:

  ```sh
  defaults read com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture
  defaults read com.apple.AppleMultitouchTrackpad TrackpadThreeFingerVertSwipeGesture
  defaults read com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerHorizSwipeGesture
  defaults read com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerVertSwipeGesture
  ```

**Command:**

```sh
nix run .#spikes -- gestures --fingers 3 --no-scroll
nix run .#spikes -- gestures
```

**By hand:**

1. Swipe left, right, up and down with three fingers, slowly and then quickly.
2. Without `--fingers`, also do two-finger scrolls and a mouse wheel scroll for comparison.

**What answers it:**

- **Gesture events:** whether three-finger swipes arrive as `gesture` events with `fingers=3`, and with `began`/`changed`/`ended` phases.
- **Direction:** whether the sign of `avg-finger-delta` gives the swipe direction. Swiping left should give a negative x.
- **Other events:** whether `swipe` events, or phased `scroll` events, appear as well.
- **Design 4.2:** what this means for its one-column-per-swipe rule.

This program hasn't been tried on a trackpad. The gesture event types aren't documented for event taps, and the touches come from `NSEvent(cgEvent:)`. If nothing at all appears, that's a result too.

**Result:**

Run on 2026-12-13 with the system three-finger swipes off.

- **Three-finger swipes arrive** as `gesture` events with `fingers=3` and raw touch positions. They have **no phase** (`phase=-`), so teacup has to work out when a swipe starts and ends from the touches themselves: the finger count changes or the touch list empties.
- **Direction from the deltas:**
  - **Swipe left:** `avg-finger-delta` x is negative (about -0.015 to -0.09 per event).
  - **Swipe right:** x is positive.
  - **Swipe up:** y is positive. Trackpad coordinates have their origin at the bottom left.
  - **Swipe down:** y is negative.
  - A clear swipe builds up 0.15–0.3 of the trackpad's width or height in under 150 ms, so a threshold of about 0.1–0.15 should separate swipes from finger jitter.
- **Two-finger scrolling** shows up as `scroll` events with `began`/`changed`/`ended` and momentum phases, alongside `gesture fingers=0` events, so it's easy to tell apart from three-finger swipes.
- **Modifier + scroll:** some scroll events carried `mods=⌃`, so modifier flags arrive on scroll events and `super` + scroll is feasible.
- **Not tested:** a mouse wheel (no events with `precise=false`). Also not checked: whether a three-finger swipe *also* reaches the app under the pointer as scrolling (Paneru swallows it for that reason). That gets checked in step 3, when swipes are wired up.

**Step 3 findings** (2026-12-13, the first test day with swipes wired up):

- **Swipes do scroll the page.** A three-finger swipe also sends ordinary phased scroll events, and they reached the app under the pointer. The tap now swallows any scroll gesture that begins within 100 ms of a three-finger event, through to the end of its momentum (`SwipeScrollFilter`).
- **Other finger counts interleave.** Once macOS turns the swipe into scrolling, gesture events with no touches arrive between the three-finger ones. A recogniser that reset on them never finished a swipe, so it skips other finger counts instead, and a swipe ends when three-finger events stop for 150 ms.
- **Where the touches are read matters.** `NSEvent(cgEvent:)` on the tap's own background thread gave no three-finger touches at all. On the main thread, as this spike and AeroSwipe do, `allTouches()` minus resting and ended touches works.
