# teacup

A macOS menubar app made of two independent feature sets:

- **tea-wm:** a scrolling tiling window manager, with niri-style columns on a horizontal strip and fixed numbered workspaces.
- **utilities:** the tools from mac-utils: clipboard history, Caps Lock tap-hold, reverse mouse scroll, colour picker, sleep suspend and keyboard cleaner.

**Status:** roadmap step 6, last batch built. The window manager works on one monitor (steps 3 and 4; multiple monitors are deferred). The utilities do everything mac-utils did: the input-level tools (hand-tested with [docs/testing-stage-6.md](docs/testing-stage-6.md)), clipboard history ([docs/testing-stage-6b.md](docs/testing-stage-6b.md)), and the colour picker, sleep suspend and launcher keybinds ([docs/testing-stage-6c.md](docs/testing-stage-6c.md)), the last two still to be hand-tested. [docs/dendrix.md](docs/dendrix.md) is the switch from mac-utils and Paneru. See [docs/design.md](docs/design.md) for the design and [docs/roadmap.md](docs/roadmap.md) for the order it's built in.

## The three apps

One repo builds three apps. Each is a thin executable that wires up a different set of modules.

| App | Modules | CLI | Bundle ID |
| --- | --- | --- | --- |
| `Teacup.app` | window manager + utilities | `teacup` | `party.samtee.Teacup` |
| `TeaWM.app` | window manager | `tea-wm` | `party.samtee.TeaWM` |
| `TeaUtils.app` | utilities | `tea-utils` | `party.samtee.TeaUtils` |

- **Side by side:** `TeaWM.app` and `TeaUtils.app` can run together, each with its own control socket and Accessibility grant.
- **No double running:** an app refuses to start if another running teacup app already provides one of its modules. So `Teacup.app` won't start next to either split app, and two copies of the same module never run at once. Dev builds count too.
  - **How it checks:** at launch it asks LaunchServices (`NSRunningApplication`) for every known teacup bundle ID, installed and `.dev`, and compares their modules with its own.
  - **Why not a lock:** a check by ID needs no shared lock file or socket between the apps, so a stale one can't block a start.
  - **When it refuses:** it logs the reason and exits. Started from a terminal, it prints the reason; otherwise it shows an alert, because an app started at login has nowhere else to say why it isn't there.

## Install

```sh
nix run .#install          # Teacup.app
nix run .#install-wm       # TeaWM.app
nix run .#install-utils    # TeaUtils.app
```

Each one builds the app with nix, then:

1. signs it with your first *Apple Development* identity (override with `TEACUP_SIGN_IDENTITY`);
2. installs it to `~/Applications/<App>.app`;
3. links the CLI to `~/.local/bin/<cli>` (`TEACUP_BIN_DIR` overrides it; set it to `""` to skip);
4. starts the app, unless another teacup app already provides the same module.

Signing with a stable identity at a fixed path lets macOS keep the Accessibility grant across rebuilds. That's why signing happens outside the nix build: the build can't reach the keychain.

`nix run . -- status` runs the `teacup` CLI straight from the nix store; `nix run .#tea-wm -- status` and `nix run .#tea-utils -- status` do the same for the split apps. The CLI never starts the app.

### nix-darwin

```nix
# flake inputs
teacup.url = "git+ssh://forgejo@git.samtee.uk/Cuppa/teacup.git";

# darwin configuration
imports = [inputs.teacup.darwinModules.default];
services.teacup = {
  enable = true;
  # wm.enable = true;
  # utils.enable = true;
  # split = false;               # true: TeaWM.app + TeaUtils.app instead of Teacup.app
  # user = "sam";                # default: system.primaryUser
  # signingIdentity = "Apple Development: …";
  # launchAtLogin = true;
  settings = {                   # written to ~/.config/teacup/config.toml
    keys.super = "ctrl-cmd";     # default "ctrl-alt-cmd"
    keybinds = {
      super-enter = "open -a Ghostty";
      super-t = ''open -a "T3 Code (Beta)"'';
    };
    wm = {
      width_presets = ["1/2"];
      bindings.ctrl-1 = "workspace 1";
      rules = [{ bundle = "com.mitchellh.ghostty"; layout = "tile"; workspace = 3; }];
    };
    clipboard.search_mode = "fuzzy";   # hotkey defaults to "ctrl-shift-v"
    caps_lock = { enabled = true; tap = "escape"; hold = "super"; };
    # scroll.reverse_mouse = true;
    # cleaner = { timeout = 60; exit_hold = 2; hotkey = ""; };
    # colour = { format = "hex"; hotkey = "ctrl-cmd-p"; };
    # suspend = { prevent_display_sleep = true; hotkey = ""; };
  };
};
```

[docs/dendrix.md](docs/dendrix.md) has a complete module, mapped from mac-utils' and Paneru's settings.

- **Which apps:** both modules on gives `Teacup.app`, and `split = true` gives the two separate apps. With one module off, you get that module's app.
- **Install:** activation runs the signed install for each chosen app, as `user`, in their login session. Apps no longer chosen are quit first.
- **CLI:** only the CLIs go on `PATH`.
- **Settings:** every section is typed, with the app's defaults: TeaKit's keys (`keys.super`, and `keybinds` as attrs of strings), the window manager (`wm.*`, `wm.swipe.*`, `wm.bindings` as attrs of command strings, and `wm.rules`, a list of submodules whose unset fields are left out of the TOML) and the utilities (`clipboard.*`, `caps_lock.*`, `scroll.reverse_mouse`, `cleaner.*`, `colour.*`, `suspend.*`). mac-utils' `hotkeys.<name>` is `<name>.hotkey`.
- **Checked at build time:** the generated TOML is run through `<cli> config check` for each chosen app, so a bad combo, an unknown key or two bindings on the same keys fails `darwin-rebuild` rather than showing up later as a problem in the running app. With `split = true` it's also run through `teacup config check`, which reads both modules' sections: neither split app sees the other's keys, so only that check catches, say, `colour.hotkey` on a key `wm.bindings` uses. `services.teacup.configFile` is the checked file.
- **Reloading:** the config is a symlink into the store. Each rebuild swaps the link and the running apps reload it.

## Config

One TOML file, `~/.config/teacup/config.toml`, shared by all three apps. `--config FILE` (before the command) uses another file. `teacup config default` prints the defaults.

```toml
[keys]
super = "ctrl-cmd"             # what `super` means in every binding

[keybinds]                     # shell commands
super-enter = "open -a Ghostty"
super-shift-b = 'open -na "Helium" --args --new-window'
```

- **Combos** are AeroSpace-style: modifiers (`ctrl`, `alt`/`opt`, `shift`, `cmd`, `super`) and a key, joined by `-`. Key names include `a`–`z`, `0`–`9`, `f1`–`f20`, `enter`, `esc`, `tab`, `space`, `backspace`, `left`/`right`/`up`/`down`, `minus`, `equal`, `comma`, `period`, `slash`, `backslash`, `semicolon`, `quote`, `backtick`, `leftSquareBracket`, `pageUp`, `home`, `keypad1` and so on. Keys are physical positions (ANSI layout), whatever the keyboard layout. A binding needs a modifier unless it's a function key.
- **`super`** is defined once, in `[keys]`, as any non-empty set of modifiers (default `ctrl-alt-cmd`). A combo can add others to it: `super-shift-1`.
- **Module ownership:** TeaKit owns `[keys]` and `[keybinds]`; every other section belongs to a module, which validates it. An app skips the sections of modules it doesn't contain, so `TeaWM.app` doesn't judge `[caps_lock]`. A section nobody owns, or an unknown key in a known one, is a problem.
- **Problems** are: syntax errors, unknown sections and keys, wrong types, bad combos, and two bindings on the same keys (including `super-h` against `ctrl-cmd-h`, and across modules). A split app only sees its own modules' keys, so a clash between a utility's hotkey and the WM's bindings shows in `teacup config check` (and the nix build), not in `tea-utils config check`.
- **Live reload:** the app watches the file, its directory and, if it's a symlink, the target and the target's directory, so in-place edits, editors that save by renaming, and nix-darwin swapping the link are all seen. `reload` forces it.
- **A broken file keeps the last good config.** The problems are shown in `status`, in the menu, and as a notification, and nothing you had working stops working. Before any good config has been loaded (a first launch with a broken file), the valid parts are used with defaults for the rest, or plain defaults after a syntax error. A missing file is the defaults.

### `[keybinds]`

Each entry runs its command with `/bin/sh -c`, not waited for, in your home directory. It gets the app's environment, plus the usual nix and Homebrew directories on `PATH`, since apps started by launchd get a bare one. Its output, stdout and stderr, goes to the log under the `keybinds` category: `/usr/bin/log stream --predicate 'category == "keybinds"'`. Holding the keys down runs it once. Clicking one in the menu's *Keybinds* submenu runs it too.

- **Quoting:** names are bare TOML keys (`super-enter`), and a command with double quotes in goes in single quotes (`super-t = 'open -a "T3 Code (Beta)"'`); nix-darwin writes the same as `"open -a \"T3 Code (Beta)\""`. `enter` is `return`.
- **Which app runs them:** keybinds live in TeaKit, so `Teacup.app`, `TeaUtils.app` and a lone `TeaWM.app` run them. In the split pair, `TeaUtils.app` does, and `TeaWM.app` leaves them alone while a `TeaUtils.app` of the same kind (installed or dev) runs; it looks whenever a teacup app launches or quits, and every 5 s. `TeaUtils.app` needs its own Accessibility grant for them: until it has one, nobody runs them. `status` says which (`keybinds: 5 keybinds, run by TeaUtils (pid …), not here`), and TeaWM's *Keybinds* submenu says whose keys they are.

## Input

Each app has two event taps that modules register with (design 2.2): a session-level tap on its own thread for key bindings, the pointer and the scroll rewriter, and a HID-level tap on the main run loop for trackpad gestures and the scrolling the window manager swallows. The utilities add two HID taps of their own: Caps Lock's, and the keyboard cleaner's while it's on.

- **The gesture tap only when wanted:** the HID gesture tap and the trackpad (MultitouchSupport), with their rebuilds after wake, re-attaches and health checks, run only while some module subscribes to gestures and scrolling, which is the window manager while it runs. `TeaUtils.app` has neither: its `status` says `tap enabled; no gesture tap (nothing subscribes)` and `gestures: off: …`. Reverse mouse scroll doesn't need them; it's on the session tap.

- **Order:** HID taps first (Caps Lock adds its modifiers, then the WM's gesture tap, appended last, swallows swipe scrolling and `super` + scroll), then the session tap (key bindings, then reverse mouse scroll). So the WM sees Caps Lock's modifiers, and always sees scroll deltas as macOS made them, whether the WM and the utilities are in one app or two.

- **Only teacup's own keys are swallowed.** A key event is held back only if its keyDown matches a registered binding, and then so is its keyUp (even if you let go of the modifiers first). Everything else passes through untouched. Spike 1 found that a swallowing tap stops events before Carbon hotkeys are matched, so anything more would break other apps' hotkeys, mac-utils' among them.
- **Matching** looks up the keycode and the ctrl, alt, shift and cmd flags. Caps lock, fn and numeric-pad flags are ignored, so arrow keys and caps lock don't stop a binding matching.
- **Actions** run on the main thread, never in the tap's callback.
- **Self-healing:** when macOS disables the tap (for a timeout or user input), it's re-enabled at once. A check every 15 s, and after wake, catches a tap that died silently. `status` shows the counters: events, swallowed, re-enables.
- **Gestures and scrolling** are handed to modules as plain samples (finger count, touch positions, scroll deltas and phases, modifiers). A module says up front which ones other apps shouldn't see. TeaKit also has a swipe recogniser for three-finger swipes, which the window manager uses.
- **Scroll rewriter:** one module (the utilities) can flip scroll events' axes before apps see them. It runs on the session tap's thread, so scrolling never waits for the main thread, and TeaKit flips all three forms of each delta (lines, fixed-point, points).
- **Pointer:** a module can also ask for mouse moves and left mouse-downs. They always pass through. Moves are throttled on the tap's thread to about 60 a second, always ending with the latest position. Clicks are delivered at once, in order with everything else, so a click reaches the window manager before the focus change it causes.

## Window manager

A scrolling tiling window manager in the style of niri. Each of nine fixed workspaces is a horizontal strip of columns; a column usually holds one window. The pure layout model is `TeaWMCore` ([docs/wm-core.md](docs/wm-core.md)); `TeaWM` drives real windows through Accessibility.

- **Workspaces** are fake: everything stays in one macOS Space. Windows of hidden workspaces are parked in the bottom-right corner with 1 pt showing, and columns scrolled out of view sit at the left or right edge as a 1 pt sliver. Switching is instant.
- **Hybrid widths** (`new_column_width = "auto"`): one column is full width, two are half each, later ones open at half. Widths you set yourself are never changed.
- **New windows** open right of the focused column and take focus. Dialogs, sheets, panels and fixed-size windows float. Picture-in-picture floats on every workspace.
- **Native fullscreen** (video in Helium, the green button) keeps the window's column as an empty slot. Focusing the slot or switching to its workspace brings the fullscreen Space back, and the menu lists fullscreen windows so they're never lost.
- **Native tabs** (Finder) are one column. Switching tabs keeps it, and a tab dragged out gets its own column.
- **Minimised and hidden** windows leave the strip and come back where they were.
- **Quitting, or turning the WM off,** moves every window back on screen. The layout is saved to `$XDG_STATE_HOME/<cli>/wm-layout.json` (about a second after each change) and restored at the next start, matched by window ID and process ID.
- **Focus changes from outside** (⌘-Tab, the Dock, `open -a`) switch to the window's workspace. After you close a window, focus stays on the current workspace even when macOS activates an app elsewhere.

### Keys and gestures

The default bindings, all on `super` (design 4.1):

| Key | Action |
| --- | --- |
| `super-h/j/k/l` | Focus left, down, up, right (down and up within a stacked column) |
| `super-shift-h/j/k/l` | Move the column left or right, or the window down or up in its column |
| `super-m` | Centre the column |
| `super-r` | Cycle the width presets |
| `super-f` / `super-shift-f` | Full width / fill the screen, on or off |
| `super-v` | Floating on or off |
| `super-period` / `super-comma` | Pull the next column's window into this column / pop it out |
| `super-backtick` | Previous workspace |
| `super-1…9` / `super-shift-1…9` | Switch to a workspace / move the window there and follow |

- **Swipes:** three fingers left or right move focus one column per swipe. The direction is Paneru's natural one: fingers left focus the column to the **right**. `[wm.swipe] direction = "reversed"` flips left and right. Three fingers up and down go to the next and previous workspace, skipping empty ones and stopping at the ends. The swipe's gesture events are swallowed, so the app under the pointer doesn't see them.
- **`super` + scroll:** sideways moves focus, up and down switch workspace, one step per wheel notch or per trackpad scroll gesture. Scrolls without `super` pass through.
- **Focus follows mouse:** resting the pointer on a fully visible window for `hover_delay` (0.12 s) focuses it. Slivers, partly visible columns and parked windows are ignored, and so is any window covered by something else there: a menu, the revealed menu bar, the Dock, Spotlight, a notification.
- **Mouse follows focus** (`lazy`): focusing by key, swipe or from outside moves the pointer to the window's centre, unless it's already inside. A warp never sets off hover focus.
- **Clicking** a partly visible column focuses it and scrolls it into view.

### Config

```toml
[wm]
enabled = true
new_column_width = "auto"      # or "1/2", "1/3", ...
width_presets = ["1/2"]
gaps = 0
outer_padding = 0
focus_follows_mouse = true
hover_delay = 0.12
mouse_follows_focus = "lazy"   # "off" | "lazy" | "always"
follow_moved_window = true
picture_in_picture_rule = true

[wm.swipe]
fingers = 3
direction = "natural"          # or "reversed"
skip_empty = true
wrap = false

[wm.bindings]                  # commands as for `wm …`; "none" removes a default
ctrl-1 = "workspace 1"
ctrl-shift-1 = "move-to-workspace 1"

[[wm.rules]]                   # in order; later rules win field by field
bundle = "com.mitchellh.ghostty"
title = "regex"                # optional, searched anywhere in the title
layout = "tile"                # or "float"
workspace = 3                  # home workspace, once per window
# subrole = "AXDialog"         # unset: standard windows only
# sticky = true                # on every workspace
# native_fullscreen = "ignore" # or "placeholder" (the default)
```

- **Bindings** replace the default on the same keys, compared by what the keyboard sends, so `ctrl-cmd-h` replaces `super-h` when `super` is ⌃⌘.
- **Rules** run once, when a window first appears. A home workspace never drags a window back after you move it, even across restarts. A window whose app already has one on the current workspace stays there.
- **`config check`** validates every key, combo, command string and regular expression. `teacup config default` prints all of them with comments.
- **Live reload:** changes apply at once. Existing column widths are kept.

### macOS settings

`status`, the menu and a start-up notification warn about each of these. The checks run at start and after wake.

- **"Displays have separate Spaces"** must be **on** (System Settings › Desktop & Dock, the macOS default). Changing it needs a log-out.
- **Edge-drag tiling** should be **off** (Desktop & Dock › "Drag windows to screen edges to tile"), or macOS tiles windows teacup is placing. dendrix sets `EnableTilingByEdgeDrag = false`.
- **Three-finger swipes** should be **off** in both trackpad domains (Trackpad › More Gestures), or macOS's swipes fire as well as teacup's. dendrix sets the four `TrackpadThreeFinger*SwipeGesture` keys to 0.
- **Another window manager** (Paneru, AeroSpace, yabai, Amethyst): teacup's WM doesn't start while one runs, but the app keeps running. It looks again after wake, when an app quits, and when you use the menu's switch.
- **Menu bar and Dock:** with both hidden, windows use the full screen height. Showing either re-tiles into the visible frame.

### Menu

The WM's section shows the current workspace and focused window, lists windows in native fullscreen (click to bring one back), and has *Rescue All Windows* and a *Window Manager On* switch. The switch lasts until the app quits and writes nothing; `[wm] enabled` is what persists. The menubar icon shows the current workspace number.

## Utilities

The tools from mac-utils, rebuilt on TeaKit. The menu's *Utilities* section has a switch for Caps Lock, one for reverse scroll and one to suspend sleep (for the session only; the config is what lasts), *Colour Picker* (and *Grant Screen Recording…* until it is), *Keyboard Cleaner*, *Clipboard History…* (each with its hotkey), a *Record Clipboard* switch and *Ignore Next Copy*.

### Not next to mac-utils

While mac-utils runs (process `MacUtils`), none of the utilities run, and `status`, the menu and a notification say so. Both would remap Caps Lock, with the same F18 entry, both would reverse the wheel, which cancels out, and both would record every copy. The clipboard history then doesn't poll and its database is closed, no hotkey is bound (so `ctrl-shift-v` and `ctrl-cmd-p` reach mac-utils'), an open colour picker closes, and sleep suspend lets go of its assertion until mac-utils quits. teacup looks when an app launches or quits and every 5 s, and starts the utilities within 5 s of mac-utils quitting.

- **The Caps Lock mapping is left alone** while mac-utils runs: not touched at start, at quit, or from a record a crash left. If mac-utils starts while teacup's Caps Lock is on, teacup stops its tap and leaves the mapping in place, because mac-utils has already taken over that same entry; taking it off would break mac-utils' Caps Lock.
- The window manager doesn't mind mac-utils: `TeaWM.app` runs next to it, as it has since step 3.

### Clipboard history

mac-utils' clipboard history. Every `poll_interval` (0.5 s) it looks at the clipboard, and records a new copy: text, rich text, HTML, images and files, each up to `max_item_mb`. Copying the same thing again moves it to the top rather than adding it twice. `history_size` (200) unpinned items are kept, the oldest going first; pinned ones stay and don't count.

- **The popup:** `hotkey` (`ctrl-shift-v`), *Clipboard History…* or `clip show` opens it on the screen you're working on, without taking focus from your app. Type to search, ↑/↓ to move, ⏎ or a click to put an item back on the clipboard, ⇧⏎ or ⇧-click to paste it into the app you were in, ⌘1–9 for the first nine, ⌘P to pin, ⌥⌫ to delete, esc to close. Long items and images get a preview alongside.
- **Search** (`search_mode`): `exact` needs every word as a substring, in history order; `fuzzy` matches like fzf and puts the best match first; `regexp` takes a regular expression (`^` and `$` match at line ends), and a half-typed one falls back to exact.
- **Not recorded:** copies marked private or transient (the nspasteboard.org types, and `ignore_types`: 1Password and the like), copies made in an app in `ignore_apps`, text matching `ignore_regex`, text that's only whitespace, and images or files with `store_images` or `store_files` off. *Ignore Next Copy* (or `clip ignore-next`) skips one; the *Record Clipboard* switch (or `clip pause`) stops recording until you switch it back or the app quits. `status` says when the last copy was recorded or skipped, and why, never what it was.
- **Pasting** needs Accessibility (to send ⌘V). Without it the item is still copied, and a message says so.
- **Storage:** `$XDG_DATA_HOME/teacup/clipboard/history.sqlite` (`~/.local/share/teacup/…`, the dev run's under the checkout's `.cache/teacup/`), owner-only, with `secure_delete` on, shared by the three apps. It's SQLite, the one macOS ships.
- **mac-utils' history:** `clip import-mac-utils [PATH]` brings it over, once you ask and never otherwise. Quit mac-utils first. It copies mac-utils' database (and its `-wal` and `-shm`) into a private temporary directory and reads the copy, so mac-utils' files are never opened, locked or changed. Items already here are skipped; dates, copy counts and pins come along; then `history_size` applies as after any copy. It prints what it did.

Not ported from mac-utils: the optional second menubar icon showing the last copy (`clip menubar`), and the menu's last-copy row and *Clear History* (`clip clear` remains).

### Caps Lock tap-hold

Off by default. With `[caps_lock] enabled = true`, Caps Lock becomes:

- **Tap:** Esc (`tap`).
- **Hold:** `super` (`hold`) for as long as it's held, so `super-h` and the rest work from Caps Lock.

Holding it longer than `timeout_ms` (200) counts as a hold, and so does pressing any other key or mouse button first, so fast chords don't wait. Scrolling while it's held carries the modifiers too, as a real modifier key would, so Caps Lock + wheel is `super` + scroll. Caps Lock itself no longer toggles.

How it works, as in mac-utils:

1. Once its event tap is running, it maps Caps Lock to F18 on every keyboard: the HID `UserKeyMapping` property. Other mappings are kept. It's written by running `/usr/bin/hidutil property --set` for each keyboard, because from macOS 27 an app can't set it directly (it needs a private entitlement that hidutil has), and read back afterwards: if no keyboard took it, `status` says `inactive (…)` with the reason, and it keeps trying.
2. A HID event tap on its own thread turns F18 into the tap key, or adds the hold modifiers to every key, click and scroll until release. It runs before the input centre's taps, so the window manager sees the modifiers.

The mapping, in more detail:

- **What it replaces comes back.** A Caps Lock mapping that was there before (nix-darwin's `remapCapsLockToEscape` puts Caps Lock → Escape on every keyboard) is remembered per keyboard and put back when teacup's comes off. mac-utils didn't do this.
- **Comes off** when Caps Lock is switched off, from the config or the menu, and when the app quits. Only the entry teacup made is removed.
- **Crashes:** the mapping outlives a crash, so it's recorded in `$XDG_STATE_HOME/<cli>/caps-lock.json`. The next start takes it over, or takes it off if Caps Lock is now off. Until then, Caps Lock does nothing.
- **Kept on:** it's put back when a keyboard connects, after wake, and by a check every 15 s, which also catches nix-darwin's activation overwriting it. The same check retries a mapping that didn't take, and the log says when it's missing and can't be put back.
- **Accessibility:** needed for the tap. Until it's granted, the mapping stays off (a crash's leftover is taken off too) and Caps Lock works normally. It's never prompted for.
- **Seeing it:** `hidutil property --get UserKeyMapping` prints it in decimal: `HIDKeyboardModifierMappingSrc = 30064771129` (Caps Lock) with `HIDKeyboardModifierMappingDst = 30064771181` (F18). Escape is `30064771113`.

Not handled: password fields with secure input on may not see the modifiers.

### Reverse mouse scroll

On by default (`[scroll] reverse_mouse`, as mac-utils was). Mouse wheels scroll the opposite way to macOS's *Natural scrolling* setting, and trackpads stay as they are, so you can keep natural scrolling on the trackpad and traditional scrolling on a mouse. Both axes are reversed, including ⇧-scroll.

- **How it decides:** trackpads send gesture and momentum phases and a scroll count; a wheel doesn't, so events without them are reversed. Their line, fixed-point and pixel deltas are all negated, because apps read different ones. The "continuous" flag isn't used: high-resolution wheels set it.
- **Logitech smooth scrolling:** Logitech Options and Options+ post phased events of their own. Events posted by their agents (`LogiMgrDaemon`, `logioptionsplus_agent`) count as a mouse and are reversed. Not tested here: no Logitech mouse.
- **Not reversed:** the Magic Mouse, which sends phases like a trackpad.
- **The window manager isn't affected:** reversing happens in the session tap, after the WM has taken `super` + scroll, so `super` + wheel goes the same way with it on or off.
- **Menu and CLI:** the switch and `scroll on|off|toggle` override the config until the app quits.

### Keyboard cleaner

*Keyboard Cleaner* in the menu, or `clean [--timeout SECONDS]`, swallows every key, including modifiers and media and brightness keys, until you:

- hold **both ⌘ keys** for `exit_hold` seconds (2);
- click **Unlock** on screen (the mouse keeps working); or
- wait for the timeout (`timeout`, 60 s; 5–600 s allowed).

The timeout runs on its own, separate from the overlay, so the keyboard always comes back. Touch ID and the power key can't be blocked. It's a mode of its own with its own HID tap, created when cleaning starts and removed when it ends; the input centre's rule of swallowing only teacup's own keys doesn't apply to it. A held Caps Lock is let go first, so its modifiers can't stick. `clean` waits until it unlocks and prints how: `unlocked (keys)`, `(button)` or `(timeout)`.

### Colour picker

mac-utils' colour picker. *Colour Picker* in the menu, `hotkey` (`ctrl-cmd-p`, which is `super-p` with `super = "ctrl-cmd"`) or `colour` opens a loupe that follows the pointer, with a ring in the colour under it and its hex value below.

| Key | |
| --- | --- |
| Click, ⏎ or space | Pick the colour |
| Esc, right-click, or the hotkey again | Cancel |
| Scroll, `+` / `-` | Zoom |
| Arrows (⇧ for ten) | Move one point |

- **The menu and the hotkey** copy the colour as hex and show it next to the pointer with a swatch. **`colour`** prints it in `--format` (default `[colour] format`: `hex`, `rgb`, `hsl` or `json`) and copies it unless `--no-copy`; Ctrl-C in the terminal closes the picker.
- **`colour --at X,Y`** samples one point with no picker (screen points from the top-left corner), and copies only with `--copy`.
- **Screen Recording** is needed, and never asked for (see Permissions). Without it a pick says how to grant it, and a warning stays until it's granted.
- Your own windows are left out of the capture, so the loupe never samples itself.

### Sleep suspend

*Suspend Sleep* in the menu, `suspend on|off|toggle` or `[suspend] hotkey` (none by default) keeps the Mac awake with an IOKit power assertion, as `caffeinate` does: `PreventUserIdleDisplaySleep`, or `PreventUserIdleSystemSleep` with `prevent_display_sleep = false` (the display may then sleep). It's off at every start, as in mac-utils, and let go when switched off or the app quits. `pmset -g assertions` lists it as `teacup: sleep suspended`. teacup never runs `pmset` itself.

### Config

```toml
[clipboard]
enabled = true
hotkey = "ctrl-shift-v"        # opens the popup; "" for none
history_size = 200             # unpinned items kept (1–100000)
poll_interval = 0.5            # seconds between clipboard checks
store_images = true
store_files = true
max_item_mb = 20               # skip representations larger than this
search_mode = "exact"          # exact, fuzzy or regexp; your setup uses fuzzy
ignore_apps = []               # bundle IDs, e.g. ["com.1password.1password"]
ignore_regex = []              # e.g. ['^\d{6}$'] to skip 2FA codes; an invalid one is a problem
ignore_types = [               # the nspasteboard.org markers are always ignored too
  "com.agilebits.onepassword",
  "com.typeit4me.clipping",
  "de.petermaurer.TransientPasteboardType",
  "Pasteboard generator type",
  "net.antelle.keeweb",
]

[caps_lock]
enabled = false                # true to turn it on
tap = "escape"                 # sent on tap; may have modifiers, e.g. "ctrl-space"
hold = "super"                 # held while held: super, or modifiers such as "ctrl-alt-cmd"
timeout_ms = 200

[scroll]
reverse_mouse = true

[cleaner]
timeout = 60                   # seconds, 5–600
exit_hold = 2                  # seconds to hold both ⌘ keys
hotkey = ""                    # starts cleaning; none by default

[colour]
format = "hex"                 # what `colour` prints: hex, rgb, hsl or json
hotkey = "ctrl-cmd-p"          # opens the picker; "" for none

[suspend]
prevent_display_sleep = true   # false: only the Mac stays awake
hotkey = ""                    # switches it; none by default
```

`hold = "super"` follows `[keys] super`, so with `super = "ctrl-cmd"` Caps Lock holds ⌃⌘.

**Hotkeys:** mac-utils' `[hotkeys]` entries, each moved into its utility's section: `clipboard`, `colour`, `suspend` and `cleaner` each have a `hotkey`, with mac-utils' defaults (`ctrl-shift-v`, `ctrl-cmd-p`, none, none). TeaKit has no `[hotkeys]`, and each module keeps its keys in its section, as the WM does with `[wm.bindings]`. They're key bindings like any other, matched by the input centre, so `config check` reports one if `[keybinds]`, another hotkey or the WM already has the same keys, and each shows in `status` as `<section>.hotkey`. They're bound only while mac-utils isn't running, and the clipboard's only while the history records. The colour picker's default misses every WM default binding, whatever `super` is.

## Warnings and notifications

Problems with the config, and warnings such as missing Accessibility, are shown in `status` and in the menu. Because the menu bar may be hidden, each new one is also posted **once per launch** as a notification. Permission to post is asked for the first time there's something to post, not at launch. If it's refused, `status` and the menu still have everything.

## Permissions

Each app needs **Accessibility** (System Settings › Privacy & Security › Accessibility). The window manager uses it to read and move windows and for its event taps; the utilities use it for theirs (Caps Lock, reverse scroll and the hotkeys through the input centre, the cleaner) and to paste from the clipboard history. Writing the Caps Lock mapping needs no permission of its own: `/usr/bin/hidutil` does it. Input Monitoring shouldn't be needed either: every tap here may change events, which Accessibility covers, and mac-utils' identical taps needed only Accessibility.

The utilities' colour picker also needs **Screen Recording** (Privacy & Security › Screen & System Audio Recording). It's never asked for either: teacup only checks it, so the app may not be listed until you add it with the + button. `status` says whether it's granted, and the menu has *Grant Screen Recording…* until it is, which opens that pane. macOS may ask you to quit and reopen the app before the grant takes effect.

- **Separate grants:** each app gets its own grant, and so does each dev build.
- **Checking:** `status` reports whether it's granted, and the menu offers *Grant Accessibility…* until it is.
- **Never prompted for:** without it, the app doesn't ask. Its key bindings are off, `status` and the menu say so, and it checks every 3 s. Once you grant it, the event tap is installed and the window manager starts, with no restart needed.
- **Nothing else:** the window manager needs no Screen Recording (window titles come from Accessibility), and SIP stays on.

## CLI

```sh
teacup status [--json]        # app, modules, Accessibility, config, input tap, bindings, warnings
teacup reload                 # read the config again now; exits 1 if it has problems
teacup quit
teacup config check [FILE]    # validate a config; exits 1 and lists problems
teacup config path            # the config file in use
teacup config default         # the defaults as TOML
teacup help
```

`tea-wm` and `tea-utils` accept the same commands. Modules add their own (`wm …` and the utilities' commands below). A command for a module the app doesn't contain fails and names the app that has it: `tea-utils wm` says to use `teacup` or `tea-wm`.

### `wm`

```sh
teacup wm focus left           # every action, as in [wm.bindings]
teacup wm workspace 3
teacup wm move-to-workspace 4
teacup wm toggle-float
teacup wm windows [--json]     # managed windows: workspace, layout, column, flags, target frame
teacup wm workspaces [--json]  # each workspace's columns, floating and minimised windows
teacup wm state --json         # everything, including the saved layout
teacup wm rescue               # every window on screen; keeps running
teacup wm reapply              # send every window its frame again
teacup wm help                 # every command
```

Commands fail with a clear message when the app isn't running or the WM is off, and say why it's off (config, menu, another WM, Accessibility). A mistyped command suggests the nearest one.

### Utilities

```sh
teacup caps-lock [on|off|toggle|status]   # Caps Lock tap-hold, until the app quits
teacup scroll [on|off|toggle|status]      # reverse mouse scroll, until the app quits
teacup clean [--timeout SECONDS]          # keyboard cleaner; waits until it unlocks
teacup colour [--format hex|rgb|hsl|json] [--no-copy] [--at X,Y [--copy]]
                                          # pick a colour and print it; also `color`
teacup suspend [on|off|toggle|status]     # sleep suspend, until the app quits

teacup clip [show]                        # open the clipboard history popup
teacup clip list [-n N] [--json] [-s QUERY [--mode exact|fuzzy|regexp]]
teacup clip last | get ID                 # the newest unpinned item's text, or a given one's
teacup clip select ID [--paste]           # back on the clipboard (and pasted); also `copy`
teacup clip delete ID | pin ID | unpin ID
teacup clip clear [--all]                 # the unpinned items, or all of them
teacup clip pause | resume | ignore-next
teacup clip import-mac-utils [PATH]       # once, opt-in; quit mac-utils first
teacup clip help
```

`clipboard` is the same as `clip`, and `color` as `colour`. While mac-utils runs, they say so: the switches (`suspend` included) still record your choice for when it quits, and `clean`, `colour` and `clip` fail, pointing at mac-utils' own. `clip` also fails with `[clipboard] enabled = false`.

- **`config` needs no running app:** it runs in the CLI. nix uses `config check` at build time. Each CLI checks the sections of the modules its app contains.

- **One binary:** each app is a single binary. Launched as the app, it runs the menubar app. Called by its CLI name, or with any arguments, it's a thin client that sends argv to the running app over a Unix socket.
- **Socket:** `$XDG_STATE_HOME/<cli>/ctl.sock` (default `~/.local/state/<cli>/ctl.sock`). Relative `XDG_*` values are ignored, as the spec says.
- **`--config FILE`:** goes before the command, for the app and for `config check` and `config path`.
- **Logs:** `/usr/bin/log stream --predicate 'subsystem == "party.samtee.TeaWM"'`. The subsystem is the bundle ID, so dev builds log under `….dev`. Categories: `config`, `input`, `ipc`, `keybinds`, `teakit`, `wm`, `ax` and `utils`.

## Development

```sh
nix develop -c swift build                     # debug build
nix develop -c swift test --disable-xctest     # unit tests (Swift Testing)
nix build .#all                                # all three apps (runs the tests) in ./result
nix flake check                                # builds and tests everything, lints scripts
nix fmt .                                      # format nix files
nix run .#dev                                  # signed dev run of Teacup.app
nix run .#dev-wm                               # ... of TeaWM.app
nix run .#dev-utils                            # ... of TeaUtils.app
```

`nix run .#dev[-wm|-utils] [-- CONFIG]` is the signed dev run. It signs the chosen app with the same identity as `install`, and installs it as `~/Applications/<App> Dev.app`, with bundle ID `<id>.dev` and display name `<App> Dev`.

- **Grant:** its Accessibility grant is separate from the installed copy's and survives rebuilds.
- **Running:** it launches the app through LaunchServices and waits; the app's output comes back to the terminal. Launching through LaunchServices matters: a binary started straight from a shell is charged to the terminal app, and would use the terminal's grant instead of its own. Ctrl-C quits it.
- **Config and state:**
  - it passes `--config dev-config.toml` (or CONFIG);
  - its socket and state live in the checkout's gitignored `.cache/`;
  - reach it with `XDG_STATE_HOME=$PWD/.cache nix run .#tea-wm -- status` from the repo root;
  - `dev-config.toml` sets `super = "ctrl-cmd"` and two test keybinds that mac-utils doesn't use: `super-shift-f12` appends the date to `.cache/keybind-fired` (keybinds get the app's `XDG_STATE_HOME`), and `super-shift-f11` writes to the log. Your launcher keys are there too, commented out: mac-utils binds the same keys through Carbon, and a teacup binding would swallow them first.
  - Its `[wm]` sections are your real setup: presets `["1/2"]`, ctrl-1…9 and ctrl-shift-1…9, and the five home rules. So are its utilities' sections, as dendrix sets them for mac-utils: Caps Lock on (tap Esc, hold `super`), reverse scroll on, the clipboard's `ctrl-shift-v` and fuzzy search, the colour picker on `ctrl-cmd-p`. Tests check it stays valid for each app and for both modules at once, with the launcher keys switched on too.
  - With mac-utils running, the utilities in a dev app stay off ([docs/testing-stage-6.md](docs/testing-stage-6.md) says how to stop it and start it again).
  - The saved layout is `.cache/tea-wm/wm-layout.json`.
- **Hand-testing:** [docs/testing.md](docs/testing.md) is the checklist for changes to the macOS layer.
- **Refuses to start:**
  - if Paneru, AeroSpace, yabai or Amethyst is running and the app includes the window manager (`dev`, `dev-wm`);
  - if another teacup app, installed or dev, provides one of its modules.

  Running it again replaces the earlier dev instance of the same app.

### Layout

- `Sources/TeaKit`: the shared foundation. It has the app shell, menubar, control socket, CLI, module protocol, config, key combos, the input centre, keybinds, warnings and the no-double-running check. The parts that are pure logic (TOML, config validation, key combos, the binding table, the swipe recogniser) import only Foundation and are unit-tested.
- `Sources/TeaWMCore`: the pure layout model. It has no AppKit or Accessibility, and is unit-tested. Its contract with the adapter is [docs/wm-core.md](docs/wm-core.md).
- `Sources/TeaWM`: the window manager's macOS layer.
  - `AX/`: one worker thread per app (`AppWorker`), with its own run loop, `AXObserver` and a 0.25 s messaging timeout, so a hung app stalls only itself. It coalesces frame requests, writes size, position, size with `AXEnhancedUserInterface` off, and reads frames back.
  - `Private/`: the one private API, `_AXUIElementGetWindow`.
  - `WMHost`: owns the core on the main actor, turns AX events into inputs and applies the effects.
  - `WMModule`, `WMSettings`, `Gestures`, `SystemChecks`: the module, the `[wm]` config section, swipe and scroll directions, and the warnings.
- `Sources/TeaUtilsCore`: the utilities' pure logic: Caps Lock tap-hold, `UserKeyMapping` edits (keeping and restoring other mappings) and the `hidutil` calls that write them, the scroll source heuristic, the cleaner's unlock, the clipboard history's search, ignore rules, ordering, de-duplication, pruning and import plan, and colour formats. Foundation only, unit-tested, ported from mac-utils' core.
- `Sources/TeaUtils`: the utilities' macOS layer: the module (the mac-utils check, menu, status, CLI, hotkeys), the config sections, `CapsLock/` (engine tap, mapping, controller), `ScrollReverser`, `Cleaner/`, `Clipboard/` (polling and capture, the SQLite store and its run-time binding to the system library, the popup, pasting, the mac-utils import), `Colour/` (the picker and its ScreenCaptureKit sampler), `Suspend` and `Toast`.
- `Sources/Teacup`, `Sources/TeaWMApp`, `Sources/TeaUtilsApp`: the three executables. Each only lists its modules.
- `Tests/`: `TeaKitTests`, `TeaWMCoreTests`, `TeaWMTests` for the WM adapter's pure parts (the config section, bindings, gesture directions), `TeaUtilsTests` for the utilities' core and config sections, and `TeacupTests` for the config as `Teacup.app` reads it, both modules at once (clashes between their keys, `dev-config.toml`).
- `spikes/`: throwaway test programs for roadmap step 1. See [docs/spikes.md](docs/spikes.md).

### Module boundaries

The boundaries in design 2.1 are enforced at build time.

- **SwiftPM:** the nix build passes `--explicit-target-dependency-import-check error`. Importing a target that isn't a declared dependency fails, such as `TeaWM` importing `TeaUtils`.
- **`scripts/check-imports.sh`:** catches what SwiftPM can't. It fails the build if `TeaWMCore` or `TeaUtilsCore` imports AppKit, ApplicationServices, Cocoa, Carbon (or, for `TeaUtilsCore`, IOKit) or another teacup module, or if anything imports SwiftUI. It runs before every nix build.

The app icon is mac-utils' teacup. Its source is `Resources/AppIcon.icon`. `scripts/compile-icon.sh` uses Xcode's `actool` to rebuild `Resources/Assets.car` and `Resources/AppIcon.icns`. Commit all three, because the nix build can't run `actool`.
