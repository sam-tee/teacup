# Getting started

This guide takes you from nothing to a running teacup: what you need, how to install it, the permissions to grant, and the first things to try.

## Requirements

- **A Mac with Apple silicon,** running macOS 15 (Sequoia) or later. teacup is developed on macOS 27.
- **No other window manager running** (AeroSpace, yabai, Amethyst or Paneru), if you want teacup's. teacup's window manager waits until it has quit; the utilities run regardless.

To [install a release](#install-a-release), that's all. To build teacup yourself, with nix-darwin or `nix run`, you also need:

- **macOS 26 or later** to build on. nixpkgs' Swift toolchain needs it, although the apps it builds run on macOS 15.
- **[Nix](https://nixos.org/download)** with flakes enabled. teacup is built and installed with nix.
- **A code-signing identity.** macOS only keeps an app's permissions across updates if it's signed by the same identity each time, so the installer signs teacup with your *Apple Development* certificate. A free Apple account is enough: in Xcode, open Settings › Accounts, add your Apple ID, and choose *Manage Certificates… › + › Apple Development*. To use another identity, set `TEACUP_SIGN_IDENTITY` to its name.

### macOS settings

teacup's window manager needs three settings in System Settings. `teacup status` and the menu warn you about any that are wrong.

| Setting | Where | Should be | Why |
| --- | --- | --- | --- |
| *Displays have separate Spaces* | Desktop & Dock | **On** (the macOS default) | teacup moves windows around one Space. Changing it needs you to log out and in. |
| *Drag windows to screen edges to tile* | Desktop & Dock | **Off** | Otherwise macOS tiles windows that teacup is placing. |
| Three-finger swipes: *Swipe between pages*, *Swipe between full-screen applications*, *Mission Control* and *App Exposé* | Trackpad › More Gestures | **Off**, or set to four fingers | Otherwise macOS's swipes fire as well as teacup's. |

The [nix-darwin guide](nix-darwin.md#setting-it-up) shows how to set these from your config.

## Choose an app

teacup comes in three forms. Pick one: Teacup.app is the usual choice.

| App | Contains | CLI |
| --- | --- | --- |
| **Teacup.app** | The window manager and the utilities | `teacup` |
| TeaWM.app | The window manager only | `tea-wm` |
| TeaUtils.app | The utilities only, say to use with another window manager | `tea-utils` |

TeaWM.app and TeaUtils.app can run together as a pair, which is the same as Teacup.app split into two processes. Teacup.app won't start next to either of them, so two copies of a feature never run at once.

## Install

### With nix-darwin (recommended)

If you use nix-darwin, the [module](nix-darwin.md) installs teacup, starts it at login, puts the CLI on your `PATH` and manages your config. Follow [the nix-darwin guide](nix-darwin.md), then come back for [Permissions](#permissions).

### With nix run

To try it without changing your system configuration:

```sh
nix run 'git+https://git.samtee.uk/Cuppa/teacup.git#install'          # Teacup.app
nix run 'git+https://git.samtee.uk/Cuppa/teacup.git#install-wm'       # or TeaWM.app
nix run 'git+https://git.samtee.uk/Cuppa/teacup.git#install-utils'    # or TeaUtils.app
```

From a checkout, `nix run .#install` does the same. The installer:

1. builds the app (running its tests);
2. signs it with your Apple Development identity;
3. installs it to `~/Applications`;
4. links the CLI to `~/.local/bin` (set `TEACUP_BIN_DIR` to choose another directory, or to `""` to skip it);
5. starts the app.

Run it again to update. Installed this way, teacup doesn't start at login: add it in System Settings › General › Login Items if you'd like it to.

### Install a release

Ready-built apps, with no nix and no certificate needed, are on the releases page:

**<https://github.com/sam-tee/teacup/releases>**

1. Download the zip for the app you want (`Teacup-<version>.zip`, `TeaWM-<version>.zip` or `TeaUtils-<version>.zip`). `SHA256SUMS` has their checksums: `shasum -a 256 -c SHA256SUMS --ignore-missing` checks the ones you downloaded.
2. Open the zip, which unpacks the app.
3. Move the app to `~/Applications` (create the folder if it isn't there).
4. Open it. See [First launch of a release](#first-launch-of-a-release) if macOS stops you.
5. Grant Accessibility, as in [Permissions](#permissions).
6. Optionally, put the CLI on your `PATH`. The app's own executable is the CLI:

   ```sh
   mkdir -p ~/.local/bin
   ln -s ~/Applications/Teacup.app/Contents/MacOS/Teacup ~/.local/bin/teacup
   ```

   For TeaWM.app or TeaUtils.app, link `TeaWM.app/Contents/MacOS/TeaWM` as `tea-wm`, or `TeaUtils.app/Contents/MacOS/TeaUtils` as `tea-utils`.

To start it at login, add it in System Settings › General › Login Items.

#### First launch of a release

How each release is signed is stated at the top of its release notes, and decides what macOS does when you first open it:

| Release notes say | First launch | After an update |
| --- | --- | --- |
| **Signed with a Developer ID certificate and notarised** | Opens straight away (macOS may ask you to confirm you want to open an app from the internet). | Accessibility carries over. |
| **Signed, but not notarised** | macOS blocks it ("Apple could not verify…"). Choose *Done*, then in System Settings › Privacy & Security, scroll down and choose *Open Anyway*. | Accessibility carries over, as releases are signed with the same certificate. |
| **Not signed with a certificate (ad-hoc signature)** | Blocked, as above: approve it with *Open Anyway*. | Approve it again, and **re-grant Accessibility**: each release has a new signature, which macOS treats as a different app. In Privacy & Security › Accessibility, remove the old entry with **−** and switch the new one on. |

#### Updating a release

1. Quit the running app: `teacup quit`, or *Quit* in its menu.
2. Download the new zip and replace the app in `~/Applications` with the new one, at the same path.
3. Open it.

Keeping the same path matters: macOS ties the Accessibility grant to the app's signature and location, so with a stable signature (the first two rows above) the grant survives the update. The CLI link points into the app, so it keeps working.

## First launch

teacup runs in the menu bar, with a teacup icon (and, while the window manager runs, the current workspace number). There's no Dock icon and no window. Click the icon for the menu: everything teacup does has an entry there, along with any problems.

Until you grant Accessibility, nothing much happens: the menu says *Grant Accessibility…*.

## Permissions

teacup needs up to two macOS permissions, which you grant by hand. It never pops up a request itself: it checks, and tells you in the menu and in `teacup status`.

| Permission | Needed for | How |
| --- | --- | --- |
| **Accessibility** | Everything: moving windows, key bindings, swipes, Caps Lock tap-hold, reverse scroll, pasting from the clipboard history | Choose *Grant Accessibility…* in the menu, or go to System Settings › Privacy & Security › Accessibility, and switch teacup on. |
| **Screen Recording** | Only the colour picker (and any [keybinds](configuration.md#keybinds) that take screenshots) | System Settings › Privacy & Security › Screen & System Audio Recording. Add the app with **+** if it isn't listed, and switch it on. macOS may ask you to quit and reopen it. |

Accessibility takes effect within a few seconds, with no restart: the window manager starts and lays out your windows.

- Each app needs its own grant, so the TeaWM.app and TeaUtils.app pair needs two.
- The window manager doesn't need Screen Recording (it reads window titles through Accessibility), and teacup works with System Integrity Protection on.

## First steps

teacup's keys use **`super`**, a shorthand for a set of modifiers. By default `super` is **⌃⌥⌘** (control, option and command together), so `super-h` means ⌃⌥⌘H. Many people change it to ⌃⌘, or [turn Caps Lock into `super`](utilities.md#caps-lock-tap-hold).

Open a few windows, then try:

| Try | What happens |
| --- | --- |
| `super-h`, `super-l` | Move focus left and right along the strip of columns |
| `super-shift-h`, `super-shift-l` | Move the focused column left and right |
| `super-r` | Cycle the column's width (⅓, ½, ⅔) |
| `super-2`, then `super-1` | Switch to workspace 2 and back |
| `super-shift-2` | Send the focused window to workspace 2 |
| Three fingers left or right on the trackpad | Move focus one column per swipe |
| ⌃⇧V | Open the clipboard history |

[Window manager](window-manager.md) explains the strip, columns and workspaces, and lists [every key](window-manager.md#default-keys). [Utilities](utilities.md) covers the rest.

## Your config

teacup works without a config file. To change something, create `~/.config/teacup/config.toml`:

```toml
[keys]
super = "ctrl-cmd"

[keybinds]
super-enter = "open -a Terminal"

[caps_lock]
enabled = true
```

Save it and teacup reloads it straight away. `teacup config default` prints every setting with its default, and `teacup config check` checks your file. The [configuration reference](configuration.md) has the rest. (If you use the nix-darwin module, set `services.teacup.settings` instead.)

## Checking it's working

```sh
teacup status
```

This shows what's running, whether Accessibility is granted, your config and any problems, and any warnings. If something's not right, see [Troubleshooting](troubleshooting.md).

## Uninstalling

1. `teacup quit`. Every window comes back on screen, and Caps Lock goes back to normal.
2. Delete `~/Applications/Teacup.app` (or TeaWM.app, TeaUtils.app) and `~/.local/bin/teacup` (or `tea-wm`, `tea-utils`).
3. Optionally delete your config in `~/.config/teacup/`, the clipboard history in `~/.local/share/teacup/`, and the state in `~/.local/state/teacup/` (or `tea-wm`, `tea-utils`). These are the defaults; see [Files and directories](configuration.md#files-and-directories).

With nix-darwin, see [Removing it](nix-darwin.md#removing-it).
