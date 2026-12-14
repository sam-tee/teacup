# teacup: hand-testing step 4

What to try by hand for roadmap step 4 (robustness), in order, and what to send back. The full checklist is [testing.md](testing.md); this is the part of it that step 4 changed, as one walk-through. Each section says what to record. Paste those bits back, or write them under *Results* in testing.md.

Roughly an hour of deliberate testing (sections 1–7), then a normal working day for section 8.

## 0. Setup

1. Start the new build. In the terminal running the dev app, press Ctrl-C, then:

   ```sh
   nix run .#dev-wm
   ```

2. In a second terminal, from the repo root:

   ```sh
   alias tw='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaWM Dev.app"/Contents/MacOS/TeaWM'
   /usr/bin/log stream --level info --predicate 'subsystem == "party.samtee.TeaWM.dev" AND category IN {"wm","ax"}'
   ```

   Keep the log running throughout: most "record" steps below are a log line.

3. Open Helium (two windows), Zed, Ghostty, T3 Code, Spotify and a Finder window, so every home workspace has something on it.

4. `tw status` should show no `warning:` line except edge-drag tiling, which is still on.

## 1. Sleep and wake

This failed in the first try of step 4: after waking to the lock screen, the four windows parked on other workspaces were forgotten. Two fixes since: the re-sync waits until you've unlocked, and a window the window server still has is never forgotten.

1. `tw wm windows > /tmp/before.txt`
2. Close the lid for at least 30 s, open it, and unlock.
3. Wait 5 s, then `tw wm windows > /tmp/after.txt` and `diff /tmp/before.txt /tmp/after.txt`.

**Expected:** the same windows on the same workspaces (only the `*` focus marker may move). Swipe up and down: workspaces still switch.

**Record:** the diff, and these log lines if they appear:

- `screen is locked: re-syncing once it's unlocked` then `unlocked: re-syncing`. If the first never appears, the lock check doesn't work on this macOS, and only the second fix protects you.
- `sync: windows … are still shown but their apps didn't list them; keeping them`. This shows which apps listed only part of their windows.

**Swipes after wake:** swipe left, right, up and down. Three times in step 4 they stopped after wake: touches decoded from gesture events (`NSEvent`) came back empty until a restart, whatever tap or thread read them. Swipes now read the trackpad directly (MultitouchSupport), re-attached 1.5 s after wake. `tw status` should say `gestures: trackpad (1 device), …` with 3-finger frames counting up as you swipe, and the log `multitouch: 1 device(s) attached (wake)`. If swipes still fail, send that line and the log lines.

Then repeat with a longer sleep (an hour or more, e.g. over lunch) and record the same.

## 2. Native fullscreen

1. In Helium, play a YouTube video and press `f`.
   **Expected:** macOS slides to the video. Its column stays as an empty slot. The menu lists it under *Fullscreen*, and `tw wm windows` shows `F`.
2. `super-h`: back to the main Space. `super-l` onto the slot: the video comes back.
3. Press `f` again to leave.
   **Expected:** the column is back at its old width, with focus.
4. Repeat 1–3 with Helium's green button instead of `f`.
5. Go fullscreen again. Get back to the main Space with ⌃← (not teacup), then pick the video in the menu under *Fullscreen*.
   **Expected:** macOS slides to it.
6. With the video fullscreen and focused, `ctrl-6` (an empty workspace).

**Record:**

- For entering and leaving, with both `f` and the green button: which log line noticed it, `fullscreen on/off (refresh after space)`, `… seen on a resize` or `… seen by a re-check`. Also how long leaving took to be noticed (the re-check runs every 2 s).
- Step 6: what you saw. Did you stay on the video, or land on the empty workspace?
- Whether `tw status` shows `space changes seen:` above 0 after all this.

## 3. Hiding and quitting

1. On a workspace with Ghostty and one other app, focus Ghostty and press ⌘H.
   **Expected:** Ghostty's windows leave the strip, focus moves to the other window, and you stay on this workspace.
2. ⌘-Tab back to Ghostty: its windows come back where they were.
3. Move Spotify alone onto a workspace (`ctrl-shift-6`), go there, ⌘Q it, and keep your hands off for 2 s.
   **Expected:** you stay on the now empty workspace. Do the same with T3 Code if you can spare restarting it.
4. Start Spotify again. ⌘Q it, wait half a second, then ⌘-Tab to an app on another workspace.
   **Expected:** you go there.

**Record:** any time you were taken somewhere you didn't ask for, with the `app focus: …` log line at that moment.

## 4. Finder tabs and new windows

With a Finder window that has three tabs:

1. Drag a background tab out.
   **Expected:** it gets its own column right of the group, with focus; the group shows `t1`.
2. Drag the selected tab out.
   **Expected:** the same. The tab you dragged has focus, and the group stays where it was.
3. ⌘W on the selected tab of a group.
   **Expected:** another tab is selected in the same column; no empty column.
4. ⌘N in Finder.
   **Expected:** a new column of its own.

5. Two Finder windows side by side: the left with one tab, the right with two. ⌘W the left one.
   **Expected:** the right one keeps its tab (`t1`). In step 4 teacup took that tab away: AX reported the close under the right window's tab's ID. The log now says `AX destroyed window …`, and `AX says window … closed, but the window server still has it` if that happens again.
6. With three tabs again, drag one out into its own window, then ⌘W that window.
   **Expected:** one column for the Finder window, `t1` in `tw wm windows`. In the second try of step 4, a background tab was kept as a column of its own whenever teacup re-checked every window (wake, display and Dock changes). Repeat this after changing the resolution or showing the Dock.

**Record:** for step 2, the log line: `tab … was dragged out of its group; … is the group's tab now`, or something else. For steps 5 and 6, `tw wm windows` and any `sync: windows … are still shown but …` lines.

## 5. Restoring from another workspace

1. ⌘M a Zed window on 2, `ctrl-1`, then click it in the Dock.
   **Expected:** you go to 2, and it's back in its old column with focus.
2. ⌘H Spotify (on 5), `ctrl-1`, then ⌘-Tab to Spotify.
   **Expected:** you go to 5, and its window is back.

## 6. Displays and the Dock

1. Change the display resolution in System Settings › Displays, then change it back.
   **Expected:** windows re-tile each time, and the same columns stay in view.
2. Show the Dock (⌥⌘D), then hide it again.
   **Expected:** windows fit above the Dock, then go back to full height.

**Record:** whether the log says `screen parameters changed` for the Dock, both times. If not, Dock changes aren't noticed.

## 7. Warnings and other window managers

1. Switch off System Settings › Desktop & Dock › "Drag windows to screen edges to tile".
   **Expected:** the `tw status` warning clears within 5 s.
2. Switch on a three-finger swipe in System Settings › Trackpad › More Gestures, check the warning appears within 5 s, then switch it off again.
3. Start Paneru:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.github.karinushka.paneru.plist
   ```

   **Expected:** within 5 s teacup puts every window on screen and stops managing them, and `tw status` warns about Paneru. Then stop Paneru again:

   ```sh
   launchctl bootout gui/$(id -u)/com.github.karinushka.paneru
   ```

   **Expected:** within 5 s teacup takes the windows back.

**Record:** anything that took longer than a few seconds or didn't happen.

## 8. Performance (a working day)

1. Restart the dev app in the morning, so the figures count from then.
2. Work as normal, with T3 Code and Spotify in use.
3. At the end of the day, run `tw status | grep 'wm:'` and paste every line.

**Also record:**

- anything that felt slow;
- after ten presses of `super-f` on T3 Code's workspace, the T3 Code entry in `slowest apps`;
- after `ctrl-5`/`ctrl-1` ten times, the Spotify entry.

The `budgets:` line says `all met` or which ones are over. The budgets are first guesses, so "over, but nothing felt slow" is a useful result too.

## AX timeouts

Each one now writes `AX timeout: <app> (N so far)` to the log. If `status` shows any, look at when they happened: around wake or a display change is expected (apps are slow then); in the middle of normal use, note the app and what you were doing.

## What to send back

- Section 1: the diff and the lock and sync log lines.
- Section 2: the log lines for entering and leaving fullscreen, and what step 6 did.
- Sections 3–7: anything that didn't match **Expected**, with the log line at that moment.
- Section 8: the `wm:` lines from `tw status`.
