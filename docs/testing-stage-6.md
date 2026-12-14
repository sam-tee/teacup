# teacup: hand-testing step 6, first batch

What to try by hand for the first batch of roadmap step 6: Caps Lock tap-hold, reverse mouse scroll, the keyboard cleaner, and the guard that keeps them off while mac-utils runs. It's one walk-through, in order. Each section says what to record; paste those bits back.

About 45 minutes, plus a sleep of half an hour or more for section 2.

**Which dev app:** `nix run .#dev-utils` (*TeaUtils Dev*), next to *TeaWM Dev*. Restart TeaWM Dev once on this build first (setup step 3): this batch moved the WM's gesture tap to the tail of the HID taps, so that it runs after the Caps Lock tap and sees its hold modifiers. Section 4 needs that. This is the split pair (design 2.4), and it's the harder case: the Caps Lock tap and the WM's taps are in two processes, so it shows the tap order holds across apps. The combined `.#dev` would need TeaWM Dev stopped first; it can wait until the split pair passes.

## 0. Setup

1. **Stop mac-utils.** The utilities refuse to run next to it, and its Caps Lock uses the same mapping. Its launchd agent only runs `open -g`, so booting the agent out doesn't quit the app; quit it as well:

   ```sh
   launchctl bootout gui/$(id -u)/org.nixos.mac-utils
   mac-utils quit
   pgrep -lx MacUtils          # prints nothing
   ```

   Quitting normally takes its Caps Lock → F18 mapping off. From now until section 7, Caps Lock sends a plain Escape whenever TeaUtils Dev isn't running (dendrix's `remapCapsLockToEscape`), with no hold, so use ⌃⌘ itself for `super` then. To get mac-utils back at the end (or at any time you need to stop):

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   ```

   That starts the app too (the agent runs at load).

2. **Look at the mapping before anything starts.** `hidutil` prints usages in decimal: Caps Lock is `30064771129`, F18 is `30064771181` and Escape is `30064771113`. Note both counts:

   ```sh
   hidutil property --get UserKeyMapping | grep -c 30064771181   # F18 entries: expect 0
   hidutil property --get UserKeyMapping | grep -c 30064771113   # Escape entries (dendrix's remapCapsLockToEscape)
   ```

   Call these the *before* counts.

   On macOS 27 an app can't set this property itself, so TeaUtils Dev writes the mapping by running `/usr/bin/hidutil property --matching … --set …` for each keyboard (matching only the keyboard, not its trackpad, so the Escape count may drop by fewer than the number of services nix-darwin set), then reads it back. If it didn't take, `tu status` shows `caps lock: inactive (…)` with hidutil's message or `the keyboard mapping didn't take`, and the log has an error starting `caps lock: the Caps Lock → F18 mapping didn't take`. Paste both back if you see them.

   **Run these once before step 1 too, with mac-utils still running.** When I checked (read only), mac-utils said Caps Lock was on, but every keyboard had Caps Lock → Escape and the F18 count was 0. So mac-utils' hold may not be working at the moment: something (probably a `darwin-rebuild` activation) overwrote its mapping, and it only puts the mapping back after a wake or a new keyboard. If hold + `h` doesn't move focus with mac-utils running, that's why. It's not something this batch caused, but it matters for sections 7 and 8, which compare with mac-utils. Every "mapping back as it was" check below compares with them.

3. **Restart TeaWM Dev on this build, then start TeaUtils Dev.** In TeaWM Dev's terminal, press Ctrl-C, then `nix run .#dev-wm` again. In another terminal, from the repo root:

   ```sh
   nix run .#dev-utils
   ```

4. **Accessibility for the new bundle.** TeaUtils Dev is its own app (`party.samtee.TeaUtils.dev`), with its own grant, separate from TeaWM Dev's and from mac-utils'. Its Caps Lock tap, the cleaner's tap and reverse scroll all need it. In System Settings › Privacy & Security › Accessibility, add *TeaUtils Dev* if it isn't listed and switch it on. It's never prompted for; the utilities start within 3 s of the grant, with no restart. Input Monitoring shouldn't be needed (mac-utils' identical taps never needed it). If `tu status` below still says a tap couldn't be created after the grant, add TeaUtils Dev under Input Monitoring too, and say so when you report back.

5. In a second terminal, from the repo root:

   ```sh
   alias tu='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaUtils Dev.app"/Contents/MacOS/TeaUtils'
   alias tw='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaWM Dev.app"/Contents/MacOS/TeaWM'
   tu status
   /usr/bin/log stream --level info --predicate 'subsystem == "party.samtee.TeaUtils.dev" AND category IN {"utils","input"}'
   ```

6. `tu status` should show:

   ```
   utils:         caps lock: on: tap ⎋, hold ⌃⌘ after 200 ms; F18 on 1 of 1 keyboard
   utils:         caps tap: enabled, … events, …
   utils:         scroll: mouse wheels reversed, 0 events so far
   utils:         cleaner: idle
   ```

   and no `warning:` lines. The F18 count from step 2 is now 1 or more (one per keyboard), and the log says `caps lock: Caps Lock → F18 on (1 keyboard(s) changed)`.

## 1. Caps Lock tap and hold

1. In Ghostty, run `cat -v` and tap Caps Lock.
   **Expected:** `^[` (Escape). The Caps Lock light stays off, and capitals don't turn on. This passes without teacup too (dendrix maps Caps Lock to Escape), so the hold steps below and the F18 count are the real checks.
2. Hold Caps Lock and press `h`, then `l`.
   **Expected:** TeaWM Dev moves focus left, then right, exactly as with ⌃⌘H and ⌃⌘L.
3. Press Caps Lock and `l` together quickly, letting go within 200 ms.
   **Expected:** still a focus move, not an Escape followed by an `l`.
4. Hold Caps Lock on its own for a second, then let go.
   **Expected:** nothing happens (a hold with no key isn't a tap).
5. Hold Caps Lock and press `1` (`super-1`).
   **Expected:** workspace 1.
6. In `dev-config.toml`, set `[caps_lock] enabled = false` and save.
   **Expected:** within a second, the F18 count drops to the *before* count (0), the Escape count is back to *before*, and Caps Lock is a plain Escape again (hold + `h` does nothing). Put `enabled = true` back: F18 returns and step 1 works again.
7. In the menu bar, open TeaUtils Dev's menu. Under *Utilities*, switch *Caps Lock Tap-Hold* off, then on.
   **Expected:** the same as step 6. The switch lasts until the app quits and beats the config until then, so do this after step 6, not before.

**Record:** anything that didn't match, and `tu status | grep 'caps'`.

## 2. Sleep, wake and keyboards

1. Close the lid for 30 minutes or more, open it and unlock.
2. Repeat section 1 steps 1–3.
3. If you have an external keyboard, plug it in (or turn a Bluetooth one on), wait 2 s, and try its Caps Lock: hold + `h`.

**Expected:** all as before. `tu status` shows `F18 on N of N keyboards` and the caps tap `enabled`.

**Record:** any log line starting `caps lock tap was`, or containing `the F18 mapping was missing on` or `didn't take`.

## 3. Quitting and crashing put the mapping back

1. Ctrl-C in the dev terminal.
   **Expected:** the log says `Caps Lock → F18 off`, the F18 count is back to the *before* count, the Escape count is back to *before*, and Caps Lock is a plain Escape again.
2. Start it again (`nix run .#dev-utils`) and check Caps Lock works (section 1 step 2).
3. Crash it: `kill -9 $(pgrep -f 'TeaUtils Dev.app/Contents/MacOS/TeaUtils')`.
   **Expected:** the F18 count stays at 1 or more, and Caps Lock does **nothing** (it's an F18 nobody handles). `cat .cache/tea-utils/caps-lock.json` shows `"mapped" : true`.
4. Start it again. **Expected:** Caps Lock works at once, and the log says it changed 0 keyboards (it took the crash's mapping over).
5. Crash it again, then in `dev-config.toml` set `enabled = false`, and start it once more.
   **Expected:** the leftover mapping comes off at start: the F18 count is back to *before*, and `caps-lock.json` shows `"mapped" : false`. Put `enabled = true` back.

**Optional, if you're about to run `darwin-rebuild switch` anyway:** with TeaUtils Dev running, the activation's `hidutil` (dendrix's `remapCapsLockToEscape`) overwrites the F18 entry with Escape. Within 15 s the log should say `the F18 mapping was missing on 1 keyboard(s)`, and Caps Lock works again. Then quit TeaUtils Dev: that keyboard should get its Caps Lock → Escape back (the Escape count returns to what the activation left, and tapping Caps Lock with nothing running sends Escape). mac-utils never put the Escape mapping back; teacup should.

**Record:** the counts at each step, and the contents of `caps-lock.json` after step 3.

## 4. Reverse mouse scroll

Needs a mouse with a wheel. Skip the wheel rows if you have none to hand, and say so.

1. In a long web page, scroll with the trackpad (two fingers).
   **Expected:** natural, as always. `tu status | grep scroll` doesn't count up.
2. Scroll with the mouse wheel.
   **Expected:** the traditional direction (wheel towards you moves down the page), and the count goes up.
3. `tu scroll off`, scroll the wheel again, then `tu scroll on`.
   **Expected:** off, the wheel goes the natural way; on, it's reversed again. The menu's *Reverse Mouse Scroll* switch follows.
4. ⇧ + wheel on something that scrolls sideways.
   **Expected:** reversed too.
5. Hold ⌃⌘ (the real keys) and roll the wheel one notch each way. Then `tu scroll off` and do it again, then `tu scroll on`.
   **Expected:** each notch switches workspace, and **the same way** with reverse scroll on or off: the WM sees the wheel before it's reversed. The page under the pointer doesn't scroll.
6. Hold Caps Lock and roll the wheel one notch each way.
   **Expected:** the same as step 5: Caps Lock's hold reaches `super` + scroll.
7. Close the lid for a minute, open it, unlock, and repeat steps 5 and 6, then three-finger swipes in all four directions. TeaWM Dev rebuilds its gesture tap on wake; it should still come after the Caps Lock tap, and swipes should still work (this batch moved that tap, which took four rounds to get working after sleep in step 4).
8. Three-finger swipes left, right, up and down, then `super` + two-finger trackpad scroll.
   **Expected:** as before step 6. (The WM's gesture tap now sits at the tail of the HID taps instead of the head.)

**Record:** for steps 5–7, which way a notch towards you goes (next or previous workspace) in each case, and whether step 6 worked before and after the sleep. Anything else that didn't match.

## 5. Keyboard cleaner

1. Focus a text editor. From the menu, choose *Utilities › Keyboard Cleaner*.
   **Expected:** every screen dims, with "Keyboard locked for cleaning", a hint to hold both ⌘ keys for 2 seconds, a countdown from 1:00 and an *Unlock* button.
2. Type, press Esc, ⌃⌘H, Caps Lock, and the volume and brightness keys.
   **Expected:** nothing happens anywhere: no text, no WM action, no volume or brightness change. The pointer and clicks still work.
3. Hold both ⌘ keys.
   **Expected:** the bar fills over 2 s and the keyboard unlocks; the editor is focused again. Let go of one ⌘ halfway first, and the bar should drop back.
4. `tu clean --timeout 10` and wait.
   **Expected:** it unlocks itself after 10 s, and the command prints `unlocked (timeout)`.
5. `tu clean`, then click *Unlock*.
   **Expected:** `unlocked (button)`.
6. Run `sleep 3; tu clean --timeout 10`, and hold Caps Lock down until the overlay appears, then let go. After it unlocks, type a few letters in the editor.
   **Expected:** plain letters, with no ⌃⌘ stuck on.

**Record:** anything that got through in step 2, and anything stuck after step 6.

## 6. Config check

1. In `dev-config.toml`, set `hold = "ctrl-v"` and save.
   **Expected:** a notification and `tu status` show the problem `caps_lock.hold: 'ctrl-v': unknown modifier 'v'`, and Caps Lock keeps working with the last good config. Put `hold = "super"` back.
2. `nix run .#tea-utils -- config check dev-config.toml` passes.

## 7. Next to mac-utils

TeaUtils Dev is running with Caps Lock working.

1. Start mac-utils:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   ```

   **Expected, within 5 s:** `tu status` says `off: mac-utils is running`, with a `warning:` line, and a notification says the same. The log says `mac-utils is running; stopping the utilities` and `leaving the Caps Lock → F18 mapping to it`.
2. **Caps Lock still works**, now through mac-utils: tap for Escape, hold + `h` for focus left. The F18 count is still 1 or more.
3. Roll the mouse wheel. **Expected:** reversed once (mac-utils' reversal), not cancelled out.
4. The menu's *Keyboard Cleaner* is greyed out, and `tu clean` fails, pointing at `mac-utils clean`.
5. Quit TeaUtils Dev (Ctrl-C).
   **Expected:** the F18 count doesn't change and mac-utils' Caps Lock keeps working: nothing was touched on the way out. `caps-lock.json` shows `"mapped" : false`.
6. Start TeaUtils Dev again while mac-utils runs.
   **Expected:** it comes up with the utilities off and the warning; Caps Lock (mac-utils') still works; the F18 count doesn't change.
7. `mac-utils quit`.
   **Expected:** mac-utils takes its mapping off as it quits, and within 5 s TeaUtils Dev starts its utilities: the log says `mac-utils quit; starting the utilities` and `Caps Lock → F18 on`, and Caps Lock works again.

**Record:** how long each switch took, and anything that broke Caps Lock even for a moment.

## 8. Putting mac-utils back

1. Ctrl-C TeaUtils Dev. The F18 and Escape counts go back to *before*, even after section 7's hand-over (teacup keeps a note of the Escape mapping it replaced while mac-utils runs).
2. Start mac-utils again:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   pgrep -lx MacUtils     # prints it
   ```

   If `bootstrap` says the service is already loaded (section 7 loaded it), run `open -g ~/Applications/MacUtils.app` instead.
3. Check its Caps Lock works and the F18 count is 1 or more.

## What to send back

- Section 1: anything that didn't match, and the `caps` lines of `tu status`.
- Section 2: any `caps lock tap was…` or `mapping was missing` log lines.
- Section 3: the F18 and Escape counts at each step, and `caps-lock.json` after the crash.
- Section 4: the direction a notch towards you went in steps 5–7, and whether Caps Lock + wheel worked before and after the sleep.
- Sections 5–7: anything that didn't match **Expected**, with the log line at that moment.
