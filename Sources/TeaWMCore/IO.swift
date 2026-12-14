import Foundation

/// Everything that can happen to the core. Each is handled by `WMCore.handle(_:at:)`, which
/// also takes the time it happened: the core has no clock of its own.
public enum Input: Equatable, Sendable {
    // MARK: Windows

    /// The complete list of windows the adapter can see, at startup and again after wake or
    /// whenever it suspects it missed notifications. The first one restores the saved layout
    /// (4.9). Windows not listed are forgotten (a tab group survives if any of its IDs is
    /// listed). New ones go through the rules but don't take focus.
    case syncWindows([WindowFacts], focused: WindowID?)
    /// A window was created. It takes focus if it lands on the current workspace (3.2).
    case windowAppeared(WindowFacts)
    /// A window closed (or a tab closed).
    case windowDisappeared(WindowID)
    /// Minimised, or its app hidden (⌘H).
    case windowMinimised(WindowID)
    /// Back from the Dock, or its app unhidden.
    case windowRestored(WindowID)
    /// `AXFullScreen` changed. The adapter re-reads it on app (de)activation, main or focused
    /// window changes and Space changes, since entering fires nothing on the window (spike 3).
    case fullscreenChanged(WindowID, isFullscreen: Bool)
    /// For the window list only: rules run once, when a window appears.
    case titleChanged(WindowID, String)

    // MARK: Tabs (design 4.5, spike 4)

    /// The main window changed to `facts.id`. If that ID is a known tab, it becomes its
    /// group's current ID. If it's unknown but the same app has a window on the current
    /// workspace with the same frame (±1 pt), it joins that window's tab group. Otherwise it's
    /// treated as `windowAppeared`. Never changes the layout.
    case tabSwitched(WindowFacts)
    /// A tab was dragged out of its group: it becomes its own window and column, right of
    /// the group's, and takes focus.
    case tabDetached(WindowFacts)

    // MARK: Frames

    /// The frame a window actually has. `requested` is the `setFrame` rect this read-back
    /// answers, or nil when the user moved or resized the window. A tiled window wider than
    /// the *current* request widens its column (3.4); a read-back of a superseded request is
    /// stale and ignored, so it can't widen a column for good. A floating window on the
    /// current workspace remembers the frame. Nothing else reacts, so macOS's clamping of
    /// parked windows can't cause frames to be re-sent.
    case frameReported(WindowID, Rect, requested: Rect?)

    // MARK: Focus

    /// Focus moved outside teacup (⌘-Tab, Dock, `open -a`, notification). `lastInput` is when
    /// the user last pressed a key or clicked, on the same clock as `at`, if the adapter
    /// knows: an activation with no input since a window closed here, leaving the workspace
    /// empty, is macOS's doing for a little longer than the close rule's usual window
    /// (`quitActivationWindow`).
    case focusChanged(WindowID, lastInput: TimeInterval? = nil)

    // MARK: Pointer (focus follows mouse)

    /// The pointer moved to a point. Starts the hover delay if it's over a fully visible window.
    case pointerMoved(Point)
    /// teacup warped the pointer to this point (after a `warpPointer` effect). Movement that
    /// stays at this point is ignored, so the warp can't trigger hover focus.
    case pointerWarped(Point)
    /// A mouse-down at this point. Focuses the window there, scrolling a partly visible
    /// column into view. Send it before the focus change it causes.
    case pointerClicked(Point)
    /// The time asked for by a `requestTick` effect has come.
    case tick

    // MARK: Environment

    /// The screens changed (display change, wake, Dock). Re-sends every frame.
    case screensChanged([Screen])
    case configChanged(WMConfig)
    /// Forget which frames were sent and send them all again (after wake, `rescue` undone).
    case reapply

    // MARK: Commands

    case command(Command)
}

/// Why focus moved. Carried on `warpPointer` for logging and so the adapter can decide.
public enum FocusReason: String, Codable, Sendable {
    /// A key binding, CLI command or swipe.
    case command
    /// A new window took focus.
    case newWindow
    /// The focused window closed, was minimised, floated away or was moved.
    case windowGone
    /// Focus changed outside teacup.
    case external
    /// Focus follows mouse.
    case hover
    /// A click.
    case click
    /// The startup sync.
    case startup
}

/// What the adapter must do. `handle` returns them in the order to apply them: frames,
/// then focus, then raising, then the pointer warp, then the tick request and the save.
public enum Effect: Equatable, Sendable {
    /// Move and resize a window. Emitted only when the target differs from the last one
    /// sent for that window, and at most once per window per input.
    case setFrame(WindowID, Rect)
    /// Focus a window: `AXRaise`, `AXMain`, then the app's `AXFrontmost` (spike 3). With
    /// `raiseFullscreen` the window is in native fullscreen and this brings its Space forward.
    case focus(WindowID, raiseFullscreen: Bool)
    /// Nothing on the current workspace can take focus (it's empty). The adapter may make
    /// something harmless frontmost, so keys don't go to a parked window.
    case clearFocus
    /// Raise these floating windows, bottom to top, to keep them above the strip (3.6).
    case raiseFloating([WindowID])
    /// Mouse follows focus (4.3): move the pointer to the centre of `frame`. With
    /// `onlyIfOutside` (`lazy`), skip it when the pointer is already inside. After warping,
    /// send `pointerWarped`.
    case warpPointer(WindowID, frame: Rect, reason: FocusReason, onlyIfOutside: Bool)
    /// A command focused an empty workspace on another display: move the pointer to the
    /// centre of `frame` (that display), unless `onlyIfOutside` and it's already on it. Then
    /// send `pointerWarped`. Never sent with one display.
    case warpPointerToDisplay(ScreenID, frame: Rect, onlyIfOutside: Bool)
    /// Send `tick` at this time (hover delay). A later request replaces an earlier one.
    case requestTick(at: TimeInterval)
    /// The persisted layout changed; write it (4.9). Debounce writes: scrolling saves too.
    case save(WMSnapshot)
}

/// What's under the pointer (`WMCore.hitTest`).
public struct PointerHit: Equatable, Sendable {
    public var window: WindowID
    /// False for partly visible columns and slivers.
    public var isFullyVisible: Bool
    /// The column is no more than the sliver at the display edge: hover ignores it, since
    /// it would focus a window you can't see (3.3). A click still scrolls it into view.
    public var isSliver: Bool
    public var isFloating: Bool

    public init(window: WindowID, isFullyVisible: Bool, isSliver: Bool = false, isFloating: Bool) {
        self.window = window
        self.isFullyVisible = isFullyVisible
        self.isSliver = isSliver
        self.isFloating = isFloating
    }
}

// MARK: - Query DTOs (`--json`)

public struct WindowInfo: Codable, Equatable, Sendable {
    public enum Layout: String, Codable, Sendable { case tiled, floating }

    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var title: String
    /// Nil for sticky windows, which are on every workspace.
    public var workspace: Int?
    public var layout: Layout
    public var isSticky: Bool
    public var isMinimised: Bool
    public var isFullscreen: Bool
    public var isFocused: Bool
    /// Position in the strip (0-based), for tiled windows not minimised.
    public var column: Int?
    public var row: Int?
    /// The frame teacup wants it at: parked windows show their parking spot. Nil while
    /// minimised or in native fullscreen.
    public var frame: Rect?
    /// The other windows of its native tab group.
    public var tabs: [WindowID]
}

public struct WorkspaceInfo: Codable, Equatable, Sendable {
    public var number: Int
    /// The display it's on (shown, or parked there while hidden).
    public var screen: ScreenID
    /// Shown on its display (design 4.6). With one display, only the current workspace is.
    public var isVisible: Bool
    public var isCurrent: Bool
    public var isPrevious: Bool
    public var focusedWindow: WindowID?
    /// Window IDs by column, left to right, top to bottom.
    public var columns: [[WindowID]]
    public var floating: [WindowID]
    public var minimised: [WindowID]
    public var windowCount: Int
}

/// One display, for `tw wm displays` and `status` (design 4.6).
public struct DisplayInfo: Codable, Equatable, Sendable {
    public var id: ScreenID
    /// What `[wm.pins]` takes, besides `main`, `built-in` and `external`.
    public var uuid: String?
    public var name: String
    public var isMain: Bool
    public var isBuiltIn: Bool
    /// The current workspace is on it.
    public var isFocused: Bool
    public var frame: Rect
    public var visibleFrame: Rect
    /// The workspace it shows.
    public var workspace: Int?
    /// Every workspace on it, shown or hidden.
    public var workspaces: [Int]
    /// Workspaces pinned to it.
    public var pinned: [Int]
}

// MARK: - Persistence (4.9)

/// A window's identity plus its tab group, as saved.
public struct WindowRef: Codable, Equatable, Sendable {
    public var id: WindowID
    public var pid: Int32
    public var tabs: [WindowID]

    public var key: WindowKey { WindowKey(id: id, pid: pid) }
}

public struct ColumnSnapshot: Codable, Equatable, Sendable {
    public var windows: [WindowRef]
    public var activeRow: Int
    public var width: SavedWidth
    public var previous: SavedWidth?
}

public struct FloatingSnapshot: Codable, Equatable, Sendable {
    public var window: WindowRef
    public var frame: Rect?
}

public struct AwaySnapshot: Codable, Equatable, Sendable {
    public var window: WindowRef
    public var column: Int
    public var width: SavedWidth
    public var wasFloating: Bool
    public var frame: Rect?
}

public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    public var number: Int
    public var columns: [ColumnSnapshot]
    public var viewOffset: Double
    public var focusHistory: [WindowKey]
    public var floating: [FloatingSnapshot]
    public var minimised: [AwaySnapshot]
    /// The display it's on (`Screen.key`), and whether it's shown there. Saved only with more
    /// than one display, so a one-display layout file reads as before.
    public var display: String?
    public var shown: Bool?
    /// The display it goes back to when that is plugged in again, if it was unplugged, and
    /// whether that display was showing it then (only saved when it was).
    public var returnTo: String?
    public var returnShown: Bool?
}

/// The saved layout, `wm-layout.json`. Arrays, not dictionaries, so the JSON is stable.
/// Titles aren't saved, or every title change would be a write.
public struct WMSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var current: Int
    public var previous: Int?
    public var workspaces: [WorkspaceSnapshot]
    public var sticky: [FloatingSnapshot]
    /// Windows the rules have already seen, so home workspaces apply once (3.7).
    public var handled: [WindowKey]

    public static let currentVersion = 1
}
