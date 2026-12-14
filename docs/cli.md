# Command line

Each app has a command-line tool that talks to it:

| App | CLI |
| --- | --- |
| Teacup.app (window manager and utilities) | `teacup` |
| TeaWM.app (window manager only) | `tea-wm` |
| TeaUtils.app (utilities only) | `tea-utils` |

They take the same commands, but each only has the commands for what its app contains. `tea-utils wm …` says to use `teacup` or `tea-wm` instead. The examples below use `teacup`.

Installing with `nix run .#install` links the CLI into `~/.local/bin`; the [nix-darwin module](nix-darwin.md) puts it on your `PATH`.

- [General commands](#general-commands)
- [Window manager](#window-manager)
- [Utilities](#utilities)
- [Clipboard history](#clipboard-history)
- [How it works](#how-it-works)

## General commands

```sh
teacup status                 # what's running, permissions, config, warnings
teacup status --json          # the same, as JSON
teacup reload                 # read the config again now (it also reloads on save)
teacup quit                   # stop the app
teacup config check [FILE]    # check a config file (default: the one in use)
teacup config path            # print the config file's path
teacup config default         # print every setting with its default
teacup version
teacup help
```

- **`--config FILE`**, before the command, uses another config file: `teacup --config ~/test.toml config check`.
- **`config`, `help` and `version` run in the CLI itself,** with no app running. `config check` exits with 1 and lists the problems if there are any.
- **Everything else needs the app running.** The CLI never starts it; if it isn't running, the command says so and exits with 1 (`quit` just says so).
- **`status`** is the first place to look when something's wrong: it shows the app and its modules, whether Accessibility is granted, the config file and any problems in it, the input tap and its counters, every key binding, and any [warnings](troubleshooting.md#status-warnings).

## Window manager

`teacup wm` (or `tea-wm wm`) runs window manager commands and queries.

### Queries

```sh
teacup wm windows [--json]       # managed windows: workspace, layout, column, flags
teacup wm workspaces [--json]    # each workspace's columns and windows
teacup wm displays [--json]      # displays, the workspace each shows, and their UUIDs
teacup wm state --json           # everything, including the saved layout
teacup wm rescue                 # bring every window on screen; keeps running
teacup wm reapply                # send every window its place again
teacup wm help                   # list every command
```

In `wm windows`, the flags column shows `*` for the focused window, `s` sticky, `m` minimised, `F` native fullscreen, and `t` with a number for a window with tabs.

### Window manager commands

The same commands work on the command line and as values in [`[wm.bindings]`](configuration.md#window-manager-keys):

```sh
teacup wm focus left
teacup wm workspace 3
teacup wm move-to-workspace 4
```

| Command | Does |
| --- | --- |
| `focus left\|right\|up\|down` | Move focus between columns (left, right) or within a stacked column (up, down) |
| `swap left\|right\|up\|down` | Move the column, or the window within its column |
| `centre` | Centre the focused column on screen |
| `cycle-width` | Step through `width_presets` |
| `toggle-full-width` | Full width, or back |
| `fill-screen` | Fill the whole display, or back |
| `toggle-float` | Float the window, or tile it again |
| `toggle-sticky` | Show the window on every workspace (it floats), or not |
| `consume` | Pull the next column's window into this column |
| `expel` | Pop the focused window out into its own column |
| `workspace N` | Switch to workspace N (1–9) |
| `move-to-workspace N` | Send the window to workspace N, and follow it (unless `follow_moved_window = false`) |
| `workspace-previous` | Back to the workspace you were on before |
| `workspace-next`, `workspace-prev` | The next or previous workspace by number, as swipes do |
| `focus-window ID` | Focus a window by the ID `wm windows` shows |
| `focus-display next\|prev` | Focus the next or previous display |
| `move-to-display next\|prev` | Send the window to the workspace shown on the next or previous display |
| `move-workspace-to-display next\|prev` | Show the current workspace on the next or previous display instead |

A mistyped command suggests the nearest one. If the window manager is off, the command fails and says why (the config, the menu switch, another window manager, or Accessibility).

## Utilities

```sh
teacup caps-lock [on|off|toggle|status]   # Caps Lock tap-hold
teacup scroll [on|off|toggle|status]      # reverse mouse scroll
teacup suspend [on|off|toggle|status]     # sleep suspend
teacup clean [--timeout SECONDS]          # keyboard cleaner; waits until it unlocks
teacup colour [--format hex|rgb|hsl|json] [--no-copy] [--at X,Y [--copy]]
```

- **`caps-lock`, `scroll` and `suspend`** with no argument print `on` or `off`. Changes last until the app quits; the config is what lasts.
- **`clean`** locks the keyboard (see [Keyboard cleaner](utilities.md#keyboard-cleaner)) and prints how it ended: `unlocked (keys)`, `(button)` or `(timeout)`. `--timeout` is 5–600 seconds. `cleaner` is the same command.
- **`colour`** opens the picker, prints the colour you click in `--format` (default: `[colour] format`) and copies it, unless `--no-copy`. Esc, or Ctrl-C in the terminal, cancels. `--at X,Y` samples one point without the picker, in screen points from the top-left corner, and copies only with `--copy`. `color` is the same command.

## Clipboard history

```sh
teacup clip                                # open the history popup (also `clip show`)
teacup clip list [-n N] [--json]           # items, newest first, with their IDs
teacup clip list -s QUERY [--mode exact|fuzzy|regexp]
teacup clip last                           # print the newest unpinned item's text
teacup clip get ID                         # print an item's text
teacup clip select ID [--paste]            # put it back on the clipboard (and paste it)
teacup clip delete ID                      # also `clip rm`
teacup clip pin ID | unpin ID
teacup clip clear [--all]                  # remove unpinned items (or all of them)
teacup clip pause | resume                 # stop or restart recording, until the app quits
teacup clip ignore-next                    # don't record the next copy
teacup clip help
```

- `clipboard` is the same as `clip`, and `select` the same as `copy`.
- `clip` fails while `[clipboard] enabled = false`.
- `--paste` needs Accessibility; without it, the item is copied and the command says so.

## How it works

Each app is a single program. Opened as an app, it runs in the menu bar; run under its CLI name, or with arguments, it sends the command to the running app over a socket at `~/.local/state/<cli>/ctl.sock` (or under `$XDG_STATE_HOME`).

**Logs** go to the macOS log, under the app's bundle ID:

```sh
log stream --predicate 'subsystem == "party.samtee.Teacup"'     # or party.samtee.TeaWM, party.samtee.TeaUtils
log stream --predicate 'category == "keybinds"'                  # output of [keybinds] commands
```

The categories are `config`, `input`, `ipc`, `keybinds`, `teakit`, `wm`, `ax` and `utils`.
