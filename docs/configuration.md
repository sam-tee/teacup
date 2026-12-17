# Configuration

teacup reads one TOML file. Every setting has a default, so the file is optional: with no file, you get the defaults. This page is the full reference.

- [The config file](#the-config-file)
- [Files and directories](#files-and-directories)
- [Key combos](#key-combos)
- [Keys](#keys) and [Keybinds](#keybinds)
- Window manager: [settings](#window-manager), [swipes](#swipes), [keys](#window-manager-keys), [pinning to displays](#pinning-workspaces-to-displays), [rules](#window-rules)
- Utilities: [clipboard history](#clipboard-history), [Caps Lock](#caps-lock), [scrolling](#scrolling), [keyboard cleaner](#keyboard-cleaner), [colour picker](#colour-picker), [sleep suspend](#sleep-suspend)
- [Hotkeys and clashes](#hotkeys-and-clashes)

## The config file

A small config might look like this:

```toml
[keys]
super = "ctrl-cmd"              # super-h now means ⌃⌘H

[keybinds]
super-enter = "open -a Terminal"

[wm]
width_presets = ["1/2", "1"]

[caps_lock]
enabled = true                  # tap for Esc, hold for super
```

**Where it lives:** `~/.config/teacup/config.toml` (or `$XDG_CONFIG_HOME/teacup/config.toml`). All three apps share it.

**Useful commands** (they need no running app):

| Command | What it does |
| --- | --- |
| `teacup config default` | Prints every setting with its default and a comment. A good starting point. |
| `teacup config check [FILE]` | Checks a file and lists any problems; exits 1 if there are some. |
| `teacup config path` | Prints the path of the file in use. |
| `teacup --config FILE …` | Uses another file. `--config` goes before the command. |

`tea-wm` and `tea-utils` have the same commands. Each checks only the sections its app uses, so `teacup config check` is the one that sees everything.

**Changes apply at once.** The app watches the file and reloads it when you save, including when an editor saves by renaming or nix-darwin swaps a symlink. `teacup reload` (or *Reload Config* in the menu) forces it.

**A broken file keeps the last good config.** If a save has a mistake, the app keeps running on the config it had, and shows the problems in `teacup status`, in the menu and once as a notification. If the very first file it reads is broken, it uses the valid parts and defaults for the rest (or plain defaults after a syntax error).

**What counts as a problem:** a syntax error, an unknown section or key, a value of the wrong type or out of range, a bad key combo, an invalid regular expression, or two bindings on the same keys.

## Files and directories

teacup follows the [XDG Base Directory](https://specifications.freedesktop.org/basedir-spec/latest/) convention, not `~/Library`, so everything sits where a dotfiles setup expects it. Each location uses its `XDG_…` variable if that is set to an absolute path, and the usual default if not.

| What | Where (default) | Variable |
| --- | --- | --- |
| Config, shared by all three apps | `~/.config/teacup/config.toml` | `XDG_CONFIG_HOME` |
| Clipboard history, shared by all three apps | `~/.local/share/teacup/clipboard/history.sqlite` | `XDG_DATA_HOME` |
| State, one directory per app: `teacup`, `tea-wm` or `tea-utils` | `~/.local/state/<app>/` | `XDG_STATE_HOME` |

The state directory holds:

- `ctl.sock`, the socket the command line talks to;
- `wm-layout.json`, the window layout, restored at the next start;
- `caps-lock.json`, a note of the Caps Lock mapping, so a crash can't leave Caps Lock broken.

The data and state directories are readable only by you. Logs don't go to a file; they go to the macOS log (see [Troubleshooting › Logs](troubleshooting.md#logs)). The apps themselves live in `~/Applications`, and the command-line tools in `~/.local/bin`.

The app and its command line must agree on these variables. If you set `XDG_STATE_HOME` for one, set it for the other, or the command line won't find the app's socket.

## Key combos

Every key binding is written as modifiers and a key joined by `-`, in the style of [AeroSpace](https://github.com/nikitabobko/AeroSpace):

```
ctrl-cmd-h          ⌃⌘H
super-shift-1       super, plus ⇧, plus 1
super-enter         super, plus Return
```

- **Modifiers:** `ctrl` (or `control`), `alt` (or `opt`, `option`), `shift`, `cmd` (or `command`), and `super`.
- **`super`** is a shorthand for a set of modifiers you choose once in [`[keys]`](#keys). The default is `ctrl-alt-cmd` (⌃⌥⌘). Every default window-manager key uses it.
- **Key names:** `a`–`z`, `0`–`9`, `f1`–`f20`, `enter` (or `return`), `esc` (or `escape`), `tab`, `space`, `backspace` (or `delete`), `forwardDelete`, `left`, `right`, `up`, `down`, `home`, `end`, `pageUp`, `pageDown`, `minus`, `equal`, `comma`, `period`, `slash`, `backslash`, `semicolon`, `quote`, `backtick`, `leftSquareBracket`, `rightSquareBracket`, `sectionSign`, `keypad0`–`keypad9`, `keypadEnter`, `keypadClear`, `keypadDecimalMark`, `keypadPlus`, `keypadMinus`, `keypadMultiply`, `keypadDivide` and `keypadEqual`. Names aren't case-sensitive.
- **Physical keys:** a combo names a key's position on a US (ANSI) keyboard, whatever your keyboard layout.
- **A modifier is required,** except on function keys, so a binding can't take a plain letter away from every app.
- **Only teacup's own keys are caught.** Anything you haven't bound passes through to apps untouched.

## Keys

The `[keys]` table.

| Key | Default | Meaning |
| --- | --- | --- |
| `super` | `"ctrl-alt-cmd"` | The modifiers `super` stands for in every binding: any of `ctrl`, `alt`, `shift` and `cmd`, joined by `-`. |

## Keybinds

The `[keybinds]` table: your own shortcuts that run shell commands. Each entry is a key combo and a command:

```toml
[keybinds]
super-enter = "open -a Terminal"
super-shift-b = 'open -na "Safari" --args --new-window'
```

- **Running:** the command runs with `/bin/sh -c` in your home directory, and teacup doesn't wait for it. Holding the keys runs it once. You can also run one from the menu's *Keybinds* submenu.
- **`PATH`:** apps started at login get a minimal `PATH`, so teacup adds the usual nix and Homebrew directories.
- **Output** (stdout and stderr) goes to the macOS log: `log stream --predicate 'category == "keybinds"'`.
- **Quoting:** a command with double quotes in it goes in single quotes, as above.
- **With TeaWM.app and TeaUtils.app side by side,** TeaUtils.app runs the keybinds, so each runs once. `status` says which app runs them.

None by default.

## Window manager

The `[wm]` table: the window manager. See [Window manager](window-manager.md) for what these mean in practice.

| Key | Default | Meaning |
| --- | --- | --- |
| `enabled` | `true` | Manage windows. With `false`, the app runs without touching them. The menu's *Window Manager On* switch can turn the window manager off until the app quits. |
| `new_column_width` | `"auto"` | Width of new columns. `"auto"`: one column is full width, two are half each, and later ones open at half. A fraction (`"1/2"` or `"0.5"`) gives every new column that width. |
| `width_presets` | `["1/3", "1/2", "2/3"]` | The widths `super-r` steps through, as fractions of the screen. |
| `gaps` | `0` | Points between columns and between stacked windows (0–500). |
| `outer_padding` | `0` | Points around the strip (0–500). |
| `focus_follows_mouse` | `true` | Focus the window under the pointer once it rests there. |
| `hover_delay` | `0.12` | Seconds the pointer must rest before hover focuses (0–5). |
| `mouse_follows_focus` | `"lazy"` | Move the pointer to a window you focus by key or swipe: `"off"`, `"lazy"` (only if the pointer is outside it) or `"always"`. |
| `follow_moved_window` | `true` | `move-to-workspace` and `move-to-display` take you along with the window. |
| `picture_in_picture_rule` | `true` | Picture-in-picture windows float on every workspace. |
| `bitwarden_passkey_rule` | `true` | Bitwarden passkey windows opened by the browser extension (titled `Bitwarden`) float instead of taking a column. |
| `parking_sliver` | `1` | Points of a hidden window left on screen (1–40). macOS needs at least 1. Rarely worth changing. |
| `close_activation_window` | `0.3` | Seconds after a window closes in which an app coming to the front counts as macOS's doing, not yours, so focus stays on the current workspace (0–5). Rarely worth changing. |
| `quit_activation_window` | `1.5` | The same, when the close emptied the workspace and you haven't pressed a key or clicked since, as when an app is slow to quit (0–5; 0 turns it off). Rarely worth changing. |

## Swipes

The `[wm.swipe]` table: trackpad swipes. See [Swipes](window-manager.md#swipes-and-scrolling).

| Key | Default | Meaning |
| --- | --- | --- |
| `fingers` | `3` | Fingers for swipes (3–5). |
| `direction` | `"natural"` | `"natural"`: fingers moving left focus the column to the right, as if dragging the strip. `"reversed"` flips left and right. |
| `skip_empty` | `true` | Swiping up and down (and `workspace-next`/`-prev`) skips empty workspaces. |
| `wrap` | `false` | Going past workspace 9 comes back to 1, and the other way. |
| `preview` | `true` | Show where a swipe will land, in a small overlay, while your fingers move. |

## Window manager keys

The `[wm.bindings]` table changes the window manager's keys. Each entry is a key combo and a [window-manager command](cli.md#window-manager-commands), the same text you'd give `teacup wm`:

```toml
[wm.bindings]
ctrl-1 = "workspace 1"            # adds a binding
super-m = "none"                  # removes a default
super-shift-c = "centre"          # adds another key for centring
```

- An entry **replaces** the default on the same keys. "The same keys" means what the keyboard sends, so with `super = "ctrl-cmd"`, `ctrl-cmd-h` replaces `super-h`.
- `"none"` removes the binding on those keys.
- The defaults are listed in [Window manager › Default keys](window-manager.md#default-keys), and by `teacup config default`.

## Pinning workspaces to displays

The `[wm.pins]` table: with more than one display, it keeps a workspace on a particular display. None by default.

```toml
[wm.pins]
2 = "external"
5 = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
```

- **Keys** are workspace numbers, 1–9.
- **Values** are a display: `"main"` (the one with the menu bar), `"built-in"`, `"external"` (the first display that isn't built in) or a display UUID, as `teacup wm displays` prints it.
- A pinned workspace whose display isn't connected waits on the main display. With one display, pins do nothing.

## Window rules

The `[[wm.rules]]` tables. Rules change how particular windows are handled. Each is a `[[wm.rules]]` table. A rule applies to a window when it first appears, if all the conditions it sets match.

```toml
[[wm.rules]]
bundle = "com.apple.Terminal"
workspace = 3                     # open Terminal on workspace 3

[[wm.rules]]
bundle = "com.apple.systempreferences"
layout = "float"                  # never tile System Settings
```

| Key | Kind | Meaning |
| --- | --- | --- |
| `bundle` | condition | The app's exact bundle ID. `teacup wm windows` shows each window's app; `osascript -e 'id of app "Safari"'` prints an app's ID. |
| `title` | condition | A regular expression, searched for anywhere in the window title. |
| `subrole` | condition | An Accessibility subrole such as `"AXDialog"`. Without it, a rule matches standard windows only. |
| `layout` | action | `"tile"` or `"float"`, overriding teacup's own choice. |
| `sticky` | action | `true` shows the window on every workspace (it floats). |
| `workspace` | action | The window's home workspace, 1–9. |
| `native_fullscreen` | action | `"placeholder"` (the default) keeps an empty column while the window is in native fullscreen; `"ignore"` lets it leave the strip. |

- **Order:** rules apply in order, and a later rule wins field by field.
- **Home workspaces** apply once per window. Moving the window elsewhere afterwards sticks, even across restarts. A new window whose app already has a window on the current workspace stays on the current workspace.

None by default.

## Clipboard history

The `[clipboard]` table. See [Utilities › Clipboard history](utilities.md#clipboard-history).

| Key | Default | Meaning |
| --- | --- | --- |
| `enabled` | `true` | Record copies. With `false`, nothing is recorded and the hotkey is free. |
| `hotkey` | `"ctrl-shift-v"` | Opens or closes the history popup. `""` for none. |
| `history_size` | `200` | Unpinned items kept; the oldest go first (1–100000). Pinned items don't count. |
| `poll_interval` | `0.5` | Seconds between clipboard checks (0.05–10). |
| `store_images` | `true` | Record copied images. |
| `store_files` | `true` | Record copied files (as file references). |
| `max_item_mb` | `20` | Skip any form of a copy larger than this many MB (0.01–1024). |
| `search_mode` | `"exact"` | How the popup matches what you type: `"exact"` (every word as a substring), `"fuzzy"` (fzf-style, best match first) or `"regexp"`. |
| `ignore_apps` | `[]` | Bundle IDs of apps whose copies are never recorded. |
| `ignore_regex` | `[]` | Text matching any of these regular expressions is never recorded, e.g. `['^\d{6}$']` for 2FA codes. |
| `ignore_types` | see below | Clipboard types that mark a copy as private. |

`ignore_types` defaults to the markers that password managers and similar tools put on their copies:

```toml
[clipboard]
ignore_types = [
  "com.agilebits.onepassword",
  "com.typeit4me.clipping",
  "de.petermaurer.TransientPasteboardType",
  "Pasteboard generator type",
  "net.antelle.keeweb",
]
```

The standard [nspasteboard.org](http://nspasteboard.org) transient, concealed and auto-generated markers are always ignored as well, whatever this list says.

## Caps Lock

The `[caps_lock]` table: Caps Lock tap-hold. See [Utilities › Caps Lock tap-hold](utilities.md#caps-lock-tap-hold).

| Key | Default | Meaning |
| --- | --- | --- |
| `enabled` | `false` | Turn Caps Lock into a tap-hold key. |
| `tap` | `"escape"` | The key sent when you tap Caps Lock. It may have modifiers, e.g. `"ctrl-space"`. |
| `hold` | `"super"` | The modifiers held while you hold Caps Lock: `"super"` (whatever `[keys] super` is), or modifiers such as `"ctrl-alt-cmd"`. |
| `timeout_ms` | `200` | Holding longer than this counts as a hold (10–5000). Pressing another key first counts as a hold straight away. |

## Scrolling

The `[scroll]` table.

| Key | Default | Meaning |
| --- | --- | --- |
| `reverse_mouse` | `true` | Mouse wheels scroll the opposite way to macOS's *Natural scrolling* setting. Trackpads and the Magic Mouse are left alone. See [Reverse mouse scroll](utilities.md#reverse-mouse-scroll). |

## Keyboard cleaner

The `[cleaner]` table. See [Utilities › Keyboard cleaner](utilities.md#keyboard-cleaner).

| Key | Default | Meaning |
| --- | --- | --- |
| `timeout` | `60` | Seconds until the keyboard unlocks on its own (5–600). |
| `exit_hold` | `2` | Seconds to hold both ⌘ keys to unlock (0.5–30). |
| `hotkey` | `""` | Starts the cleaner. None by default. |

## Colour picker

The `[colour]` table. See [Utilities › Colour picker](utilities.md#colour-picker).

| Key | Default | Meaning |
| --- | --- | --- |
| `format` | `"hex"` | What `teacup colour` prints: `"hex"`, `"rgb"`, `"hsl"` or `"json"`. The menu and the hotkey always copy hex. |
| `hotkey` | `"ctrl-cmd-p"` | Opens or closes the picker. `""` for none. |

## Sleep suspend

The `[suspend]` table. See [Utilities › Sleep suspend](utilities.md#sleep-suspend).

| Key | Default | Meaning |
| --- | --- | --- |
| `prevent_display_sleep` | `true` | Keep the display awake too. With `false`, only the Mac stays awake and the display may sleep. |
| `hotkey` | `""` | Switches sleep suspend on or off. None by default. |

## Hotkeys and clashes

Every key teacup listens for goes into one table: `[keybinds]`, `[wm.bindings]` (with the defaults) and each utility's `hotkey`. Two entries on the same keys are a problem, which `config check` reports, even when they are written differently (`super-p` and `ctrl-cmd-p` when `super` is ⌃⌘).

With TeaWM.app and TeaUtils.app side by side, neither app sees the other's sections, so only `teacup config check` catches a clash between, say, `[colour] hotkey` and `[wm.bindings]`. The [nix-darwin module](nix-darwin.md) runs that check for you.

The clipboard hotkey is only bound while the history is on, so with `[clipboard] enabled = false` its keys reach other apps. The other hotkeys are bound whenever they're set.
