import Foundation

/// What the adapter knows about a window when it first sees it (or re-reads it).
public struct WindowFacts: Codable, Equatable, Sendable {
    public static let standardSubrole = "AXStandardWindow"

    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var title: String
    /// AX subrole. Only `AXStandardWindow` is managed unless a rule names another (spike 3).
    public var subrole: String
    /// False for fixed-size windows (no zoom button, or min size equal to max size), which
    /// float automatically (design 3.6).
    public var isResizable: Bool
    /// Where the window is now. Used as the starting size of a window that floats, and to
    /// match a new tab to its group.
    public var frame: Rect
    /// Minimised, or its app is hidden.
    public var isMinimised: Bool
    /// `AXFullScreen`.
    public var isFullscreen: Bool

    public init(id: WindowID, pid: Int32, bundleID: String? = nil, title: String = "",
                subrole: String = WindowFacts.standardSubrole, isResizable: Bool = true,
                frame: Rect = Rect(x: 0, y: 0, width: 800, height: 600),
                isMinimised: Bool = false, isFullscreen: Bool = false) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.title = title
        self.subrole = subrole
        self.isResizable = isResizable
        self.frame = frame
        self.isMinimised = isMinimised
        self.isFullscreen = isFullscreen
    }

    public var key: WindowKey { WindowKey(id: id, pid: pid) }
}

/// A column's width (design 3.1).
public enum WidthSpec: Equatable, Sendable, Codable, CustomStringConvertible {
    /// A fraction of the usable width, gaps included, so two ½ columns exactly fill it.
    case fraction(Double)
    /// The whole usable width (`toggle-full-width`).
    case full
    /// The whole screen, ignoring a visible menu bar or Dock (`fill-screen`).
    case fill

    /// Encoded as a number for a fraction and `"full"` or `"fill"` otherwise, so the saved
    /// layout reads like the config.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let f = try? c.decode(Double.self) {
            self = .fraction(f)
            return
        }
        switch try c.decode(String.self) {
        case "full": self = .full
        case "fill": self = .fill
        case let other:
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "unknown width \"\(other)\"")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .fraction(let f): try c.encode(f)
        case .full: try c.encode("full")
        case .fill: try c.encode("fill")
        }
    }

    public var description: String {
        switch self {
        case .fraction(let f): String(format: "%.3g", f)
        case .full: "full"
        case .fill: "fill"
        }
    }
}

/// Who set a column's width. The hybrid rule (3.2) only ever touches `auto` widths.
public enum WidthSource: String, Codable, Sendable {
    case auto, user
}

/// A width together with who set it: what `toggle-full-width` goes back to, and what a
/// minimised window's column comes back with.
public struct SavedWidth: Codable, Equatable, Sendable {
    public var spec: WidthSpec
    public var source: WidthSource

    public init(_ spec: WidthSpec, _ source: WidthSource) {
        self.spec = spec
        self.source = source
    }
}

// MARK: - Internal state

/// A managed window, or a native tab group acting as one (design 4.5). Keyed by the
/// group's current window ID: switching tabs renames it.
struct ManagedWindow: Sendable {
    var id: WindowID
    var pid: Int32
    var bundleID: String?
    var title: String
    var subrole: String
    /// The group's other tabs. A background tab's ID first shows up when it's selected.
    var tabs: [WindowID] = []
    var isFloating = false
    var isSticky = false
    /// Minimised or its app hidden.
    var isHidden = false
    var isFullscreen = false
    var fullscreenPolicy: NativeFullscreenPolicy = .placeholder
    /// Where it floats. Kept while tiled, so toggling back returns it there.
    var floatFrame: Rect?
    /// Size when first seen: where a window floated for the first time gets its size from.
    var naturalSize: Size
    /// The last frame the adapter read back.
    var reportedFrame: Rect?

    var key: WindowKey { WindowKey(id: id, pid: pid) }
    /// Out of the strip and the floating layer: minimised, or fullscreen with `ignore`.
    var isAway: Bool { isHidden || (isFullscreen && fullscreenPolicy == .ignore) }
    /// Not somewhere teacup can put it: away, or fullscreen on a Space of its own.
    var isUnplaced: Bool { isHidden || isFullscreen }

    init(facts: WindowFacts) {
        id = facts.id
        pid = facts.pid
        bundleID = facts.bundleID
        title = facts.title
        subrole = facts.subrole
        naturalSize = facts.frame.size
    }
}

struct Column: Sendable, Equatable {
    var windows: [WindowID]
    /// The row focus returns to when the column is focused from the side.
    var activeRow = 0
    var width: WidthSpec
    var source: WidthSource
    /// What `toggle-full-width` and `fill-screen` go back to.
    var previous: SavedWidth?
    /// The real width of a window that refused to be narrower (design 3.4). Cleared whenever
    /// the width or the windows change, so the window gets another chance.
    var forcedWidth: Double?

    init(windows: [WindowID], width: WidthSpec, source: WidthSource) {
        self.windows = windows
        self.width = width
        self.source = source
    }

    var saved: SavedWidth { SavedWidth(width, source) }

    mutating func setWidth(_ spec: WidthSpec, _ src: WidthSource) {
        if spec != width { forcedWidth = nil }
        width = spec
        source = src
    }
}

/// A minimised or hidden window's way back (design 4.5).
struct AwayEntry: Sendable, Equatable {
    var id: WindowID
    /// The column index it left from; it returns there as its own column.
    var column: Int
    var width: SavedWidth
    /// Its column's `previous`.
    var previous: SavedWidth?
    var wasFloating: Bool
}

struct Workspace: Sendable {
    let number: Int
    /// The `Screen.key` of the display it's on: shown there, or hidden and parked there.
    /// Always the main display's for 1–9; an extra display's own workspace's display while
    /// that display is connected (and isn't the main one), else the main display's too.
    var display: String
    /// For a display's own workspace (10 and up), the `Screen.key` of the display it belongs
    /// to; nil for 1–9. It stays on the main display while that display is away and goes back
    /// when it returns (design 4.6).
    var home: String?
    /// When it was last shown, as a count: the main display left with nothing to show shows
    /// the one it showed most recently.
    var lastShown = 0
    var columns: [Column] = []
    /// The strip position (in points) at the left edge of the usable area.
    var viewOffset: Double = 0
    /// Most recent first. Holds this workspace's tiled and floating windows, and sticky
    /// windows focused while it was current.
    var focusHistory: [WindowID] = []
    /// Bottom to top.
    var floating: [WindowID] = []
    var away: [AwayEntry] = []

    init(number: Int, display: String, home: String? = nil) {
        self.number = number
        self.display = display
        self.home = home
    }

    func columnIndex(of id: WindowID) -> (column: Int, row: Int)? {
        for (c, col) in columns.enumerated() {
            if let r = col.windows.firstIndex(of: id) { return (c, r) }
        }
        return nil
    }

    var isEmpty: Bool { columns.isEmpty && floating.isEmpty }
}
