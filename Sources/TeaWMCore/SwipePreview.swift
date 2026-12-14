import Foundation

// The swipe preview (design 4.2): where a three-finger swipe will land, shown while the
// fingers are still moving. Drawn from the model alone (frames, app pids, titles), never from
// the screen. The core says what there is to draw and where a step would go; TeaWM's
// `SwipePreview` draws it, and builds its layers once per swipe from these.

/// The current workspace's strip, as the preview of a horizontal swipe draws it.
public struct StripMap: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public var id: WindowID
        public var pid: Int32
        public var title: String
        /// In native fullscreen: its column is an empty slot here (4.4).
        public var isFullscreen: Bool

        public init(id: WindowID, pid: Int32, title: String = "", isFullscreen: Bool = false) {
            self.id = id
            self.pid = pid
            self.title = title
            self.isFullscreen = isFullscreen
        }
    }

    public struct Column: Equatable, Sendable {
        /// Strip position and width in points (Layout.swift's strip coordinates).
        public var x: Double
        public var width: Double
        /// Top to bottom; they share the height equally.
        public var windows: [Window]

        public init(x: Double, width: Double, windows: [Window]) {
            self.x = x
            self.width = width
            self.windows = windows
        }
    }

    public var workspace: Int
    public var columns: [Column]
    /// The usable area, which is the view onto the strip.
    public var viewWidth: Double
    public var viewHeight: Double

    public init(workspace: Int, columns: [Column], viewWidth: Double, viewHeight: Double) {
        self.workspace = workspace
        self.columns = columns
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
    }

    /// Where the strip ends: the right edge of its last column.
    public var end: Double { columns.last.map { $0.x + $0.width } ?? 0 }
}

/// Where focus is, or would be after a command.
public struct SwipeTarget: Equatable, Sendable {
    public var workspace: Int
    /// The focused column on `workspace`; nil if what's focused isn't tiled, or nothing is.
    public var column: Int?
    /// The strip's scroll position on `workspace`.
    public var viewOffset: Double

    public init(workspace: Int, column: Int?, viewOffset: Double) {
        self.workspace = workspace
        self.column = column
        self.viewOffset = viewOffset
    }
}

/// One workspace in the list a vertical swipe previews.
public struct WorkspaceMapEntry: Equatable, Sendable {
    public var number: Int
    /// The apps with windows there, in strip order then floating, each once.
    public var pids: [Int32]
    /// No tiled or floating windows: next and previous skip it unless `skip_empty` is off.
    public var isEmpty: Bool
    /// Shown on another display. Next and previous skip it (4.6).
    public var isShownElsewhere: Bool
    /// Pinned to another display, so next and previous skip it too.
    public var isPinnedElsewhere: Bool

    public init(number: Int, pids: [Int32], isEmpty: Bool, isShownElsewhere: Bool, isPinnedElsewhere: Bool) {
        self.number = number
        self.pids = pids
        self.isEmpty = isEmpty
        self.isShownElsewhere = isShownElsewhere
        self.isPinnedElsewhere = isPinnedElsewhere
    }
}

extension WMCore {
    /// The display swipes act on (4.6): the one showing the current workspace.
    public var focusedScreen: Screen? { screen(for: currentWorkspace) }

    /// The current workspace's strip on the focused display.
    public func stripMap() -> StripMap? {
        let n = currentWorkspace
        guard let s = screen(for: n) else { return nil }
        let a = area(s)
        let columns = zip(ws(n).columns, stripLayout(n, on: s)).map { col, pos in
            StripMap.Column(x: pos.x, width: pos.width, windows: col.windows.compactMap { id in
                windows[id].map { StripMap.Window(id: id, pid: $0.pid, title: $0.title, isFullscreen: $0.isFullscreen) }
            })
        }
        return StripMap(workspace: n, columns: columns, viewWidth: a.width, viewHeight: a.height)
    }

    /// Every workspace, 1–9, as seen from the focused display.
    public func workspaceMap() -> [WorkspaceMapEntry] {
        let here = screen(for: currentWorkspace)?.key
        return workspaces.map { w in
            var pids: [Int32] = []
            for id in w.columns.flatMap(\.windows) + w.floating {
                if let p = windows[id]?.pid, !pids.contains(p) { pids.append(p) }
            }
            let other = w.number != currentWorkspace
            return WorkspaceMapEntry(number: w.number, pids: pids, isEmpty: w.isEmpty,
                                     isShownElsewhere: other && isShown(w.number),
                                     isPinnedElsewhere: other && pinnedDisplay(w.number).map { $0.key != here } == true)
        }
    }

    /// Where focus is now.
    public var swipeTarget: SwipeTarget {
        let column = focusedTile().flatMap { $0.workspace == currentWorkspace ? $0.column : nil }
        return SwipeTarget(workspace: currentWorkspace, column: column, viewOffset: ws(currentWorkspace).viewOffset)
    }

    /// Where focus would be after `command`, worked out by running it on a copy of the model:
    /// the same path a swipe takes, so the preview can't disagree with it (edges, floating
    /// focus, skip-empty, wrap, pins, other displays). This model is left as it was.
    public func swipeTarget(after command: Command, at time: TimeInterval) -> SwipeTarget {
        var copy = self
        _ = copy.handle(.command(command), at: time)
        return copy.swipeTarget
    }
}

/// The strip scaled into the preview: a rectangle per column in proportion to its width,
/// stacked windows split top to bottom, and the view. Map coordinates have their origin at
/// the top left, y down, in points.
public struct MiniMap: Equatable, Sendable {
    /// Map points per strip point.
    public var scale: Double
    public var size: Size
    public var columns: [Rect]
    /// Each column's windows, top to bottom.
    public var windows: [[Rect]]
    /// The strip position at the map's left edge.
    public var origin: Double
    public var viewWidth: Double

    /// - Parameters:
    ///   - views: every scroll position the map must show the view at (now, and after the
    ///     step the swipe may take), so it doesn't have to be rebuilt when the view moves.
    ///   - fitting: the largest the map may be. It keeps the display's proportions.
    ///   - spacing: map points between columns and between stacked windows, so they stay
    ///     apart however small the scale or the gaps.
    public init(_ strip: StripMap, views: [Double], fitting limit: Size, spacing: Double = 3) {
        let lo = min(0, views.min() ?? 0)
        let hi = max(strip.end, (views.max() ?? 0) + strip.viewWidth)
        let span = max(hi - lo, 1), height = max(strip.viewHeight, 1)
        scale = min(limit.width / span, limit.height / height)
        size = Size(width: (span * scale).rounded(), height: (height * scale).rounded())
        origin = lo
        viewWidth = strip.viewWidth
        let s = scale, h = size.height
        columns = strip.columns.map { c in
            let w = max(c.width * s - spacing, 1)
            return Rect(x: (c.x - lo) * s + (c.width * s - w) / 2, y: 0, width: w, height: h)
        }
        windows = zip(strip.columns, columns).map { c, r in
            let n = Double(max(c.windows.count, 1))
            let each = max((r.height - spacing * (n - 1)) / n, 1)
            return c.windows.indices.map { i in
                Rect(x: r.x, y: Double(i) * (each + spacing), width: r.width, height: each)
            }
        }
    }

    /// The view at scroll position `offset`.
    public func viewport(at offset: Double) -> Rect {
        Rect(x: (offset - origin) * scale, y: 0, width: viewWidth * scale, height: size.height)
    }

    /// Where the preview sits on the focused display (AX coordinates): centred across the
    /// visible frame, `margin` above its bottom, so it stays clear of the Dock and of the
    /// middle of the screen, where the windows you're looking at and the pointer's warp
    /// target are.
    public static func placement(_ size: Size, on s: Screen, margin: Double) -> Rect {
        let v = s.visibleFrame
        return Rect(x: v.midX - size.width / 2, y: v.maxY - margin - size.height,
                    width: size.width, height: size.height).rounded()
    }
}
