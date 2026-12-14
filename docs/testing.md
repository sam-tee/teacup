# teacup: hand-testing the window manager

What to check by hand after changes to the macOS layer (`Sources/TeaWM`), as [design.md](design.md) 6 asks. The pure core has unit tests; this covers what only real apps, a real trackpad and real hands can show.

## Setup

1. Stop any other window manager. teacup refuses to start its WM next to Paneru, AeroSpace, yabai or Amethyst, and says so in `status`:

   ```sh
   launchctl bootout gui/$(id -u)/com.github.karinushka.paneru
   pgrep -il -x 'paneru|aerospace|yabai|amethyst'   # prints nothing
   ```

2. Run the dev build from the repo root. It uses `dev-config.toml`, which has your real settings: `super` is ⌃⌘, presets `["1/2"]`, ctrl-1…9 and the five home rules.

   ```sh
   nix run .#dev-wm
   ```

3. In a second terminal, set up the CLI and the log:

   ```sh
   alias tw='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaWM Dev.app"/Contents/MacOS/TeaWM'
   tw status
   /usr/bin/log stream --level info --predicate 'subsystem == "party.samtee.TeaWM.dev"'
   ```

4. `tw status` should say `accessibility: yes` and `wm: running`, with no `warning:` lines. If "TeaWM Dev" isn't listed under System Settings › Privacy & Security › Accessibility, add it and switch it on. The WM starts within 3 s, with no restart.

**Throughout:** `tw wm windows` shows what teacup thinks. A window it should manage but doesn't list is a bug. So is a listed window whose real position differs from its target for more than a moment. `tw wm windows --json` has the target frames.

**If anything goes wrong:** `tw wm rescue` brings every window on screen and leaves the WM running. Quitting (Ctrl-C in the dev terminal, `tw quit` or the menu) does the same and stops it.

## 1. Start-up and tiling

| Step | Expected |
| --- | --- |
| Start with Helium, Zed, Ghostty, T3 Code and Spotify open, one window each. | Each goes to its home workspace: Helium 1, Zed 2, Ghostty 3, T3 Code 4, Spotify 5. Windows of other apps join the current workspace. `tw wm workspaces` shows them. |
| Look at the current workspace. | One window: full width. Two: ½ each. Three or more: ½ each, and the third is a 1 pt sliver at the right edge. |
| `tw wm windows` | Every one of those apps' windows is listed `tiled`. Helium and Zed **must not** show `floating`: that would mean the resizable check misjudged them. |
| Look at the bottom-right corner. | Windows of other workspaces are parked there, with 1 pt showing. They're pushed up by their title-bar height, which is expected. |
| `tw status` | `wm: running: N windows in M apps` and `workspaces: [1] 2 3 4 5`. The menubar icon shows `1`. |

## 2. Keys

Use `super` = ⌃⌘. Hold Caps Lock with mac-utils running, too: it should behave the same.

| Step | Expected |
| --- | --- |
| `super-h` / `super-l` | Focus moves one column left or right. The strip scrolls just enough to show the focused column. It stops at the ends. |
| `super-shift-h` / `super-shift-l` | The column moves. |
| Two windows in one column (`super-period` on the left one), then `super-j` / `super-k` | Focus moves within the stack. `super-comma` pops the window back out. |
| `super-r` | Cycles the width (only ½ with your presets, so nothing changes when already ½). |
| `super-f`, then again | Full width, then back to ½. |
| `super-shift-f` | Fill screen. With the menu bar and Dock hidden it looks the same as full width. |
| `super-m` | The focused column is centred. |
| `super-v` on a tiled window, then again | It floats, centred at its first-seen size, above the strip. Then it tiles again, right of the active column. |
| `ctrl-2`, `ctrl-1`, `super-backtick` | Switches to 2, back to 1, then back to 2. The menubar number follows. |
| `ctrl-shift-3` | The focused window moves to workspace 3 and you follow it. |
| Hold `super-l` | Focus keeps moving right while held (focus and swap repeat; nothing else does). |
| Any key that isn't a teacup binding, such as ⌃⌘↩ for mac-utils' launcher | Still reaches its owner. `tw status` counts only teacup's keys as swallowed. |
| A password field focused, then `super-l` | Record whether it works. Secure input may hide keys from the tap (spike 1, step 4). |

## 3. Trackpad and mouse

Needs your hands. The system three-finger swipes must be off: `tw status` warns if they aren't.

| Step | Expected |
| --- | --- |
| Three fingers left | Focus moves one column **right** (Paneru's natural direction). One column per swipe, however long the swipe. |
| Three fingers right | Focus moves one column left. |
| Three fingers up / down | Next / previous workspace, skipping empty ones and stopping at 1 and 9. |
| `[wm.swipe] direction = "reversed"` in `dev-config.toml`, save, swipe left | Focus moves left. Up and down are unchanged. Set it back. |
| If swipes do nothing | `tw status`: the `gestures` line counts gesture events by finger count, and `wm: swipes` counts those recognised. No 3-finger events means the touches aren't being read; 3-finger events but no swipes means the recogniser never fires. |
| Swipe over a scrollable window (a long page in Helium, Zed's editor) | **The page must not scroll**, not even with momentum after the fingers lift. Three-finger swipes also send ordinary scroll events, and the tap swallows those that begin within 100 ms of a three-finger event. |
| Two-finger scroll straight after a swipe | Scrolls the page as normal. |
| Two-finger scroll anywhere, with no modifier | Scrolls normally. teacup doesn't take it. |
| ⌃⌘ + two-finger scroll sideways | One column per gesture, the same sense as swipes. The page doesn't scroll. |
| ⌃⌘ + two-finger scroll up / down | Next / previous workspace, once per gesture. The momentum after you lift your fingers doesn't step again. |
| ⌃⌘ + a mouse wheel, if you have one | One step per notch. |

## 4. Focus follows mouse and mouse follows focus

| Step | Expected |
| --- | --- |
| Rest the pointer on an unfocused, fully visible window. | It takes focus after about 0.12 s. Just passing over it doesn't. |
| Rest the pointer on a partly visible column. | It takes focus where it is: the strip doesn't move, and the pointer doesn't jump. |
| Rest the pointer on the 1 pt sliver. | Nothing. Hover ignores slivers. |
| Click a partly visible column, focused by hover or not. | It takes focus and scrolls fully into view. The pointer doesn't jump. |
| `super-shift-h` / `super-shift-l` with the pointer over the focused window. | Focus stays on the moved window, and the pointer follows it to its new place. Moving the mouse afterwards doesn't focus the neighbour. |
| `super-l` with the pointer elsewhere | The pointer jumps to the centre of the newly focused window (lazy warp). |
| `super-l` then `super-h` with the pointer already inside the target | The pointer stays put. |
| After a warp, keep the mouse still. | Nothing else gets focus. The warp must never set off hover focus, and the two must never loop. |
| Reveal the hidden menu bar and hover over a menu that covers a window. | The window behind doesn't take focus, and the menu stays open. The same goes for the Dock, Spotlight and a notification. |
| ⌘-Tab to an app on another workspace | teacup switches to that workspace and scrolls to its window. The pointer follows. |
| A tiled window and a floating window of the same app (Zed and its settings window floated with `super-v`); focus the tiled one with `super-h`/`super-l` | Focus stays on the tiled window. teacup doesn't raise the floating window of the focused app, because raising it would make it that app's key window and steal focus back. Floating windows of other apps are raised above the strip. |
| `ctrl-4` (an empty workspace) | Nothing visible has focus: `lsappinfo info -only name "$(lsappinfo front)"` says `TeaWM Dev`, so typing goes nowhere rather than into a parked window. (System Events' "frontmost process" doesn't report accessory apps, so it misleadingly still says the previous app.) |
| Close the focused window (⌘W) | Focus stays on this workspace: the previous window, else the column to the left, else the right. macOS's activation of some other app must not drag you to another workspace. |
| ⌘Q the app of the only window on a workspace | You stay on the now empty workspace, with nothing focused. macOS activates some other app before it reports the quit; teacup must not follow it. |
| ⌘Q an app that takes a moment to exit (T3 Code or Spotify, alone on its workspace), then keep your hands off for 2 s | You stay. If you were taken away, the log line `app focus: … last loss here … s ago (pid … still running/gone), last key or click … s ago` says why: **record it**. When the rule keeps you, the log says `stayed on workspace N`. |
| ⌘Q, wait half a second, then ⌘-Tab to an app on another workspace | You go there. A key press or click after the window has gone counts as you (within 0.3 s of the close you stay whatever you do). |
| ⌘H the app of the focused window, with another app's window on the same workspace | The hidden app's windows leave the strip, focus moves to the other window, and you stay on this workspace. The log may say `window … app is hidden, unreported` if macOS's activation came first. |

## 5. Apps

| App | Check |
| --- | --- |
| **Helium** | New window (⌘N) opens as a new column right of the focused one and takes focus. Resizing to ½ is quick: if Helium is slow, check `AXEnhancedUserInterface` handling. |
| **Helium PiP** | Start picture-in-picture on a video. The PiP window floats, stays where Helium put it, and is on every workspace (`tw wm windows` shows it with `s`). Switching workspaces keeps it visible. |
| **Helium video fullscreen** | Play a YouTube video and press `f`. macOS slides to a fullscreen Space. The video's column stays as an empty slot. The menu lists it under *Fullscreen*, and `tw wm windows` shows `F`. `super-h` slides back to the main Space. Moving focus onto the slot, or switching to its workspace, brings the video back. Pressing `f` again restores the column at its old width. **Record** how entering and leaving were noticed: the log says `window … fullscreen on/off (refresh after space)`, `… seen on a resize` or `… seen by a re-check` (the 2 s poll). Leaving must be noticed within 2 s. |
| **Green button** | The same with Helium's green button. Record the result the same way. |
| **Menu › Fullscreen entry** | With the video fullscreen, go back to the main Space some other way (⌃←, or click the Dock). Then pick the video under *Fullscreen* in the menu. macOS slides to the video again, even if `tw wm windows` still showed it focused. |
| **Fullscreen, then an empty workspace** | With the video fullscreen and focused, `ctrl-6` (empty). **Record** what happens: teacup takes keyboard focus itself, which may leave the video on screen. |
| **Restart with a video fullscreen** | Focus another window on the video's workspace, then `tw quit` and `nix run .#dev-wm` while the video stays fullscreen on its Space. You're not slid to the video: focus is where the saved layout had it. `tw wm windows` shows the video `F`. (If the video itself was the saved focus, its Space comes forward, as for any focus.) |
| **`native_fullscreen = "ignore"`** | Add `[[wm.rules]] bundle = "net.imput.helium"`, `native_fullscreen = "ignore"` to `dev-config.toml`. Press `f` on a video: macOS stays on the video, and isn't slid straight back. `tw wm workspaces` lists it as minimised and the strip has closed up. Press `f` again: the column comes back. Remove the rule. |
| **Zed** | Opening a project in a new window tiles it. Zed's own dialogs float. |
| **Ghostty** | Tiles without a `layout = "tile"` rule (AeroSpace needed one; teacup's resizable check shouldn't). If it shows `floating` in `tw wm windows`, that check misjudged it. New window and new tab both behave. |
| **T3 Code** (Electron) | Its title is set after the window appears. teacup holds a new untitled window back for up to 0.5 s, so the title rule can see the title. A new T3 Code window whose title is `T3 Code` or `T3 Code (Beta)` goes to workspace 4. The installed app's bundle ID is `com.t3tools.t3code`, and its main window is titled after the open thread, so the `com.github.Electron` rule only matches the dev build. Resizes shouldn't lag. |
| **Spotify** (Electron) | Goes to workspace 5. Switching to 5 and back is instant. |
| **Finder tabs** | One window with three tabs is one column (`t2` in `tw wm windows`). Switching tabs keeps the column; the ID changes. Closing the whole window leaves no empty column. |
| **Finder: drag a background tab out** | It gets its own column right of the group, with focus. The group keeps its column, now `t1`. The log says `tab … was dragged out of …'s group`. |
| **Finder: drag the selected tab out** | The same: two columns, the tab you dragged has focus, and the group stays where it was with the tab now selected. The log says `tab … was dragged out of its group; … is the group's tab now`. **Record** which log line appeared. |
| **Finder: ⌘W on the selected tab** | Another tab is selected in the same column. Nothing moves, and no empty column is left. |
| **Finder: a new window (⌘N)** | Its own new column, even though it opens at the same size as the tabbed window. |
| **System Settings** | Its minimum width is wider than ½. Its column widens to fit, left-aligned, and the neighbours move along. It doesn't overlap them. |
| **Minimise and hide** | ⌘M: the window leaves the strip and the neighbours close up. Restoring it from the Dock puts it back at its old place and width. ⌘H on an app does the same for all its windows. |
| **Restore from the Dock on another workspace** | ⌘M a Zed window on 2, `ctrl-1`, then click it in the Dock. You go to 2, and it's back in its old column with focus. |
| **Unhide from another workspace** | ⌘H Spotify (on 5), `ctrl-1`, then ⌘-Tab to Spotify. You go to 5, and its window is back where it was. |
| **Minimised, then hidden, then unhidden** | ⌘M one Ghostty window, ⌘H Ghostty, then ⌘-Tab back. The other Ghostty windows come back; the minimised one stays in the Dock (`m` in `tw wm windows`). |

## 6. Restart, quit and rescue

| Step | Expected |
| --- | --- |
| Arrange a few workspaces, then `tw quit`. | Every window is moved back on screen, overlapping. `tw wm windows` then fails: `TeaWM is not running`. |
| `nix run .#dev-wm` again. | The layout comes back as it was: workspaces, column order, widths and focus. Home rules aren't applied again to windows already handled, so a window you moved stays where you moved it. |
| `tw wm rescue` while running | Every window is on screen. The WM keeps running, and the layout comes back on the next change (or `tw wm reapply`). |
| Menu › *Window Manager On* off, then on | Off: windows come on screen and ⌃⌘-keys reach other apps. On: the layout comes back. Nothing is written to the config. |
| `[wm] enabled = false` in the config, save, then `true` | Same as the menu switch. |
| Kill it with `kill -9`, then start it again | Windows stay where they were left (parked ones too). Starting again takes them back. |

## 7. Environment

| Step | Expected |
| --- | --- |
| Sleep and wake. | The layout is re-applied, and `tw wm windows` matches what's on screen. Warnings are checked again. The log shows `wake: re-reading screens and re-syncing shortly`, a `screens:` line, then about 2 s later `settled after the environment change`. No managed window is lost: compare `tw wm windows` before and after. Woken to the lock screen, the log says `screen is locked: re-syncing once it's unlocked`, then `unlocked: re-syncing` once you're in. `sync: windows … are still shown but their apps didn't list them; keeping them` names windows an app left out. |
| Sleep long enough for an app to be slow on wake (an hour or more). | Still nothing lost. If the log says `sync: pid … didn't answer AX; keeping its windows as they were`, that app's windows must still be listed. |
| Change the display resolution (System Settings › Displays). | Windows re-tile into the new size, and the same columns stay in view. A PiP window that would be off screen comes back onto it. Change it back: the same again. |
| Show the Dock (⌥⌘D), then hide it again. | Windows re-tile into the smaller visible frame, then back to full height. **Record** whether the log says `screen parameters changed` both times: if not, Dock changes aren't noticed. |
| Switch Space (⌃→ to a fullscreen app). | `tw status` shows `space changes seen:` going up. Spike 3 never saw this notification from a command-line process. **Record** whether the real app does. |
| Start Paneru while teacup runs. | Within 5 s (or at once on wake, a config save or the menu's switch) teacup puts the windows on screen and stops managing them, with a warning. After Paneru quits, it starts again within 5 s. AeroSpace and Amethyst are apps, so their quitting is noticed at once. |
| Edge-drag tiling: switch System Settings › Desktop & Dock › "Drag windows to screen edges to tile" off, then on again. | The `tw status` warning clears within 5 s of switching it off (at once if you save `dev-config.toml`), and comes back within 5 s of switching it on. |
| System three-finger swipes: switch one on in System Settings › Trackpad › More Gestures, then off. | The warning appears, then clears, within 5 s each time. |

## 8. Performance

`tw status` has speed figures, counted since the WM started. Restart it (`tw quit`, `nix run .#dev-wm`) to start counting afresh before a test.

| Line | What it measures | Budget |
| --- | --- | --- |
| `core: N inputs, avg …, slowest … (input)` | Time in the core per input, on the main thread. | avg 100 µs, slowest 5 ms |
| `app events: N handled, slowest … (event)` | The main thread's handling of one app event, core calls included. | 10 ms |
| `frames: N written, round trip avg …, worst … (app), M short of target` | From the core asking for a frame to reading it back at that frame. Read-backs happen straight after the write, then 80, 280 and 730 ms after it, so the times come in those steps: an Electron frame that lands in 10 ms counts as about 80. Writes that never got there (parked windows macOS pushes up, windows that won't go narrower) are counted as short and not timed. | avg 100 ms, worst 500 ms (every frame there by the second re-read) |
| `slowest apps: …` | The same per app, the three with the worst round trip. | |
| `AX timeouts: …` | AX calls that waited out the 0.25 s timeout, by app. Only a hung app should have any; calls to an app that is launching or has quit fail at once and aren't counted. | 0 |
| `budgets: …: all met` or `over in …` | Which budgets are exceeded. | |

The budgets are first guesses. If a number is over but nothing feels slow, record it and change the budget (`WMStats` in `Sources/TeaWM/WMHost.swift`).

| Step | Expected |
| --- | --- |
| A normal working day with T3 Code and Spotify, then `tw status` | **Record** the six lines in Results. `budgets: … all met`. |
| Move the pointer around continuously for a minute, then `tw status` | `core` avg stays well under 100 µs: pointer moves that change nothing skip the layout. |
| On T3 Code's workspace, `super-f` ten times, then `tw status` | T3 Code's round trip in `slowest apps`. **Record** it. |
| `ctrl-5` and `ctrl-1` ten times (Spotify) | Switching feels instant. **Record** Spotify's round trip. |

## Results

Record findings here, with the date and the commit, until they're fixed or moved into the design.

- **2026-12-13, step 4, first sleep and wake by hand:** six windows before; after waking to the lock screen, only the two on the current workspace (Ghostty, 3). The re-sync dropped every window parked on another workspace although the window server still had them; Helium and T3 Code came back as new windows when focused, Spotify stayed lost. Swipes then seemed broken only because every other workspace was empty (`swipes: 36 recognised`). Fixed: the re-sync waits until the screen is unlocked, and never forgets a window the window server still has. Walk-through for the rest of step 4: [testing-stage-4.md](testing-stage-4.md).

- **2026-12-13, live smoke test by the agent (no hands: CLI, synthetic keys and mouse moves):**
  - **Start-up:** six windows tiled (three ½ columns on 1, the third a 1 pt sliver), and Zed, Ghostty and Spotify homed to 2, 3 and 5 and parked bottom right.
  - **The T3 Code rule didn't apply.** The installed T3 Code is `com.t3tools.t3code` and its window is titled after the thread, so it stayed on 1.
  - **Commands and keys:** `wm focus right`, `wm workspace 2`/`1` and a synthetic ctrl-2/ctrl-1 worked, and macOS focus followed. Making Zed frontmost from outside (System Events) switched to 2.
  - **Hover:** a synthetic move over another column focused it, both ways.
  - **Empty workspace:** `wm workspace 4` brought teacup to the front, per `lsappinfo`.
  - **Rescue, reapply and restarts:** `wm rescue` brought everything on screen and `wm reapply` re-parked it. Every quit put all six windows fully on screen. A restart restored the layout, focus and previous workspace.
  - **Bugs found and fixed:**
    - the cursor's own window, and Notification Center's display-sized banner window, made the front-window check fail, which blocked hover and clicks;
    - a plain `NSApp.activate()` couldn't take focus for an empty workspace.
  - **Tabs:** `open <folder>` made Finder open a tab (Finder's "open folders in tabs"). teacup took the new ID into the existing column as a tab group (`t1`) and gave it focus. ⌘W on that tab returned the column to the original window, with no empty column left.
  - **Not exercised:** swipes, scrolling, clicks, a new standalone window, dragging a tab out, fullscreen, minimise and hide, wake, Space changes, the menu. An AppleScript `make new Finder window` timed out, perhaps waiting on an Automation prompt.
