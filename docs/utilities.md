# Utilities

Six small tools that live in teacup's menu bar menu. They're in Teacup.app and TeaUtils.app (not TeaWM.app), and each is set up in the [config](configuration.md).

| Utility | On by default? | How you use it |
| --- | --- | --- |
| [Clipboard history](#clipboard-history) | Yes | ⌃⇧V, the menu, or `teacup clip` |
| [Caps Lock tap-hold](#caps-lock-tap-hold) | No | Tap Caps Lock for Esc, hold it for `super` |
| [Reverse mouse scroll](#reverse-mouse-scroll) | Yes | Automatic |
| [Keyboard cleaner](#keyboard-cleaner) | When you ask | The menu, or `teacup clean` |
| [Colour picker](#colour-picker) | When you ask | ⌃⌘P, the menu, or `teacup colour` |
| [Sleep suspend](#sleep-suspend) | When you ask | The menu, or `teacup suspend on` |

The menu's *Utilities* section has a switch each for Caps Lock tap-hold, reverse mouse scroll and sleep suspend. These switches last until the app quits; the config is what lasts.

## Clipboard history

teacup remembers what you copy, so you can paste it again later.

**Open the history** with ⌃⇧V (`[clipboard] hotkey`), *Clipboard History…* in the menu, or `teacup clip`. It opens on the screen you're working on, without taking focus from your app.

| In the popup | Does |
| --- | --- |
| Type | Search |
| ↑ / ↓ | Move the selection |
| ⏎, or click | Put the item back on the clipboard, ready for ⌘V |
| ⇧⏎, or ⇧-click | Put it back on the clipboard and paste it into the app you were in |
| ⌘1 … ⌘9 | The same as ⏎, for the first nine items |
| ⌘P | Pin or unpin the item |
| ⌥⌫ | Delete the item |
| Esc | Close |

Long items and images get a preview alongside.

**What's recorded:** text, rich text, HTML, images and files, each up to `max_item_mb` (20 MB). teacup checks the clipboard twice a second. Copying the same thing again moves it to the top rather than adding it twice. The newest 200 unpinned items are kept (`history_size`); pinned items stay until you unpin them.

**Search** has three modes (`search_mode`):

- `exact` (the default): every word you type must appear, in any order. Results stay newest first.
- `fuzzy`: fzf-style matching; the best match comes first.
- `regexp`: a regular expression. While it's half typed and not yet valid, it falls back to exact.

**What isn't recorded:**

- copies that apps mark as private or temporary, as password managers do (`ignore_types`, plus the standard [nspasteboard.org](http://nspasteboard.org) markers);
- copies made in an app listed in `ignore_apps`;
- text matching a pattern in `ignore_regex`, and text that's only whitespace;
- images and files, if `store_images` or `store_files` is off;
- the next copy after *Ignore Next Copy* (or `teacup clip ignore-next`);
- anything while the *Record Clipboard* switch is off (or after `teacup clip pause`), until you switch it back on or the app quits.

**The menu's *Clipboard* section** starts with the **current clipboard item**, the one ⌘V would paste right now. It shows a clipboard icon and the item's title in quotes, cut to 50 characters. Clicking it opens the history.

- If the clipboard holds something the history didn't record (recording was off, *Ignore Next Copy*, an ignore rule, or you've deleted it since), the row reads *Not in the history*.
- If the clipboard is empty, it reads *Clipboard is empty*.

Below it are *Clipboard History…*, the *Record Clipboard* switch and *Ignore Next Copy*. With `[clipboard] enabled = false`, the section is just a greyed-out *Clipboard History…*.

**Pasting** (⇧⏎) needs Accessibility, to send ⌘V to your app. Without it, the item is still put on the clipboard and a message says so.

**Where it's stored:** an SQLite database at `~/.local/share/teacup/clipboard/history.sqlite` (or under `$XDG_DATA_HOME`), readable only by you and shared by all three apps. `teacup clip clear` empties it; see [CLI › Clipboard history](cli.md#clipboard-history).

## Caps Lock tap-hold

Makes Caps Lock useful: **tap** it for Esc, **hold** it for `super`, so Caps Lock + `h` does what `super-h` does. Caps Lock no longer switches capitals on and off.

Turn it on in the config:

```toml
[caps_lock]
enabled = true
tap = "escape"      # the default
hold = "super"      # the default
```

- **Tap or hold?** Holding Caps Lock longer than `timeout_ms` (200 ms) is a hold. So is pressing another key, or clicking, before you let go, so quick chords don't have to wait.
- **Scrolling** while holding Caps Lock carries the modifiers too, so Caps Lock + scroll is `super` + scroll.
- **Accessibility** is needed. Until it's granted, Caps Lock works as normal.
- **How it works:** while it's on, teacup maps Caps Lock to F18 on every keyboard (with macOS's own `hidutil`), then turns F18 into the tap key or the held modifiers. When you switch it off or quit, the mapping comes off, and any Caps Lock mapping you had before (say, Caps Lock → Escape) comes back. If something else changes the mapping, teacup puts its own back within 15 seconds.
- **Not handled:** password fields. While one has focus, macOS hides key presses from teacup (*secure input*), so neither the tap nor the hold works. Key bindings still do, with the real modifier keys.

Don't run another tool that remaps Caps Lock at the same time. More in [Troubleshooting › Caps Lock](troubleshooting.md#caps-lock).

## Reverse mouse scroll

Lets a mouse wheel and a trackpad scroll in different directions. macOS's *Natural scrolling* setting applies to both; with this on, mouse wheels scroll the opposite way and trackpads stay as they are. So you can keep natural scrolling on the trackpad and have traditional scrolling on the mouse.

- Both directions are reversed, including ⇧-scroll.
- A Magic Mouse behaves like a trackpad, so it isn't reversed.
- Logitech mice with smooth scrolling (Logitech Options and Options+) are reversed.
- `super` + scroll in the window manager isn't affected.

It's on by default (`[scroll] reverse_mouse`). The menu's switch, or `teacup scroll off`, turns it off until the app quits.

## Keyboard cleaner

Locks the keyboard so you can wipe it without typing into anything. Start it with *Keyboard Cleaner* in the menu, `teacup clean`, or a hotkey you set in `[cleaner] hotkey`.

While it's on, every key is ignored, including modifiers and media and brightness keys. (Touch ID and the power key can't be blocked.) It ends when you:

- hold **both ⌘ keys** for 2 seconds (`exit_hold`);
- click **Unlock** on screen (the mouse keeps working); or
- wait for the timeout: 60 seconds by default (`timeout`), or `teacup clean --timeout SECONDS`.

`teacup clean` waits until the keyboard unlocks, then says how: `unlocked (keys)`, `(button)` or `(timeout)`.

## Colour picker

Picks a colour from anywhere on screen. Press ⌃⌘P (`[colour] hotkey`), choose *Colour Picker* in the menu, or run `teacup colour`. A magnifying loupe follows the pointer, showing the colour under it and its hex value.

| Key | Does |
| --- | --- |
| Click, ⏎ or Space | Pick the colour |
| Esc, right-click, or the hotkey again | Cancel |
| Scroll, `+` / `-` | Zoom in and out |
| Arrow keys (with ⇧: ten at a time) | Move by one point |

- **From the menu or the hotkey,** the colour is copied as hex and shown briefly next to the pointer.
- **From the command line,** it's printed and copied in `[colour] format` (hex, rgb, hsl or json). `teacup colour --at X,Y` samples one point without the loupe. See [CLI › Utilities](cli.md#utilities).
- **Screen Recording** permission is needed, and teacup never asks for it itself: add the app in System Settings › Privacy & Security › Screen & System Audio Recording. Until then, the menu shows *Grant Screen Recording…*, which opens that page. macOS may ask you to quit and reopen the app afterwards.

## Sleep suspend

Keeps your Mac awake, as `caffeinate` does. Switch it on with *Suspend Sleep* in the menu, `teacup suspend on`, or a hotkey you set in `[suspend] hotkey`.

- By default it keeps the display awake too. With `[suspend] prevent_display_sleep = false`, only the Mac stays awake and the display may sleep.
- While it's on, steam rises from the cup in the menubar.
- It's off every time the app starts, and lets go when switched off or when the app quits.
- `pmset -g assertions` shows it as `teacup: sleep suspended`.
