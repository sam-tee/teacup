# teacup: hand-testing step 6, second batch

What to try by hand for clipboard history (roadmap 6b): recording and ignore rules, the popup and its hotkey, search, pinning, pasting, the `clip` commands, the import from mac-utils, and the guard that keeps it all off while mac-utils runs. Then a working day on it. Each section says what to record; paste those bits back.

About 40 minutes, plus the working day.

**Which dev app:** `nix run .#dev-utils` (*TeaUtils Dev*), next to *TeaWM Dev* as for the first batch. TeaWM Dev needs no restart.

## 0. Setup

1. **Stop mac-utils**, as for the first batch:

   ```sh
   launchctl bootout gui/$(id -u)/org.nixos.mac-utils
   mac-utils quit
   pgrep -lx MacUtils          # prints nothing
   ```

   To get it back at the end (section 9), or whenever you need to stop:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   ```

2. **Restart TeaUtils Dev on this build.** In its terminal, Ctrl-C, then from the repo root:

   ```sh
   nix run .#dev-utils
   ```

   Its Accessibility grant carries over (same bundle ID and signature). Pasting needs it too.

3. In a second terminal, from the repo root:

   ```sh
   alias tu='XDG_STATE_HOME=$PWD/.cache ~/Applications/"TeaUtils Dev.app"/Contents/MacOS/TeaUtils'
   tu status
   /usr/bin/log stream --level info --predicate 'subsystem == "party.samtee.TeaUtils.dev" AND category == "utils"'
   ```

4. `tu status` should show, besides the first batch's lines:

   ```
   utils:         clipboard: 0 items (0 pinned), recording every 0.5 s, search fuzzy
   utils:         clipboard db: …/teacup/.cache/teacup/clipboard/history.sqlite (…)
   utils:         clipboard last: nothing since the app started
     bind         ⌃⇧V  clipboard.hotkey
   ```

   and no `warning:` lines. `ls -la .cache/teacup .cache/teacup/clipboard` shows the directories as `drwx------` and `history.sqlite` as `-rw-------`.

## 1. Recording

1. Copy a word in Helium, a paragraph with formatting, a screenshot to the clipboard (⌃⇧⌘4), and two files in Finder.
   **Expected:** `tu clip list` shows them newest first: the word, the paragraph's text, `Image W×H` and `2 files: a, b`. `tu status | grep 'clipboard last'` says `recorded … (files, Finder)`.
2. Copy the word again.
   **Expected:** no new row; it moves to the top. `tu clip list --json -n 1` shows `"copies" : 2`.
3. Quit TeaUtils Dev and start it again. **Expected:** the same list.

**Record:** anything missing or wrong in step 1.

## 2. Ignore rules

1. Copy a password from 1Password (or anything that marks its copies concealed).
   **Expected:** not in `tu clip list`; `clipboard last` says `skipped … (marked org.nspasteboard.ConcealedType)` or the 1Password type. The log says the same, with no contents.
2. Copy only spaces and a newline. **Expected:** skipped, `only whitespace`.
3. In `dev-config.toml`'s `[clipboard]`, set `ignore_apps = ["com.apple.TextEdit"]` and `ignore_regex = ['^\d{6}$']`, and save.
   - Copy something in TextEdit. **Expected:** skipped, `copied in com.apple.TextEdit (ignore_apps)`.
   - Copy `123456` anywhere else. **Expected:** skipped, `matches ignore_regex '^\d{6}$'`. `1234567` is recorded.
4. Set `store_images = false`, copy a screenshot. **Expected:** skipped, `nothing storable …`. Put both lists back to `[]` and `store_images = true`.
5. From the menu, *Utilities › Ignore Next Copy*, then copy twice. **Expected:** the first is skipped, the second recorded.
6. Switch *Record Clipboard* off, copy something, switch it back on. **Expected:** nothing recorded while off, and the copy made while off isn't recorded when it comes back on. `tu status` says `paused` while off.
7. Set `ignore_regex = ["("]` and save. **Expected:** a problem, `clipboard.ignore_regex: invalid regular expression '('`, in `tu status` and a notification. Put `[]` back.

**Record:** any copy recorded that shouldn't have been, or skipped with the wrong reason.

## 3. The popup and the hotkey

Have Ghostty or TextEdit focused, on a tiled window.

1. Press ⌃⇧V.
   **Expected:** the popup opens in the middle of that window's screen, with the search field focused. Ghostty's window stays the active one (its title bar doesn't dim), and TeaWM Dev doesn't tile or move the popup.
2. Move the pointer over another window and rest it there.
   **Expected:** the popup stays; hover focus doesn't fire through it.
3. ↓ twice, then ⏎. **Expected:** the popup closes; ⌘V in Ghostty pastes the third item.
4. ⌃⇧V, pick something, ⇧⏎. **Expected:** it's pasted into Ghostty straight away (not ⇧⌘V).
5. ⌃⇧V, ⌘3. **Expected:** the third item goes on the clipboard.
6. ⌃⇧V twice. **Expected:** opens, then closes. Esc and a click elsewhere close it too.
7. Select a long multi-line item, and an image. **Expected:** a preview alongside the list.
8. *Utilities › Clipboard History…* shows ⌃⇧V next to it and opens the popup.
9. In `dev-config.toml`, add `ctrl-shift-v = "true"` under `[keybinds]` and save.
   **Expected:** a problem, `clipboard.hotkey: ⌃⇧V is already bound by keybinds.ctrl-shift-v`. Remove it.

**Record:** where focus went in steps 1–4, and anything that closed the popup unexpectedly.

## 4. Search

With twenty or so items recorded. `search_mode` reloads live.

1. `fuzzy` (your setting): type a few letters spread through one item's text (say `gco` for `git checkout`). **Expected:** it's first, and a better, contiguous match ranks above scattered ones.
2. Set `search_mode = "exact"`. Two words in any order find items containing both; the order stays newest first.
3. Set `search_mode = "regexp"`. `^https?://` finds URLs; a half-typed `(` doesn't empty the list (it falls back to exact). Put `"fuzzy"` back.
4. The source app's name matches too: type `ghostty`.

**Record:** any search that missed what you'd expect, with the mode.

## 5. Pinning and deleting

1. In the popup, ⌘P on an old item. **Expected:** it moves to the top with 📌, and stays pinned after a restart.
2. Set `history_size = 3`, save. **Expected:** `tu clip list` has the pinned item plus the three newest; the rest are gone, from the database too. Put `200` back; they don't return.
3. ⌥⌫ in the popup deletes the selected item.

## 6. CLI

```sh
tu clip help
tu clip list -n 5
tu clip list -s gco --mode fuzzy
tu clip last
tu clip get ID                 # an ID from the list
tu clip select ID --paste      # focus a text field within a second of pressing return
tu clip pin ID; tu clip unpin ID
tu clip pause; tu clip resume
tu clip ignore-next
tu clip delete ID
tu clipboard list -n 1         # the same command
tu clip get 99999              # fails: no item with ID 99999
tu clip list --bogus           # fails, exit code 2
```

**Expected:** each does what `tu clip help` says. Leave `clip clear` for last, if at all: it removes every unpinned item.

## 7. Importing mac-utils' history

Do this once you've decided to bring the history over; skip it to start afresh. mac-utils must be stopped (it is, from section 0). The import keeps `history_size` (200) unpinned items, newest first, counting what sections 1–6 recorded, so the oldest of mac-utils' 200 may be pruned straight away; raise `history_size` in `dev-config.toml` first if you want them all.

1. Note mac-utils' files and their checksums:

   ```sh
   ls -l ~/.local/share/mac-utils/clipboard/
   shasum ~/.local/share/mac-utils/clipboard/history.sqlite*
   ```

2. Import:

   ```sh
   tu clip import-mac-utils
   ```

   **Expected:** something like `imported 200 of 200 items from …/mac-utils/clipboard/history.sqlite (N pinned)`, a line on items already here (those you copied in sections 1–6 that are also in mac-utils' history), perhaps a line on pruning to `history_size`, and `mac-utils' files were only copied; nothing was written to them`.
3. Repeat step 1. **Expected:** the same files, sizes and checksums. No new files there.
4. Open the popup. **Expected:** mac-utils' items, with their dates (in the preview), pins and source apps.
5. Run the import again. **Expected:** `imported 0 of …` (or only what pruning dropped the first time, which is pruned again), everything else skipped as already here.

**Record:** the import's output, and whether the checksums matched.

## 8. Next to mac-utils

TeaUtils Dev is running and recording.

1. Start mac-utils (`launchctl bootstrap …` from section 0).
   **Expected, within 5 s:** `tu status` says `clipboard: off (mac-utils)` and `clipboard db: … (…), closed`, and the `bind ⌃⇧V clipboard.hotkey` line is gone. `lsof .cache/teacup/clipboard/history.sqlite*` prints nothing (the database is closed), and `ls -l .cache/teacup/clipboard/` shows `history.sqlite-wal` at 0 bytes (macOS's SQLite keeps the empty file).
2. Press ⌃⇧V. **Expected:** mac-utils' popup, not teacup's.
3. Copy something new. `tu clip list` fails, pointing at `mac-utils clip`. `tu clip import-mac-utils` fails too. The menu's *Clipboard History…* is greyed out.
4. `mac-utils quit`.
   **Expected, within 5 s:** teacup's history is back, with ⌃⇧V. The copy from step 3 isn't in it; the next copy is.

**Record:** how long each switch took, and anything recorded by both or by neither.

## 9. A working day, then mac-utils back

1. Use TeaUtils Dev's clipboard history for a normal working day, with mac-utils stopped. Note anything you looked for and didn't find, anything recorded that shouldn't have been, and any popup that didn't open or paste.
2. At the end, `tu status | grep clipboard` and `ls -l .cache/teacup/clipboard/`.
3. Ctrl-C TeaUtils Dev, then put mac-utils back:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.nixos.mac-utils.plist
   pgrep -lx MacUtils     # prints it
   ```

   If `bootstrap` says the service is already loaded (section 8 loaded it), run `open -g ~/Applications/MacUtils.app` instead. mac-utils' history is as it was before section 7; anything copied under teacup is only in teacup's.

## What to send back

- Sections 1–2: anything recorded or skipped wrongly, with the `clipboard last` line.
- Section 3: where focus went, and anything odd about the popup next to TeaWM Dev.
- Sections 4–6: any search or command that didn't match **Expected**.
- Section 7: the import's output and whether mac-utils' checksums matched, or that you started afresh.
- Section 8: the switch times, and anything recorded twice or not at all.
- Section 9: the day's misses, and the `clipboard` lines of `tu status`.
