# teacup

teacup is a scrolling tiling window manager for macOS, with a handful of menu bar utilities. The window manager arranges your windows side by side in columns on a horizontal strip that scrolls, in the style of [niri](https://github.com/YaLTeR/niri): each new window gets a column of its own, the strip grows past the edge of the screen when they no longer fit, and you move along it with the keyboard or a three-finger swipe. The utilities cover the small jobs a Mac leaves out, such as clipboard history and a better Caps Lock. Everything is set in one TOML file, files live in the XDG directories (`~/.config`, `~/.local/share`, `~/.local/state`) rather than `~/Library`, and it can be installed and configured with nix-darwin.

## Features

- **[Window manager](docs/window-manager.md):** columns on a scrolling strip, nine workspaces, keyboard and trackpad control, multiple displays.
- **[Clipboard history](docs/utilities.md#clipboard-history):** search and paste anything you've copied.
- **[Caps Lock tap-hold](docs/utilities.md#caps-lock-tap-hold):** tap for Esc, hold for your window manager modifier.
- **[Reverse mouse scroll](docs/utilities.md#reverse-mouse-scroll):** natural scrolling on the trackpad, traditional on the mouse.
- **[Keyboard cleaner](docs/utilities.md#keyboard-cleaner):** lock the keyboard while you wipe it.
- **[Colour picker](docs/utilities.md#colour-picker):** pick a colour from anywhere on screen.
- **[Sleep suspend](docs/utilities.md#sleep-suspend):** keep the Mac awake.
- **[Keybinds](docs/configuration.md#keybinds):** your own shortcuts that run shell commands.
- **[Command line](docs/cli.md)** control of all of it, and a **[nix-darwin module](docs/nix-darwin.md)**.

teacup comes as one app, **Teacup.app**, or as **TeaWM.app** (window manager only) and **TeaUtils.app** (utilities only), so you can use the utilities with another window manager.

## Requirements

- A Mac with Apple silicon, running macOS 15 or later.
- To build it yourself (not needed for a [release](docs/getting-started.md#install-a-release)): macOS 26 or later, [Nix](https://nixos.org/download) with flakes enabled, and an *Apple Development* signing identity (free with an Apple ID, from Xcode › Settings › Accounts), so macOS keeps teacup's permissions across updates.
- For the window manager: *Displays have separate Spaces* on, *Drag windows to screen edges to tile* off, and macOS's own three-finger swipes off. See [Requirements](docs/getting-started.md#requirements).

## Getting started

**1. Install.** With [nix-darwin](docs/nix-darwin.md), add the flake input `git+https://git.samtee.uk/Cuppa/teacup.git` and set `services.teacup.enable = true`. Or try it straight away:

```sh
nix run 'git+https://git.samtee.uk/Cuppa/teacup.git#install'
```

This builds Teacup.app, signs it, installs it to `~/Applications`, links the `teacup` command into `~/.local/bin`, and starts it.

Or [install a release](docs/getting-started.md#install-a-release): ready-built apps to download, with no nix or certificate needed.

**2. Grant permissions.** teacup appears in the menu bar. It never prompts for permissions itself, so open System Settings › Privacy & Security and switch it on under:

- **Accessibility**, which teacup needs to move windows and to see its keys and swipes;
- **Screen & System Audio Recording**, only if you want the colour picker.

The menu's *Grant Accessibility…* takes you there. teacup starts working within a few seconds, with no restart.

**3. Try the keys.** They use `super`, which is ⌃⌥⌘ (control, option and command) until you [change it](docs/configuration.md#keys).

| Key | Does |
| --- | --- |
| `super-h` / `super-l` | Focus the column to the left / right |
| `super-shift-h` / `super-shift-l` | Move the column left / right |
| `super-r` | Cycle the column's width |
| `super-1` … `super-9` | Switch workspace |
| `super-shift-1` … `super-shift-9` | Send the window to a workspace |
| Three-finger swipe | Left and right move focus; up and down switch workspace |
| ⌃⇧V | Clipboard history |

**4. Check it.** `teacup status` shows what's running and any problems. [Getting started](docs/getting-started.md) has the full walk-through.

## Documentation

- [Getting started](docs/getting-started.md): install, permissions and first steps
- [Window manager](docs/window-manager.md): how it works, and every key
- [Utilities](docs/utilities.md): clipboard history, Caps Lock, scrolling, cleaner, colour picker, sleep
- [Configuration](docs/configuration.md): every setting, and where teacup keeps its files
- [Command line](docs/cli.md): `teacup`, `tea-wm` and `tea-utils`
- [nix-darwin](docs/nix-darwin.md): the module and its options
- [Troubleshooting](docs/troubleshooting.md): warnings, permissions, Caps Lock
- [Development](docs/development.md): building, testing and the code layout
