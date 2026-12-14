# teacup: hand-testing step 6, last batch

What to try by hand for roadmap 6c: the colour picker, sleep suspend, the utilities' hotkeys, which app runs `[keybinds]`, your launcher keys, and a regression check on swipes after sleep, because TeaKit now starts the gesture tap and the trackpad only in an app that wants them. Then the combined app once, and mac-utils back. Each section says what to record; paste those bits back.

About an hour, plus two sleeps for section 7 (half an hour or more, then ten minutes).

**Which dev apps:** the split pair, *TeaWM Dev* and *TeaUtils Dev*. **Restart both** on this build: TeaKit changed (the gesture tap, and who runs `[keybinds]`). Section 9 tries the combined *Teacup Dev* at the end.

## 0. Setup

1. **Stop mac-utils**, as for the earlier batches:

   ```sh
   launchctl bootout gui/$(id -u)/org.nixos.mac-utils
   mac-utils quit
   pgrep -lx MacUtils          # prints nothing
   ```

2. **Restart both dev apps.** Ctrl-C each in its terminal, then from the repo root, one per terminal:

   ```sh
   nix run .#dev-wm
   nix run .#dev-utils
   ```

   Their Accessibility grants carry over.

3. In another terminal, from the repo root:

   ```sh
   alias tu='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaUtils Dev.app"/Contents/MacOS/TeaUtils'
   alias tw='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaWM Dev.app"/Contents/MacOS/TeaWM'
   /usr/bin/log stream --level info --predicate 'subsystem BEGINSWITH "party.samtee.Te" AND category IN {"utils","input","teakit","keybinds"}'
   ```

4. `tu status` should show, besides the earlier batches' lines:

   ```
   utils:         colour: ready, Screen Recording NOT granted (add TeaUtils Dev in System Settings › …)
   utils:         suspend: off
   input:         tap enabled; no gesture tap (nothing subscribes)
     gestures:    off: no module takes gestures or scrolling (no gesture tap; the trackpad isn't read)
     keybinds:    2 keybinds, run here
     bind         ⌃⌘P  colour.hotkey
   ```

   The colour line says *granted* if TeaUtils Dev already has Screen Recording; then skip step 1 of section 2.

5. **Screen Recording, not yet.** Section 2 step 1 checks what happens without it, then grants it.

## 1. The gesture tap only where it's wanted

1. `tw status | grep -A3 '^input'` and `tu status | grep -A3 '^input'`.
   **Expected:** TeaWM Dev: `tap enabled`, `gestures: trackpad (1 device), … frames…`, `subscribers: 1`. TeaUtils Dev: as in setup step 4, `subscribers: 0`.
2. Swipe three fingers left and right a few times. **Expected:** TeaWM Dev's frame count goes up and focus moves; TeaUtils Dev's `gestures` line stays `off`.
3. The log from the restarts: TeaWM Dev has `gesture tap and trackpad started (subscribers: wm)` and `multitouch: 1 device(s) attached (start)`; TeaUtils Dev has neither.
4. In TeaWM Dev's menu, switch *Window Manager On* off, then on.
   **Expected:** off: the log says `gesture tap and trackpad stopped…` and `tw status` says `no gesture tap (nothing subscribes)`. On: `started` again, and swipes work at once.
5. Reverse scroll still works in TeaUtils Dev with no gesture tap: the wheel scrolls the traditional way, and `tu status | grep scroll` counts up.

**Record:** both `input` blocks from step 1.

## 2. Colour picker

1. **Without Screen Recording:** press ⌃⌘P.
   **Expected:** no macOS permission prompt. An alert says the colour picker needs Screen Recording and how to add it, with *Open Settings*. `tu status` now has `warning: The colour picker needs Screen Recording: …`, and the menu shows *Grant Screen Recording…*. `tu colour --no-copy` fails with the same message.
2. **Grant it:** *Open Settings* (or the menu item), add *TeaUtils Dev* with + if it isn't listed, switch it on. If macOS offers *Quit & Reopen*, take it, or Ctrl-C and `nix run .#dev-utils` again.
   **Expected:** within 5 s the warning goes, and `tu status` says `Screen Recording granted`. Note whether a restart was needed.
3. Focus Ghostty on a tiled window, press ⌃⌘P.
   **Expected:** a loupe follows the pointer with the colour ring and its hex below; the pointer is hidden. Scroll and `+`/`-` zoom; arrows move one point (⇧ ten).
4. Click a colour. **Expected:** the loupe goes, a bubble near the pointer says `Copied #RRGGBB` with a swatch in that colour, ⌘V in Ghostty pastes it, and Ghostty is focused again. TeaWM Dev didn't tile or move anything, and hover focus didn't jump while picking.
5. ⌃⌘P, then Esc; ⌃⌘P, then ⌃⌘P again; ⌃⌘P, then right-click. **Expected:** each closes it with nothing copied.
6. *Utilities › Colour Picker* shows ⌃⌘P next to it and opens the picker.
7. CLI:

   ```sh
   tu colour                       # pick: prints #RRGGBB and copies it
   tu colour --format rgb          # rgb(…); also hsl, json
   tu colour --no-copy             # prints, clipboard unchanged
   tu colour --at 10,10            # no picker; the menu bar corner's colour; not copied
   tu colour --at 10,10 --copy
   tu colour                       # then Ctrl-C in the terminal: the picker closes
   tu color --format cmyk          # fails, exit code 2
   ```

8. In `dev-config.toml`, set `[colour] format = "hsl"` and save. `tu colour` prints `hsl(…)`; ⌃⌘P still copies hex. Put `"hex"` back.

**Record:** whether step 1 prompted at all, whether step 2 needed a restart, and anything odd in step 4 about focus or TeaWM Dev.

## 3. Sleep suspend

`pmset` is only read here.

1. *Utilities › Suspend Sleep* on.
   **Expected:** `pmset -g assertions | grep teacup` shows `PreventUserIdleDisplaySleep named: "teacup: sleep suspended"` against TeaUtils Dev's pid, and `tu status` says `suspend: on: PreventUserIdleDisplaySleep held as 'teacup: sleep suspended'`.
2. Set `[suspend] prevent_display_sleep = false`, save. **Expected:** the same line, now `PreventUserIdleSystemSleep`. Put `true` back.
3. Switch it off. **Expected:** the `pmset` line is gone.
4. `tu suspend on`, `tu suspend status`, `tu suspend toggle`, `tu suspend` (prints `off`), `tu suspend maybe` (fails, exit code 2).
5. `tu suspend on`, then Ctrl-C TeaUtils Dev. **Expected:** the `pmset` line is gone. Start it again: suspend is `off` (it always starts off).

## 4. Hotkeys

1. In `dev-config.toml`, set `[suspend] hotkey = "super-shift-s"` and `[cleaner] hotkey = "super-shift-x"`, save.
   **Expected:** `tu status` lists `⌃⇧⌘S suspend.hotkey` and `⌃⇧⌘X cleaner.hotkey`, and the menu shows ⌃⇧⌘X next to *Keyboard Cleaner*. ⌃⌘⇧S switches suspend (check `tu suspend`); ⌃⌘⇧X starts the cleaner (hold both ⌘ to unlock).
2. Under `[keybinds]` add `ctrl-cmd-p = "true"`, save. **Expected:** a problem, `colour.hotkey: ⌃⌘P is already bound by keybinds.ctrl-cmd-p`, in `tu status` and a notification. Remove it.
3. Set `[cleaner] hotkey = "super-shift-k"` (the WM's *swap up*), save.
   **Expected:** TeaUtils Dev reports nothing (it can't see the WM's keys), but `nix run . -- config check dev-config.toml` fails with `cleaner.hotkey: ⌃⇧⌘K is already bound by wm.bindings.super-shift-k`. That's the check the nix module runs for the split pair. Press ⌃⌘⇧K: say which happened, a swap or the cleaner.
4. Put both hotkeys back to `""`.

**Record:** step 3's keypress.

## 5. Keybinds in the split pair

1. `tu status | grep keybinds` and `tw status | grep keybinds`.
   **Expected:** TeaUtils Dev `2 keybinds, run here`; TeaWM Dev `2 keybinds, run by TeaUtils Dev (pid …), not here`, and `tw status` has no `bind` lines for them. TeaWM Dev's *Keybinds* submenu starts with *Keys handled by TeaUtils Dev*, with no ⚠︎ on the entries.
2. `wc -l < .cache/keybind-fired`, press ⌃⌘⇧F12 once, `wc -l` again. **Expected:** exactly one more line. Both dev apps write this file, so two would mean both ran it.
3. Ctrl-C TeaUtils Dev. **Expected:** the log says `keybinds: run here again` from TeaWM Dev, and its status says `run here`. ⌃⌘⇧F12 adds one line.
4. Start TeaUtils Dev again. **Expected:** TeaWM Dev's log says `keybinds: now run by TeaUtils Dev (pid …)`; ⌃⌘⇧F12 adds one line.

**Record:** the line counts in steps 2–4.

## 6. Your launcher keys

mac-utils must be stopped (it is, from setup).

1. In `dev-config.toml`, uncomment the five launcher lines under `[keybinds]` and save.
   **Expected:** no problems; `tu status` lists `⌃⌘↩`, `⌃⌘E`, `⌃⌘B`, `⌃⌘T`, `⌃⌘Z` with their commands.
2. Press each. **Expected:** Ghostty, Finder, Helium, T3 Code (Beta) and Zed come forward, and TeaWM Dev switches to their workspaces. ⌃⌘T is the quoting test.
3. Comment them out again before section 8 or anything that starts mac-utils.

**Record:** any key that did nothing (`log stream --predicate 'category == "keybinds"'` says why).

## 7. Swipes and sleep (the WM is unchanged)

1. **Before sleeping:** swipe three fingers left, right, up and down; then `super` + scroll (Caps Lock held + two-finger scroll, or a wheel). **Expected:** focus moves one column per swipe, workspaces step up and down, and `tw status | grep -E 'gestures|swipe'` counts each.
2. Close the lid for 30 minutes or more, open it and unlock.
3. **At once, and again after 5 s:** repeat step 1.
   **Expected:** all four swipes and `super` + scroll work, and the counts keep going up.
4. The log, around the wake, from TeaWM Dev: `gesture tap rebuilt (wake)`, `gesture tap rebuilt (3 s after wake)` and `multitouch: 1 device(s) attached (wake)` about 1.5 s after wake. From TeaUtils Dev: none of these.
5. `tu status`: still `no gesture tap (nothing subscribes)` and `gestures: off: …`.
6. **Once more, after an off and on:** switch TeaWM Dev's *Window Manager On* off and on (as in section 1 step 4), which now stops and restarts the gesture tap and the trackpad, then sleep again (10 minutes is enough) and repeat step 3.

**Record:** any swipe that didn't work after wake, with `tw status | grep -A4 '^input'`, and the wake log lines.

## 8. Next to mac-utils

1. With *Suspend Sleep* on and TeaUtils Dev running, start mac-utils:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   ```

   **Expected, within 5 s:** `tu status` says `colour: off (mac-utils)` and `suspend: off (switched on, but mac-utils is running)`; `pmset -g assertions | grep teacup` prints nothing; the `colour.hotkey` bind line is gone.
2. Press ⌃⌘P. **Expected:** mac-utils' picker, not teacup's. `tu colour` fails, pointing at `mac-utils colour`.
3. `mac-utils quit`. **Expected, within 5 s:** ⌃⌘P is teacup's again, and suspend is held again (`pmset` shows it). Switch it off.

## 9. The combined app

1. Ctrl-C TeaWM Dev and TeaUtils Dev, and stop mac-utils again (`launchctl bootout …`, `mac-utils quit`).
2. `nix run .#dev`. *Teacup Dev* is its own app: grant it Accessibility, and Screen Recording if you want to try the picker.
3. In another terminal: `alias tc='XDG_STATE_HOME=$PWD/.cache ~/Applications/"Teacup Dev.app"/Contents/MacOS/Teacup'`, then `tc status`.
   **Expected:** modules `wm` and `utils`; `tap enabled`; `gestures: trackpad (1 device)…`; `keybinds: 2 keybinds, run here`.
4. A swipe each way, Caps Lock + `h`, ⌃⇧V, ⌃⌘P, and ⌃⌘⇧F12 (one line in `.cache/keybind-fired`).
5. Ctrl-C it.

## 10. mac-utils back

1. Check the launcher lines in `dev-config.toml` are commented out again.
2. Put mac-utils back:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   pgrep -lx MacUtils     # prints it
   ```

   If `bootstrap` says it's already loaded, `open -g ~/Applications/MacUtils.app`.
3. Start TeaWM Dev again if you want it for the day: `nix run .#dev-wm`.

## What to send back

- Section 1: both `input` blocks.
- Section 2: whether anything prompted, whether the grant needed a restart, and focus after a pick.
- Sections 3–4: anything that didn't match **Expected**, and which action ⌃⌘⇧K took in 4.3.
- Section 5: the line counts.
- Section 6: any launcher key that didn't work.
- Section 7: anything that stopped after wake, with the log lines.
- Sections 8–9: anything that didn't match.
