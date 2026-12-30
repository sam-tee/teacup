# Troubleshooting

Start with:

```sh
teacup status
```

(or `tea-wm status`, `tea-utils status`). It shows whether Accessibility is granted, the config file and any problems in it (`problem:` lines), the input tap, every key binding, and any warnings (`warning:` lines, each ending with the part of teacup that raised it). The same problems and warnings appear in the menu, under *Problems*, and each new one is posted once as a notification, in case your menu bar is hidden.

- [Status warnings](#status-warnings)
- [Permissions](#permissions)
- [Starting the app](#starting-the-app)
- [Keys and keybinds](#keys-and-keybinds)
- [Windows](#windows)
- [Caps Lock](#caps-lock)
- [Logs](#logs)

## Status warnings

| Message starts with | Meaning | Fix |
| --- | --- | --- |
| A `problem:` line under `config` (*Config: …* in the menu) | A mistake in your config file. teacup keeps using the last good config. | Fix the line it names; `teacup config check` checks the file. See [Configuration](configuration.md). |
| `Accessibility not granted` | Key bindings, gestures and the window manager are off. | Grant Accessibility; see [Permissions](#permissions). |
| `the input tap could not be created`, or `macOS disabled the input tap` | teacup can't see keys, so bindings and gestures are off. It keeps retrying. | Usually a permissions problem; see [Permissions](#permissions). |
| `“Displays have separate Spaces” is off` | The window manager needs it on. | Turn it on in System Settings › Desktop & Dock, then log out and back in. |
| `macOS edge-drag tiling is on` | macOS will tile windows that teacup is placing. | Turn off *Drag windows to screen edges to tile* in System Settings › Desktop & Dock. |
| `macOS three-finger swipes are on` | macOS's swipes and teacup's both fire. | Turn off the three-finger swipes in System Settings › Trackpad › More Gestures. |
| `… is running, so teacup's window manager stays off` | Another window manager (AeroSpace, yabai, Amethyst or Paneru) is running. | Quit it. teacup notices within a few seconds and starts its window manager. |
| `The colour picker needs Screen Recording` | A colour pick failed for want of the permission. | Grant Screen Recording; see [Permissions](#permissions). |
| `Clipboard history isn't being saved` | The history database couldn't be opened or written. | Check that `~/.local/share/teacup/clipboard/` belongs to you. The rest of the message says what failed. |
| `Caps Lock tap-hold is off` | The Caps Lock mapping couldn't be set. | See [Caps Lock](#caps-lock). |

The macOS settings are checked at start, after waking from sleep, after a config reload, and every few seconds, so a warning clears soon after you fix it. [nix-darwin](nix-darwin.md#setting-it-up) can set all three.

## Permissions

teacup needs **Accessibility**, and the colour picker also needs **Screen Recording**. teacup never asks macOS to prompt you: it checks every few seconds and carries on as soon as the permission appears.

- **Not listed in System Settings?** Click **+** in Privacy & Security › Accessibility (or Screen & System Audio Recording) and add the app from `~/Applications`.
- **Switched on, but `status` still says no?** Switch it off and on again, or remove the entry with **−** and add the app again. This can happen after the app was signed with a different identity, since macOS ties the permission to the signature.
- **Granted Screen Recording, but the picker still fails?** macOS may need the app restarted: `teacup quit`, then open it again.
- **Each app has its own grant.** TeaWM.app and TeaUtils.app need one each, and so do development builds.

## Starting the app

- **"… did not start … Quit it first."** Another teacup app already provides the same feature: Teacup.app can't run next to TeaWM.app or TeaUtils.app, and only one copy of each app runs at a time. Quit the other one (`teacup quit`, `tea-wm quit` or `tea-utils quit`), then start this one.
- **The window manager is off, but the app runs.** The menu and `teacup status` say why: `[wm] enabled = false`, the menu's switch, another window manager, or waiting for Accessibility.
- **`teacup: Teacup is not running`.** The CLI never starts the app. Open it from `~/Applications`, or run `open -g ~/Applications/Teacup.app`.

## Keys and keybinds

- **Check `status`.** It lists every binding teacup has registered (the `bind` lines), and which app runs your `[keybinds]`.
- **Accessibility** must be granted, or no keys work.
- **Password fields.** Key bindings work in them, but Caps Lock tap-hold doesn't: press the real modifiers there. If a binding fails only in password fields, look at the `hotkeys` line in `status`, which names any binding macOS wouldn't register. If another app has a shortcut on the same keys, both may react there, because teacup can't hold the key back from it.
- **Another app's shortcut stopped working.** A teacup binding takes its keys before other apps see them. Move or remove the binding (`"none"` removes a window-manager default; see [wm.bindings](configuration.md#window-manager-keys)).
- **A keybind command does nothing.** Its output and errors go to the log: `log stream --predicate 'category == "keybinds"'`. Commands run with `/bin/sh` in your home directory, with the nix and Homebrew directories added to `PATH`.
- **With TeaWM.app and TeaUtils.app,** TeaUtils.app runs `[keybinds]`, and needs its own Accessibility grant to do so. Until it has one, neither app runs them.
- **A screenshot keybind** (`screencapture`) needs Screen Recording for the app that runs keybinds.

## Windows

- **A window is lost off screen:** `teacup wm rescue`, or *Rescue All Windows* in the menu, brings every window on screen. Quitting teacup does the same.
- **A window should float, or shouldn't:** add a [rule](configuration.md#window-rules) with `layout = "float"` or `"tile"`. `teacup wm windows` shows how teacup sees each window.
- **A window is in the wrong place:** `teacup wm reapply` sends every window its place again.
- **Swipes do nothing:** check `teacup status` for the three-finger swipe warning, and that `[wm.swipe] fingers` matches the number of fingers you use.

## Caps Lock

Caps Lock tap-hold works by mapping Caps Lock to F18 on every keyboard, with macOS's `hidutil`.

- **`status` says `caps lock: inactive (…)`:** the mapping didn't take on any keyboard. The reason is in brackets. teacup retries every 15 seconds and after waking from sleep.
- **Seeing the mapping:** `hidutil property --get UserKeyMapping`. teacup's entry is `HIDKeyboardModifierMappingSrc = 30064771129` (Caps Lock) with `HIDKeyboardModifierMappingDst = 30064771181` (F18). Escape would be `30064771113`.
- **Your own Caps Lock mapping** (for example nix-darwin's `remapCapsLockToEscape`) is remembered, and put back when teacup's comes off. If something re-applies it while teacup runs, teacup puts F18 back within 15 seconds.
- **Don't run two tools that remap Caps Lock.** An identical Caps Lock → F18 mapping made by another tool looks like teacup's own, so teacup removes it when it quits.
- **After a crash,** Caps Lock does nothing until teacup starts again, because the F18 mapping outlives the app. The next start takes the mapping back over, or removes it if tap-hold is now off. To get plain Caps Lock back, set `[caps_lock] enabled = false` and start teacup once.

## Logs

teacup logs to the macOS log, under the app's bundle ID:

```sh
log stream --predicate 'subsystem == "party.samtee.Teacup"'     # or party.samtee.TeaWM, party.samtee.TeaUtils
```

Add `AND category == "wm"` (or `config`, `input`, `ipc`, `keybinds`, `teakit`, `ax`, `utils`) to narrow it down.
