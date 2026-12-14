# teacup: the window manager core (`TeaWMCore`)

`TeaWMCore` is the pure half of the window manager ([design.md](design.md) 2.3). It holds workspaces, columns, windows, rules, sizing and focus as Swift value types, and turns each input into a list of effects. It knows nothing about AX, AppKit or threads, has no clock, and imports only Foundation (`scripts/check-imports.sh` enforces this). Everything here is covered by `swift test` (`Tests/TeaWMCoreTests`).

The macOS adapter (`TeaWM`) watches apps and windows, turns what it sees into inputs, and applies the effects through AX. This document is the contract between the two.

## 1. Shape

```swift
import TeaWMCore

var wm = WMCore(config: config, screens: screens, snapshot: savedLayout)   // snapshot optional
let effects = wm.handle(.syncWindows(allWindows, focused: frontWindow), at: now)
let more = wm.handle(.command(.focus(.left)), at: now)
```

- `WMCore` is a `Sendable` struct. Keep one on the main actor and mutate it in place.
- `handle(_ input: Input, at time: TimeInterval) -> [Effect]` is the only way to change it. `time` is seconds on any monotonic clock (for example `ProcessInfo.systemUptime` or the event timestamp), as long as it's the same clock every time. Only differences between times matter.
- Everything else is a pure query (section 6).

**Before the first sync:** when the core was created with a saved layout, every input except `syncWindows`, `screensChanged` and `configChanged` is ignored (no effects, no save) until the first `syncWindows`. Otherwise a window event during startup would place a window the restore then can't, and its save would overwrite the file with a near-empty layout. The sync lists those windows anyway.

Every input goes through the same tail:

1. The input changes the model. The hybrid width rule runs whenever a workspace's column count changes.
2. The focused column is scrolled into view (minimal scrolling).
3. The whole layout is computed and **diffed against the frames last sent**, never against frames read back. Each window gets at most one `setFrame` per input, and only when its target changed.
4. Focus, raising, the pointer warp, a tick request and a save follow, in that order.

**Idle inputs:** a `pointerMoved`, `pointerWarped`, `tick` or `titleChanged` that focused nothing and scrolled nothing skips steps 3 and 4 apart from the tick request. Nothing frames or the snapshot depend on has changed, so the result is the same; it saves laying out every window at 60 Hz. `skipsIdleWork = false` turns this off, and the test harness runs every input both ways and compares the effects and the state.

## 2. Coordinates

- **AX coordinates:** origin at the top left of the primary display, y running down, in points. `Screen.frame` and `Screen.visibleFrame` must be converted from `NSScreen`'s bottom-left coordinates before they're passed in.
- `Point`, `Size` and `Rect` are the core's own types (Double, no CoreGraphics). `Rect` encodes flat as `{x, y, width, height}`.
- **Target frames are rounded to whole points.** Read-backs are compared with a 1 pt tolerance. Without this, a ⅓ width would look like a refusal and start a widen–set–report loop.
- **Strip coordinates:** column *i* starts at the sum of the widths and gaps before it. A workspace's `viewOffset` is the strip position shown at the left edge of the usable area, where the usable area is the visible frame minus `outerPadding`.

## 3. Config (`WMConfig`)

The adapter maps `[wm]` TOML onto this and reports `WMConfig.problems()` from `config check`. Problems are one line each and start with the key. Rule problems are reported as `rules[i].field` (0-based); the adapter should present them as `wm.rules[i]`.

| Field | Default | Suggested TOML key | Notes |
| --- | --- | --- | --- |
| `newColumnWidth` | `.auto` | `new_column_width` | `"auto"` or a fraction (`WMConfig.parseNewColumnWidth`). |
| `widthPresets` | ⅓, ½, ⅔ | `width_presets` | Use `WMConfig.parseFraction` for `"1/2"` or `"0.5"`. |
| `gaps` | 0 | `gaps` | Between columns and between stacked windows. |
| `outerPadding` | 0 | `outer_padding` | Around the strip. |
| `focusFollowsMouse` | true | `focus_follows_mouse` | |
| `hoverDelay` | 0.12 s | `hover_delay` | Design 4.3: about 100–150 ms. |
| `mouseFollowsFocus` | `.lazy` | `mouse_follows_focus` | `off`, `lazy` or `always`. |
| `followMovedWindow` | true | `follow_moved_window` | |
| `skipEmpty` | true | `[wm.swipe] skip_empty` | For `workspace-next` and `workspace-prev`. |
| `wrap` | false | `[wm.swipe] wrap` | |
| `parkingSliver` | 1 pt | `parking_sliver` | Spike 2: exactly 1 pt, never less. |
| `closeActivationWindow` | 0.3 s | `close_activation_window` | The close rule (4.3). |
| `quitActivationWindow` | 1.5 s | `quit_activation_window` | The close rule when the close left the workspace empty and there was no key or click since (design 4.3, slow quits). 0 turns it off. |
| `rules` | `[]` | `[[wm.rules]]` | `WMRule`, below. |
| `pictureInPictureRule` | true | `picture_in_picture_rule` | The built-in PiP rule. |

**Rules** (`WMRule`), design 3.6:

- **Conditions:** `bundleID` (exact), `titlePattern` (an `NSRegularExpression` searched anywhere in the title) and `subrole`. Every condition that is set must match.
  - Without `subrole`, a rule matches only `AXStandardWindow`s.
  - Naming a subrole is the only way to have a non-standard window managed at all.
- **Actions:** `layout` (`tile`/`float`), `sticky`, `workspace` (1–9) and `nativeFullscreen` (`placeholder`/`ignore`).
- **Order:** rules apply in order and later ones override earlier ones field by field. The built-in rule `WMRule.pictureInPicture` (title `Picture.*(in)?.*[Pp]icture`, float and sticky) comes first, so a user rule can undo it.
- **Regex compilation:** patterns are kept as text because `NSRegularExpression` isn't `Sendable`. They're compiled when a window appears, and `problems()` reports invalid ones.

## 4. Inputs (`Input`)

| Input | When the adapter sends it | What the core does |
| --- | --- | --- |
| `syncWindows([WindowFacts], focused:)` | At startup, and again after wake or whenever notifications may have been missed. The list must be **complete** and include minimised windows. | The first sync restores the saved layout (section 7). Unlisted windows are forgotten; a tab group survives if any of its IDs is listed. New windows go through the rules without taking focus and are appended to the end of the strip. On the first sync, focus goes to the saved focus, or else `focused`, and a `focus` effect is sent. |
| `windowAppeared(WindowFacts)` | `AXWindowCreated` (and the adapter's own discoveries). | Rules, home workspace, auto-float, a new column right of the focused one, and focus (3.2). An already-known ID only refreshes its state. |
| `windowDisappeared(id)` | `AXUIElementDestroyed`, or the window gone from a re-read. | Removes it and repairs focus (4.3). If it was a tab, the group lives on. Arms the close rule if it was on the current workspace. |
| `windowMinimised(id)` / `windowRestored(id)` | Minimise and deminiaturise, and app hide and unhide (send one per window). | It leaves the strip and comes back at its old column index with its old width (4.5). Minimising arms the close rule too. |
| `fullscreenChanged(id, isFullscreen:)` | Whenever a re-read of `AXFullScreen` differs. | The placeholder slot (4.4), or with `ignore` it leaves the strip like a minimised window, and no focus, raise or warp is sent (they'd slide macOS back off the fullscreen Space). |
| `titleChanged(id, title)` | `AXTitleChanged`. | Updates the window list only. Rules don't re-run. |
| `tabSwitched(WindowFacts)` | Main or focused window changed to an ID the core doesn't manage as a window (`knows(id)` false), or that is a known tab. | Makes a known tab current, or adopts an unknown ID with the same pid and the same frame (±1 pt) as a window on the current workspace into that tab group. Otherwise it's a new window. Never changes the layout. |
| `tabDetached(WindowFacts)` | A re-read of `AXWindows` shows a member of a tab group as its own window. | A new column right of the group's, and it takes focus. |
| `frameReported(id, Rect, requested:)` | After each set-frame, reading the frame back, with `requested` set to the rect of the `setFrame` it answers. Also when the user moves or resizes a window (`AXMoved`/`AXResized`), with `requested: nil`. | A read-back of a superseded request is stale and ignored. A tiled window wider than the current request widens its column (3.4); user resizes of tiled windows don't change the layout. A floating window on the current workspace remembers the frame. Everything else is ignored: a parked window's clamped y never causes a re-send. |
| `focusChanged(id, lastInput:)` | App activation or focused window change not caused by a click. `lastInput` is when the user last pressed a key or clicked, if known. | Switches to that window's workspace and scrolls to it. Our own requests coming back, and stale ones, do nothing. The close rule applies: within `closeActivationWindow` of a close here, or within `quitActivationWindow` if the workspace is now empty, `lastInput` is before the close and the window was already there. An unknown ID is remembered for 1 s: if it then appears, the focus change is replayed, so "focused, then created" ends the same as "created, then focused". |
| `pointerMoved(Point)` | Mouse moved (from the event tap). | Hover focus (section 5). |
| `pointerWarped(Point)` | After applying a `warpPointer`. | Movement that stays at this point is ignored. |
| `pointerClicked(Point)` | Mouse down, **before** the focus change it causes. | Focuses the window under it (partly visible or sliver) and scrolls it into view. No focus effect is sent: the click already did it. |
| `tick` | At the time a `requestTick` asked for. | Completes a pending hover. |
| `screensChanged([Screen])` | Display reconfiguration, wake, Dock or menu bar changes. | Re-lays out and **re-sends every frame**. Workspaces whose screen vanished go to the first screen. Where a workspace's screen changed, its view is scaled with the area's width (so the same columns stay in view) and pulled back, and floating windows off the visible frame are moved onto it. The same screen again changes no target. |
| `configChanged(WMConfig)` | After a config reload. | Re-lays out. Existing widths are kept. |
| `reapply` | After wake, or when frames are suspected wrong. | Forgets what was sent and sends everything again. |
| `command(Command)` | Key bindings, CLI and swipes. | Section 5. |

`WindowFacts` carries the ID, pid, bundle ID, title, subrole, whether the window is resizable (false means fixed size: no zoom button, or min size equal to max size), its current frame, and whether it's minimised (or its app hidden) and fullscreen.

## 5. Commands (`Command`)

`Command.parse("focus left")` and `Command.parse(words: ["move-to-workspace", "4"])` return `Result<Command, CommandError>`. `CommandError.message` is one line, suitable for `config check` (prefix the binding key) and for the CLI. Unknown names get a "did you mean" suggestion. `Command.usage` lists the forms for `help`, and `description` gives the canonical text back.

| Command | Behaviour |
| --- | --- |
| `focus left\|right\|up\|down` | Left and right move between columns, landing on the row each column last had focused. Up and down move within a stack. Nothing happens at the edges (no wrapping). From a floating window, any direction goes back to the strip's active column. |
| `swap left\|right\|up\|down` | Moves the column, or the window within its column. |
| `centre` | Puts the focused column in the middle of the view. |
| `cycle-width` | Steps up through the presets in ascending order and wraps. From full width or fill it goes to the first preset. Marks the width as yours. |
| `toggle-full-width` | Switches to full width, or back to the previous width **and whoever set it**. |
| `fill-screen` | The same as full width, against the whole display instead of the visible frame. A separate state that also toggles. Going between full width and fill keeps the width from before both. |
| `toggle-float` | Out of the strip into the floating layer: the last floating frame, or centred at the window's first-seen size. Back in: a new column right of the active one. A sticky window becomes tiled and stops being sticky. |
| `consume` | Pulls the next column's first window into the bottom of this one. Focus stays. |
| `expel` | Pops the focused window out into a new column on the right. |
| `workspace N` | Switches. The workspace's last focused window gets focus; an empty workspace gives `clearFocus`. |
| `move-to-workspace N` | Moves the focused window. A lone window takes its column and width; a stacked one gets a new column. It lands right of the target's active column. Follows unless `followMovedWindow` is false, in which case focus is repaired on the current workspace. |
| `workspace-previous` | Back to the workspace you were on before. |
| `workspace-next`, `workspace-prev` | By number, skipping empty workspaces (minimised windows don't count) and stopping at the ends, unless configured otherwise. |
| `focus-window ID` | Switches to its workspace and focuses it. Minimised windows are ignored. |
| `toggle-sticky` | Sticky windows always float. Turning sticky off leaves the window floating on the current workspace. |

**Default bindings:** `Command.defaultBindings` is the design 4.1 table as `(combo, command)` strings on `super`. `[wm.bindings]` entries should replace them by combo. `super-tab` and `super-shift-tab` (next display) are left out until roadmap step 5, and `toggle-sticky` has no default key.

**Hover focus** is a small state machine, so it stays deterministic:

1. A `pointerMoved` over a window that isn't focused, and isn't a sliver or parked, starts a hover. Partly visible columns count. It records the window and the time, and asks for `requestTick(at: time + hoverDelay)`.
2. A later `tick`, or a later move over the same window once the delay has passed, focuses it. Before doing so the core hit-tests the point again, in case the layout moved under a still pointer.
3. The hover is cancelled when the pointer moves to another window or to nothing, or when focus changes in any other way.
4. After a `pointerWarped(p)`, moves within 1 pt of `p` are ignored. The check is by position, not time, so a warp can never cause hover focus.
5. Hover never scrolls. The window it focused is held where it is until a click or a command, or until focus moves elsewhere, so macOS confirming the focus, a title change or more pointer movement doesn't scroll it into view either.

The adapter keeps **one** timer: each `requestTick` replaces the last.

## 6. Effects (`Effect`) and queries

`handle` returns effects in the order to apply them.

| Effect | The adapter |
| --- | --- |
| `setFrame(id, Rect)` | Writes size, position, size (4.8), with `AXEnhancedUserInterface` handling, then sends `frameReported` with what it reads back. Newer requests for the same window replace queued ones. |
| `focus(id, raiseFullscreen:)` | `AXRaise`, `AXMain`, then the app's `AXFrontmost` (spike 3). With `raiseFullscreen`, the window is in native fullscreen, and this same sequence brings its Space forward. |
| `clearFocus` | The current workspace is empty. Optionally make something harmless frontmost (Finder, or teacup itself), so keys don't go to a parked window. |
| `raiseFloating([id])` | `AXRaise` each, bottom to top. The focused floating window is last. Sent after layout or focus changes, but never while a fullscreen window has focus. |
| `warpPointer(id, frame:, reason:, onlyIfOutside:)` | Mouse follows focus. Moves the pointer to the frame's centre, unless `onlyIfOutside` (lazy) and the pointer is already inside `frame`. Then sends `pointerWarped`. Hover, click and startup focus changes never warp. A command that moves the focused window without changing focus (a swap) sends a lazy warp too. |
| `requestTick(at:)` | Schedules `tick` for that time. |
| `save(WMSnapshot)` | Writes `wm-layout.json`. **Debounce** the writes: scrolling and dragging floating windows also change the snapshot. |

**Queries** (all pure):

| Query | Returns |
| --- | --- |
| `focusedWindow`, `currentWorkspace`, `previousWorkspace`, `config`, `screens` | State. |
| `targetFrames` | `[WindowID: Rect]`: every window's current target, parked windows included. |
| `hitTest(Point) -> PointerHit?` | The window under a point on the current workspace, floating windows first, with `isFullyVisible` (false for partly visible columns and slivers) and `isSliver`. Parked windows are never hit. |
| `windowList() -> [WindowInfo]` | Codable DTOs for `teacup wm windows --json`: workspace, layout, sticky, minimised and fullscreen flags, focus, column and row, target frame, and tabs. |
| `workspaceList() -> [WorkspaceInfo]` | For `teacup wm workspaces --json`: columns of IDs, floating, minimised, focused window, current and previous. |
| `window(id)`, `knows(id)` | One window, by its ID or any of its tabs' IDs. |
| `snapshot() -> WMSnapshot` | The persisted layout (also usable for `teacup wm state --json`). |
| `rescueFrames() -> [WindowID: Rect]` | For quit, turning the WM off, and `teacup wm rescue`. Every window not minimised or fullscreen gets the frame it has on its own workspace, moved (and if need be shrunk) into its screen's visible frame. |
| `columnWidth(workspace:column:)`, `viewOffset(workspace:)` | Details, mostly for tests and debugging. |

## 7. Layout rules in brief

- **Columns:**
  - A fraction *f* is `f × (area + gap) − gap` wide, so two ½ columns and the gap between them exactly fill the area.
  - Full width is the area. Fill is the whole display width and height.
  - Stacked windows share the column's height equally, with gaps between them.
- **Scrolling:** after each input, the focused column is scrolled just far enough to be fully in view. A column wider than the view is aligned to its left edge. Columns that aren't focused are never scrolled to.
  - When a column goes, the strip is pulled back so it doesn't leave empty space on the right that columns on the left could fill.
- **Off-screen columns:** a column with less than the sliver on the display sits at `frame.minX − width + sliver` or `frame.maxX − sliver`, keeping its y and size. Partly visible columns stay where they are.
- **Parking:** every window of a hidden workspace targets `(frame.maxX − sliver, frame.maxY − sliver)` **at its own size**, so switching back is a move and not a resize. macOS pushes it up by its title-bar height. That's fine, because frames are only re-sent when the *target* changes.
- **Not laid out:** native fullscreen windows (their slot stays empty) and minimised windows get no frame. Their entry in the sent-frames cache is dropped, so they're sent a frame again when they come back.
- **Hybrid sizing (3.2):** runs whenever a workspace's **column** count changes. That covers open, close, minimise and restore, float toggles, moves between workspaces, consume and expel.
  - It counts columns, not windows: a stack is one column.
  - The rules: one column is full width; two are both ½; an inserted third or later column is ½.
  - Only widths with source `auto` are touched. `newColumnWidth = .fraction(f)` switches it off.
- **Refusals (3.4):** a tiled window reporting a width more than 1 pt above its target sets the column's forced width. The window stays left-aligned, and the neighbours move.
  - The forced width is cleared whenever the column's width setting or its windows change, so the window gets another chance.
  - Narrower reports are ignored.

## 8. What the adapter must do

1. **Read back frames.** After every `setFrame`, send `frameReported` with the real frame and the requested rect. Send it with `requested: nil` for user moves and resizes. This is how floating windows remember where they are and how refusing windows widen their column. The requested rect lets the core drop read-backs that arrive after a newer request.
2. **Report warps.** After warping the pointer, send `pointerWarped(point)`.
3. **Send ticks.** Honour `requestTick(at:)` with a single replaceable timer.
4. **Send clicks first.** Send `pointerClicked` from the event tap's mouse-down, before the AX focus notification it causes. Otherwise the click arrives as an external focus change and the pointer may be warped under your hand.
5. **Re-read `AXFullScreen`** for an app's windows whenever it is activated or deactivated, its main or focused window changes, or the active Space changes (spike 3). Entering fullscreen fires nothing on the window. Send `fullscreenChanged` when the value differs.
   - The Space-change notification may not come, so also re-read it after a move or resize teacup didn't ask for, and poll it every 2 s while any window is fullscreen.
   - A window leaving fullscreen in the frontmost app, while it's that app's focused window, is reported with `focusChanged`.
6. **Detect tabs** (spike 4):
   - On every main or focused window change, if the new ID isn't known (`knows(id)` false) or is a tab of a known group, send `tabSwitched(facts)`. The core matches by pid and frame, or treats it as a new window.
   - Send `tabSwitched` for an unknown ID only once the group's old current ID has left `AXWindows`. Otherwise a genuinely new window of the same app with an identical frame would be taken for a tab.
   - Re-read `AXWindows` on the same events. A group member listed next to its group is a dragged-out tab: send `tabDetached(facts)`. Window IDs of a group are in `window(id)?.tabs`.
   - **The selected tab dragged out:** then the member listed is the tab now selected in its place. The adapter tells the two apart by position. If the group's own window has moved more than 2 pt from the column's target while the member sits at it, send `tabSwitched(member)` and then `tabDetached` for the group's old window.
   - **Background tabs die silently.** Closing a tabbed window destroys the background tabs' windows without an AX notification for them, and the core keeps the group alive under a remaining tab ID. Check each group's `tabs` against the window server list (`CGWindowListCopyWindowInfo`) when a group's window disappears, and send `windowDisappeared` for IDs that are gone. Otherwise an empty column stays behind.
7. **Filter windows.** Pass non-standard windows through anyway, because rules can opt subroles in. The core ignores them otherwise, so transient AX windows (`AXUnknown`, `AXHelpTag`, drag images) never reach the layout.
8. **Startup:**
   - Create the core with the decoded `wm-layout.json`.
   - Send one complete `syncWindows`, with macOS's focused window.
   - Re-sync after wake and display changes, once a burst of notifications has stopped. An app that doesn't answer, or answers with an AX error, keeps its last known windows in the sync. Send `screensChanged` again about 2 s later, when macOS has finished moving windows.
9. **Quit and rescue:** apply `rescueFrames()`.
10. **Coalesce per app.** The core already sends at most one frame per window per input. Across inputs, a newer frame for a window should replace a queued one (design 2.3).
11. **Debounce `save`.**
12. **Pass `lastInput`** with `focusChanged`: the latest key or mouse-down from `CGEventSource.secondsSinceLastEventType`, on the core's clock. Before following an activation to another workspace, report the current workspace's windows that left the window server as gone, and those of hidden apps as minimised.
13. **Map config and bindings:** TOML to `WMConfig`, `WMConfig.problems()` and `Command.parse` errors to `config check`, and `Command.defaultBindings` plus `[wm.bindings]` to TeaKit's binding registrar.

## 9. Decisions where the design was silent

- **Time arrives with each input** (`handle(_:at:)`), rather than on selected inputs, so every rule that depends on time works the same way.
- **Sticky implies floating.** A tiled window can't be in every strip at once. A rule with `sticky = true` floats the window, and `toggle-sticky` floats a tiled one.
- **PiP keeps its own frame.** Sticky windows open where their app put them (Chrome and Helium put PiP in a corner) instead of centred. Every other new floating window opens centred (3.6).
- **Non-standard subroles** are unmanaged unless a rule names that subrole. A window that opts in this way floats by default.
- **Home workspaces don't take you along by themselves.** A window homed elsewhere becomes that workspace's focused window, but you stay put. In practice macOS focuses a newly launched app's window, and the external-focus rule then takes you there, whichever of the two events arrives first. A window that opens in the background (restored at login, opened by a script) leaves you where you are. Every window enters the handled set on first sight, not only those a home rule matched, and its key is pruned when it closes and on every sync.
- **Same-app exception:** "the app" means the same bundle ID, or the same pid when there's no bundle ID. It counts only tiled and floating windows on the current workspace, not minimised ones.
- **Focus after close:**
  - If the history is empty, the fallback starts with the same column (when a window left a stack), then the column to the left, then the one to the right, then the last floating window.
  - A workspace that isn't shown has its remembered focus repaired the same way.
  - The close rule is also armed by minimising and hiding, since ⌘H makes macOS activate another app in the same way.
  - When the close rule refocuses an empty workspace, it sends `clearFocus`.
- **Focus echoes:** our own focus request coming back does nothing. An older request arriving after a newer one, within 1 s, is a stale echo from fast key repeat and is ignored.
- **External focus warps the pointer** (it is a focus change, and AeroSpace does the same). Hover, click and startup never warp.
- **A workspace switch always re-sends `focus`,** even when the focused window doesn't change (a window you moved and followed, or a sticky window).
- **Toggling full width back** restores who set the previous width, so an auto ½ stays auto and the hybrid rule can still adjust it.
- **The hybrid rule counts columns** and runs on every column count change (section 7).
- **Restoring a minimised window** brings it back as its own column at its old index, even if it was stacked before.
- **`native_fullscreen = "ignore"`** makes the window leave the strip while fullscreen and return when it exits. Entering sends no focus, clear-focus, raise or warp, even though focus on the workspace moves on: macOS has the fullscreen window focused on its own Space. Leaving doesn't focus it either; the adapter reports macOS's focus.
- **A sync that finds a window fullscreen** doesn't focus it, so at startup the saved focus wins and no fullscreen Space is raised. A window that appears or is re-read fullscreen after an event does count as focused.
- **`focus-window`** always sends `focus`, even for the focused window: the menu's Fullscreen entry relies on it to bring the window's Space back.
- **The longer close rule** (`quitActivationWindow`) needs all of: the current workspace is now empty, no key or click since the close, and the window was there before the close. A window that appeared since is an app opening and focusing it, which you'd want to follow. With a window left on the workspace, focus already went to it, and macOS has no reason to activate another app later.
- **`ignore` found by a sync** leaves the sync's own focus alone: at startup the windows are taken back with a focus as usual.
- **Windows found by a sync** are appended at the end of the strip, so a startup scan keeps its order. Only `windowAppeared` opens right of the focused column.
- **The saved layout wins over macOS's focus at startup.** `syncWindows(focused:)` is used only when the saved layout has no focus on the current workspace.
- **`workspace-next`/`-prev`** treat a workspace holding only minimised windows as empty.
- **Rule merging:** later rules override earlier ones field by field.

## 10. Persistence format

`WMSnapshot` (`version` 1) is plain Codable with arrays, not dictionaries, so the JSON is stable:

- `current` and `previous`.
- Each workspace's:
  - columns (window refs, active row, width with its source, previous width);
  - view offset;
  - focus history (window keys);
  - floating windows with frames;
  - minimised windows with their way back.
- Sticky windows with frames.
- The handled set.

A window ref is `{id, pid, tabs}`. Widths encode as a number, or as `"full"` or `"fill"`. Titles aren't saved. Forced widths (3.4) aren't saved either: they're learned again from read-backs.

**On restore,** a saved window matches if any of its IDs (current or tab) is live with the same pid. Matched windows go straight back to their saved place, skipping the rules and the new-column placement. Everything else goes through the rules: a key already in the handled set joins the current workspace instead of being homed. A snapshot with an unknown `version` is ignored.

## 11. Not yet covered

- **Multiple monitors (roadmap step 5):**
  - Each workspace records its screen, and screen changes reassign orphaned workspaces, but layout, parking and switching assume one visible workspace.
  - Parking that never shows on a neighbouring display, `super-tab` and pinning are step 5.
- **Animation** (design 4.7) and **always-centre** are back-burnered. Targets are final frames.
