# Window manager

teacup's window manager is a *scrolling tiling* window manager, in the style of [niri](https://github.com/YaLTeR/niri). It arranges your windows for you, side by side, and you move between them with the keyboard, the trackpad or the mouse.

This page explains the ideas first, then lists the [default keys](#default-keys). The settings are in [Configuration › wm](configuration.md#window-manager).

- [The strip and columns](#the-strip-and-columns)
- [Workspaces](#workspaces)
- [Focus](#focus)
- [Swipes and scrolling](#swipes-and-scrolling)
- [Floating windows](#floating-windows)
- [Fullscreen and hidden windows](#fullscreen-and-hidden-windows)
- [Multiple displays](#multiple-displays)
- [The menu](#the-menu)
- [Starting and quitting](#starting-and-quitting)
- [Default keys](#default-keys)

## The strip and columns

Picture each workspace as a long horizontal **strip** of **columns**, wider than your screen. The screen is a window onto part of it, and it scrolls left and right as you move focus.

```
            ┌──────────── screen ────────────┐
 ┌────────┐ │ ┌─────────────┐ ┌────────────┐ │ ┌────────┐
 │ Mail   │ │ │ Editor      │ │ Terminal   │ │ │ Music  │
 │        │ │ │  (focused)  │ │            │ │ │        │
 └────────┘ │ └─────────────┘ └────────────┘ │ └────────┘
            └────────────────────────────────┘
```

- **A column usually holds one window,** at the full height of the screen. You choose its width; the others keep theirs.
- **New windows** open in a new column to the right of the focused one, and take focus.
- **Columns don't have to fit:** once the strip is wider than the screen, new columns simply extend it. Columns scrolled out of view wait at the screen's edge as a thin sliver.
- **Widths:** with the default `new_column_width = "auto"`, one column fills the screen, two get half each, and later ones open at half. `super-r` steps through the width presets (⅓, ½, ⅔ by default), `super-f` makes a column full width, and `super-shift-f` makes it fill the whole display, including the space the menu bar and Dock would take. A width you set yourself is never changed for you.
- **Stacking:** a column can hold several windows, one above the other, at equal heights. `super-period` pulls the next column's window into the focused column, and `super-comma` pops the focused window out into a column of its own.
- **Moving:** `super-shift-h` and `super-shift-l` move the focused column left and right. In a stacked column, `super-shift-j` and `super-shift-k` move the window down and up. Dragging a tiled window with the mouse snaps it back to its column; dropped on another display, it moves to the workspace shown there.
- **Centring:** `super-m` puts the focused column in the middle of the screen.

## Workspaces

There are nine **workspaces**, numbered 1 to 9, each with its own strip (with [more than one display](#multiple-displays), each other display adds one of its own, from 10). `super-1` to `super-9` switch to one, and `super-shift-1` to `super-shift-9` send the focused window there (and take you with it). `super-backtick` goes back to the workspace you were on before.

- **Switching is instant.** teacup's workspaces aren't macOS Spaces: everything stays on one Space, and the windows of the other workspaces are tucked into a corner of the screen with one point showing. That's why macOS's *Displays have separate Spaces* setting needs to stay on; see [Requirements](getting-started.md#requirements).
- **Home workspaces:** a [rule](configuration.md#window-rules) can send an app's windows to a workspace when they first open.
- **Focus from outside:** when something else focuses a window (⌘-Tab, the Dock, `open -a`), teacup switches to that window's workspace.
- **Closing a window** keeps you on the current workspace, even if macOS then brings forward an app on another one.

## Focus

The *focused* window is the one that gets your typing. There are several ways to move focus:

| How | What happens |
| --- | --- |
| `super-h`, `super-l` | Focus the column to the left or right. |
| `super-j`, `super-k` | Focus the window below or above, in a stacked column. |
| Resting the pointer on a window | **Focus follows mouse:** after `hover_delay` (0.12 s) the window under the pointer is focused. A partly visible column is focused without scrolling; the slivers at the screen's edges, and windows covered by something else (a menu, the Dock, Spotlight, a notification), are ignored. |
| Clicking a window | Focuses it, and scrolls a partly visible column into view. |
| A three-finger swipe | See [below](#swipes-and-scrolling). |

**Mouse follows focus:** when you focus a window by key, swipe or from another app, the pointer jumps to its centre, unless it's already inside it (`mouse_follows_focus = "lazy"`). A jump never triggers focus follows mouse.

## Swipes and scrolling

**Three-finger swipes** on the trackpad:

| Swipe | Does |
| --- | --- |
| Left | Focus the column to the **right**, as if dragging the strip along. |
| Right | Focus the column to the left. |
| Up | Next workspace. |
| Down | Previous workspace. |

- Each swipe takes one step, one column or one workspace, the moment your fingers have travelled far enough.
- Up and down skip empty workspaces and stop at the first and last on the display (see `skip_empty` and `wrap` in [wm.swipe](configuration.md#swipes)).
- `[wm.swipe] direction = "reversed"` flips left and right.
- macOS's own three-finger swipes must be off, or both fire; see [Requirements](getting-started.md#requirements).
- Apps under the pointer don't see the swipe.

**The swipe preview:** half way into a swipe, a small overlay near the bottom of the screen shows where it will land.

- Swiping sideways, it shows a mini-map of the strip: one rounded box per column, sized to its width, each with its app's icon and title, and the part on screen outlined.
- Swiping up or down, it shows workspaces 1 to 9.
- A solid highlight marks where focus is now; a dashed one marks where the next step would go. Lifting your fingers leaves you where the solid one is.
- It fades soon after you lift your fingers. It never takes clicks or focus, and needs no Screen Recording permission. `[wm.swipe] preview = false` turns it off.

**`super` + scroll** does the same with a mouse wheel or a two-finger scroll: sideways moves focus, up and down switch workspace, one step per wheel notch or per scroll gesture. Scrolling without `super` is left alone.

## Floating windows

Some windows don't belong in the strip. They **float** above it instead, where you place them:

- Dialogs, sheets, panels and fixed-size windows float automatically.
- Picture-in-picture video floats on every workspace (`picture_in_picture_rule`).
- Bitwarden passkey windows opened by the browser extension float (`bitwarden_passkey_rule`).
- `super-v` floats the focused window, or puts a floating one back into the strip.
- A [rule](configuration.md#window-rules) can float, or tile, any app's windows, or make one *sticky* (shown on every workspace).

## Fullscreen and hidden windows

- **Native fullscreen** (the green button, or fullscreen video in a browser): the window moves to its own macOS Space, and teacup keeps an empty column where it was. Focusing that column, or switching to its workspace, brings the fullscreen window back. The menu lists every fullscreen window, so none gets lost.
- **Native tabs** (Finder, for example) count as one column. A tab you drag out gets its own column.
- **Minimised and hidden** windows leave the strip, and come back where they were.

## Multiple displays

The main display (the one with the menu bar) keeps workspaces 1–9. Each other display gets one workspace of its own, with its own strip:

- **Numbering:** the first extra display's workspace is 10, the next one's 11, and so on. A number stays the same for as long as the workspace exists. `super-0` switches to workspace 10.
- **The focused display** is the one showing the current workspace. Keys, swipes and `super` + scroll act on it. Pointing at or clicking a window on another display focuses that display.
- **Switching** to 1–9 always shows that workspace on the main display. If you're on another display, focus (and the pointer) moves to the main display. Switching to an extra display's workspace moves focus to that display.
- **Swiping up and down,** and `workspace-next` and `workspace-prev`, go through the main display's workspaces. On an extra display, which has only one, they do nothing.
- **Moving windows:** `super-tab` focuses the next display, left to right. `super-shift-tab` sends the focused window to the next display. `super-shift-1` … `super-shift-9` from an extra display send the window to the main display, and `super-shift-0` sends it to workspace 10. Dragging a tiled window onto another display moves it there too.
- **Unplugging** a display adds its workspace to the main display, after 1–9: with one extra display unplugged, the main display has 1–10. Its columns, widths and focus are kept, and swipes and next/previous reach it. **Plugging the display back in** returns the workspace to it, even after a restart.
- **Empty workspaces don't linger:** if an unplugged display's workspace is empty, it goes when the display does. If a waiting workspace empties later, it goes once you switch away from it. Either way, plugging the display back in gives it a fresh, empty workspace.
- **Closing the lid** with a monitor attached makes the monitor the main display: 1–9 move to it, along with the monitor's own workspace. Opening the lid puts everything back.
- Windows tucked away for hidden workspaces always go in a corner with no display beyond it, so they never show up on a neighbouring display.

`teacup wm displays` lists the displays, the workspaces on each and the one each shows, and their UUIDs.

## The menu

teacup's menu bar icon shows the current workspace number while the window manager runs. Its *Window manager* section has:

- the current workspace and the focused window;
- each window in native fullscreen (click one to bring it back);
- *Rescue All Windows*, which brings every window on screen;
- a *Window Manager On* switch, to turn the window manager off (and back on) until the app quits. `[wm] enabled` in the config is what lasts.

## Starting and quitting

- **Starting:** teacup picks up the windows already open and lays them out. The layout is saved about a second after each change (in `~/.local/state/<cli>/wm-layout.json`), and restored the next time it starts.
- **Quitting, or switching the window manager off,** moves every window back on screen.
- **Lost a window?** `teacup wm rescue`, or *Rescue All Windows* in the menu, brings every window on screen and leaves the window manager running. The layout comes back with the next change, or `teacup wm reapply`.
- **Won't start?** The window manager stays off while another window manager (AeroSpace, yabai, Amethyst or Paneru) is running, and until teacup has Accessibility. The rest of the app keeps running. See [Troubleshooting](troubleshooting.md).

## Default keys

All the defaults use `super`, which is ⌃⌥⌘ (ctrl-alt-cmd) unless you [change it](configuration.md#keys). [`[wm.bindings]`](configuration.md#window-manager-keys) changes or removes any of them.

| Key | Command | Does |
| --- | --- | --- |
| `super-h` / `super-l` | `focus left` / `focus right` | Focus the column to the left or right |
| `super-j` / `super-k` | `focus down` / `focus up` | Focus the window below or above, in a stacked column |
| `super-shift-h` / `super-shift-l` | `swap left` / `swap right` | Move the column left or right |
| `super-shift-j` / `super-shift-k` | `swap down` / `swap up` | Move the window down or up within its column |
| `super-m` | `centre` | Centre the column on screen |
| `super-r` | `cycle-width` | Step through the width presets |
| `super-f` | `toggle-full-width` | Full width, or back |
| `super-shift-f` | `fill-screen` | Fill the whole display, or back |
| `super-v` | `toggle-float` | Float the window, or tile it again |
| `super-period` | `consume` | Pull the next column's window into this column |
| `super-comma` | `expel` | Pop the window out into its own column |
| `super-1` … `super-9`, `super-0` | `workspace N` | Switch to a workspace (`super-0` is 10, the first extra display's) |
| `super-shift-1` … `super-shift-9`, `super-shift-0` | `move-to-workspace N` | Send the window to a workspace, and follow it |
| `super-backtick` | `workspace-previous` | Back to the previous workspace |
| `super-tab` | `focus-display next` | Focus the next display |
| `super-shift-tab` | `move-to-display next` | Send the window to the next display, and follow it |

Holding `super-h/j/k/l` or `super-shift-h/j/k/l` repeats; the other keys act once per press.

Some commands have no default key: `workspace-next` and `workspace-prev` (what swipes up and down use), `toggle-sticky` and `focus-window ID`. The [CLI reference](cli.md#window-manager-commands) lists every command.
