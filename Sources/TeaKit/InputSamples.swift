import Foundation

// Pure: Foundation only. The input centre's tap turns gesture and scroll events into these
// plain values on its own thread; subscribers get them on the main actor.

/// One finger on the trackpad. Positions are normalised to the trackpad, 0...1, with the
/// origin at the bottom left (so up is +y).
public struct Touch: Equatable, Sendable {
    /// Stable for as long as the finger stays down; tells fingers apart between samples.
    public var id: Int
    public var x: Double
    public var y: Double

    public init(id: Int, x: Double, y: Double) {
        self.id = id
        self.x = x
        self.y = y
    }
}

/// A trackpad gesture event (NSEvent type 29). Three-finger samples carry no phase (spike 5),
/// so recognisers work from the touches and their timing alone.
public struct GestureSample: Equatable, Sendable {
    /// Seconds of system uptime, when the tap saw the event.
    public var time: TimeInterval
    public var touches: [Touch]
    public var modifiers: KeyCombo.Modifiers

    public init(time: TimeInterval, touches: [Touch], modifiers: KeyCombo.Modifiers = []) {
        self.time = time
        self.touches = touches
        self.modifiers = modifiers
    }

    public var fingers: Int { touches.count }
}

/// A scroll event, from a mouse wheel or a two-finger trackpad scroll.
public struct ScrollSample: Equatable, Sendable {
    /// CGScrollPhase: the phase of a trackpad scroll. Mouse wheels have none.
    public enum Phase: Int, Sendable {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128
    }

    /// CGMomentumScrollPhase: the scrolling that carries on after the fingers lift.
    public enum Momentum: Int, Sendable {
        case none = 0, begin = 1, `continue` = 2, end = 3
    }

    public var time: TimeInterval
    /// In points, +y is content moving down (the fingers or wheel moving towards you).
    public var deltaX: Double
    public var deltaY: Double
    /// Trackpads and Magic Mice send continuous deltas; a notched wheel doesn't.
    public var continuous: Bool
    public var phase: Phase
    public var momentum: Momentum
    public var modifiers: KeyCombo.Modifiers

    public init(time: TimeInterval, deltaX: Double, deltaY: Double, continuous: Bool,
                phase: Phase = .none, momentum: Momentum = .none, modifiers: KeyCombo.Modifiers = []) {
        self.time = time
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.continuous = continuous
        self.phase = phase
        self.momentum = momentum
        self.modifiers = modifiers
    }
}

/// What a scroll rewriter (`InputCentre.setScrollRewriter`) is told about a scroll event: the
/// fields that say where it came from. The deltas aren't included: it only decides which axes
/// to flip, and TeaKit flips all three of their forms.
public struct ScrollEventInfo: Equatable, Sendable {
    /// CGScrollPhase and CGMomentumScrollPhase, raw; 0 for a mouse wheel.
    public var scrollPhase: Int64
    public var momentumPhase: Int64
    /// The trackpad's scroll count; 0 for a wheel.
    public var scrollCount: Int64
    public var continuous: Bool
    /// The process that posted the event, or 0 for the hardware.
    public var sourcePID: Int32

    public init(scrollPhase: Int64 = 0, momentumPhase: Int64 = 0, scrollCount: Int64 = 0,
                continuous: Bool = false, sourcePID: Int32 = 0) {
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.scrollCount = scrollCount
        self.continuous = continuous
        self.sourcePID = sourcePID
    }
}

/// Which axes of a scroll event to flip.
public struct ScrollFlip: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Up and down (axis 1).
    public static let vertical = ScrollFlip(rawValue: 1 << 0)
    /// Left and right (axis 2), including ⇧-scroll.
    public static let horizontal = ScrollFlip(rawValue: 1 << 1)
    public static let both: ScrollFlip = [.vertical, .horizontal]
}

/// Runs on the session tap's thread for every scroll event; see `InputCentre.setScrollRewriter`.
public typealias ScrollRewriter = @Sendable (ScrollEventInfo) -> ScrollFlip

/// The three representations of a scroll delta that a scroll event carries. Apps read
/// different ones, so a flip has to negate all of them.
public struct ScrollDeltas: Equatable, Sendable {
    public var lines: Int64
    public var fixedPoint: Double
    public var points: Int64

    public init(lines: Int64, fixedPoint: Double, points: Int64) {
        self.lines = lines
        self.fixedPoint = fixedPoint
        self.points = points
    }

    public var reversed: ScrollDeltas { .init(lines: -lines, fixedPoint: -fixedPoint, points: -points) }
}

/// The mouse pointer, for focus follows mouse and click-to-focus. Always passed through:
/// other apps must see every move and click.
public struct PointerSample: Equatable, Sendable {
    public enum Kind: Sendable {
        /// The pointer moved with no button held. Delivered at most about 60 times a second,
        /// always ending with the latest position.
        case moved
        /// The left button went down. Delivered as soon as it happens, before the app under the
        /// pointer can react to it (and so before any focus change it causes).
        case leftDown
    }

    public var kind: Kind
    /// Seconds of system uptime, when the tap saw the event.
    public var time: TimeInterval
    /// Global display coordinates: origin at the top left of the primary display, y down.
    public var x: Double
    public var y: Double
    public var modifiers: KeyCombo.Modifiers

    public init(kind: Kind, time: TimeInterval, x: Double, y: Double, modifiers: KeyCombo.Modifiers = []) {
        self.kind = kind
        self.time = time
        self.x = x
        self.y = y
        self.modifiers = modifiers
    }
}

public enum InputSample: Equatable, Sendable {
    case gesture(GestureSample)
    case scroll(ScrollSample)
    /// Only for subscribers that asked for pointer samples.
    case pointer(PointerSample)
}

/// What a subscriber wants kept from other apps. Declared up front, because the tap has to
/// decide in its callback, on its own thread, before the subscriber has seen the event.
public struct SwallowRule: Equatable, Sendable {
    /// Gesture events with exactly this many fingers, e.g. `[3]` for the WM's swipes.
    public var gestureFingers: Set<Int>
    /// Scroll events with exactly these modifiers held, e.g. `super` + scroll.
    public var scrollModifiers: Set<KeyCombo.Modifiers>

    public init(gestureFingers: Set<Int> = [], scrollModifiers: Set<KeyCombo.Modifiers> = []) {
        self.gestureFingers = gestureFingers
        self.scrollModifiers = scrollModifiers
    }

    public static let none = SwallowRule()

    public func swallows(_ sample: InputSample) -> Bool {
        switch sample {
        case .gesture(let g): gestureFingers.contains(g.fingers)
        case .scroll(let s): scrollModifiers.contains(s.modifiers)
        // Never: hover and click-to-focus only watch the pointer.
        case .pointer: false
        }
    }

    public func union(_ other: SwallowRule) -> SwallowRule {
        SwallowRule(gestureFingers: gestureFingers.union(other.gestureFingers),
                    scrollModifiers: scrollModifiers.union(other.scrollModifiers))
    }
}

public enum SwipeDirection: String, Sendable, CaseIterable {
    case left, right, up, down

    public var isHorizontal: Bool { self == .left || self == .right }
}

/// Where a swipe in progress has got to (`SwipeRecogniser.progress(at:)`), for the preview
/// that follows the fingers (design 4.2). A step is taken the moment the travel reaches the
/// threshold, never at lift, so lifting the fingers commits nothing: `steps` is every step
/// the swipe will have taken if it ended now.
public struct SwipeProgress: Equatable, Sendable {
    /// The direction it fired in, or until then the larger axis of the travel so far. Nil
    /// before the fingers have moved at all.
    public var direction: SwipeDirection?
    /// Travel along `direction` as a fraction of the threshold, 0–1: how close the next step
    /// is. 1 once it fired, since a swipe takes one step at most.
    public var fraction: Double
    /// Steps taken in this swipe: 0, or 1 once it fired.
    public var steps: Int

    public init(direction: SwipeDirection?, fraction: Double, steps: Int) {
        self.direction = direction
        self.fraction = fraction
        self.steps = steps
    }
}

/// Turns timestamped gesture samples into discrete swipes: one direction per swipe, the
/// moment the fingers have travelled far enough (design 4.2: one column per swipe).
///
/// Three-finger samples have no phase (spike 5), and they don't come alone: once macOS
/// turns the swipe into scrolling, gesture events with no touches (carrying the scroll's
/// phase) arrive between them, and a finger can briefly drop out (3, 2, 2, 3). So samples
/// with another finger count are skipped, not taken as the end of the swipe, and:
///  * a swipe **begins** on the first sample with exactly `fingers` touches;
///  * it **ends** when no such sample has arrived for `idleTimeout` (the next one then
///    starts a new swipe);
///  * it **fires** once, when the average finger travel along one axis reaches `threshold`
///    (in trackpad widths or heights), in the direction of the larger axis.
///
/// Travel is the average movement of the fingers seen in consecutive samples, matched by
/// touch ID, as the spike measured it: so a finger landing or lifting doesn't count as a jump.
/// `progress(at:)` says how far the swipe in progress has got, for the WM's preview.
public struct SwipeRecogniser: Sendable {
    public var fingers: Int
    public var threshold: Double
    public var idleTimeout: TimeInterval

    private var tracking = false
    /// The direction this swipe fired in; nil until it does.
    private var fired: SwipeDirection?
    private var lastTime: TimeInterval = 0
    private var last: [Int: (x: Double, y: Double)] = [:]
    /// Accumulated average finger travel since the swipe began.
    public private(set) var travel: (x: Double, y: Double) = (0, 0)

    /// Defaults from spike 5: a clear swipe covers 0.15–0.3 of the trackpad within 150 ms,
    /// while jitter stays well under 0.1. Samples come every 4–16 ms during a swipe.
    public init(fingers: Int = 3, threshold: Double = 0.12, idleTimeout: TimeInterval = 0.15) {
        self.fingers = fingers
        self.threshold = threshold
        self.idleTimeout = idleTimeout
    }

    public var isTracking: Bool { tracking }

    public mutating func reset() {
        tracking = false
        fired = nil
        last = [:]
        travel = (0, 0)
    }

    /// Feeds one sample; returns a direction on the sample that completes a swipe.
    public mutating func feed(_ sample: GestureSample) -> SwipeDirection? {
        guard sample.fingers == fingers else { return nil }
        defer { lastTime = sample.time }
        let positions = Dictionary(sample.touches.map { ($0.id, (x: $0.x, y: $0.y)) }, uniquingKeysWith: { a, _ in a })
        if !tracking || sample.time - lastTime > idleTimeout {
            reset()
            tracking = true
            last = positions
            return nil
        }
        var dx = 0.0, dy = 0.0, matched = 0
        for (id, p) in positions {
            guard let prev = last[id] else { continue }
            dx += p.x - prev.x
            dy += p.y - prev.y
            matched += 1
        }
        last = positions
        if matched > 0 {
            travel.x += dx / Double(matched)
            travel.y += dy / Double(matched)
        }
        guard fired == nil, max(abs(travel.x), abs(travel.y)) >= threshold else { return nil }
        let d = leading
        fired = d
        return d
    }

    /// The larger axis of the travel so far, and its sign. Ties go to horizontal.
    private var leading: SwipeDirection {
        if abs(travel.x) >= abs(travel.y) {
            return travel.x < 0 ? .left : .right
        }
        return travel.y < 0 ? .down : .up
    }

    /// The swipe in progress at `time`, or nil if there is none: no sample with `fingers`
    /// touches yet, or none for `idleTimeout`, which is when a swipe ends (there is no lift
    /// event). Pure: it reads the state the last `feed` left.
    public func progress(at time: TimeInterval) -> SwipeProgress? {
        guard tracking, time - lastTime <= idleTimeout else { return nil }
        if let fired { return SwipeProgress(direction: fired, fraction: 1, steps: 1) }
        if travel.x == 0, travel.y == 0 { return SwipeProgress(direction: nil, fraction: 0, steps: 0) }
        let d = leading
        let along = d.isHorizontal ? abs(travel.x) : abs(travel.y)
        return SwipeProgress(direction: d, fraction: min(1, along / threshold), steps: 0)
    }
}

/// Counts of what gesture events decoded to, for `status`.
public struct GestureStats: Equatable, Sendable {
    /// Where swipes are read from: the trackpad (MultitouchSupport) or gesture events.
    public var source = "gesture events"
    public var events: UInt64 = 0
    /// Not an NSEvent gesture at all.
    public var undecoded: UInt64 = 0
    /// By finger count; 5 means five or more.
    public var byFingers: [UInt64] = Array(repeating: 0, count: 6)
    /// Samples with the swiping finger count.
    public var swipeFingerSamples: UInt64 = 0
    /// By finger count before resting fingers were left out; 5 means five or more.
    public var rawByFingers: [UInt64] = Array(repeating: 0, count: 6)
    /// Fingers flagged resting, over all events.
    public var restingTouches: UInt64 = 0

    public init() {}

    public mutating func count(fingers: Int) {
        byFingers[min(max(fingers, 0), 5)] &+= 1
    }

    public mutating func count(raw: Int, resting: Int) {
        rawByFingers[min(max(raw, 0), 5)] &+= 1
        restingTouches &+= UInt64(max(resting, 0))
    }

    /// "812 events: 0 fingers 400, 2 fingers 102, 3 fingers 310"
    public var summary: String {
        var parts = byFingers.enumerated().filter { $0.element > 0 }.map { "\($0.offset)\($0.offset == 5 ? "+" : "") fingers \($0.element)" }
        if undecoded > 0 { parts.append("undecoded \(undecoded)") }
        var out = "\(source), \(events) " + (source.hasPrefix("trackpad") ? "frames" : "events") + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
        if restingTouches > 0 {
            let raw = rawByFingers.enumerated().filter { $0.element > 0 }.map { "\($0.offset)\($0.offset == 5 ? "+" : "") fingers \($0.element)" }
            out += "; with resting fingers: " + raw.joined(separator: ", ") + "; \(restingTouches) resting"
        }
        return out
    }
}

/// Keeps the scrolling a swipe causes away from the app under the pointer (design 4.2).
/// With the system's three-finger swipes off, macOS turns a three-finger swipe into ordinary
/// scroll events as well (spike 5 output: `scroll phase=began` 13 ms after the fingers start
/// moving), so the page under the pointer would scroll along with the swipe.
///
/// A scroll gesture is the swipe's when it **begins** (`began` or `mayBegin`) within
/// `window` of a gesture sample with a swallowed finger count; that decision holds for its
/// `changed` and `ended` events and for the momentum after it. Two-finger scrolling never
/// has such a sample nearby, so it passes.
public struct SwipeScrollFilter: Sendable {
    public var window: TimeInterval
    private var lastSwipeSample: TimeInterval = -.infinity
    private var swallowing = false

    public init(window: TimeInterval = 0.1) {
        self.window = window
    }

    /// Notes a gesture sample; `swiping` is whether its finger count is a swallowed one.
    public mutating func gesture(at time: TimeInterval, swiping: Bool) {
        if swiping { lastSwipeSample = max(lastSwipeSample, time) }
    }

    /// Whether to swallow this scroll event.
    public mutating func swallows(_ s: ScrollSample) -> Bool {
        let near = s.time - lastSwipeSample <= window
        if s.momentum != .none { return swallowing }
        switch s.phase {
        case .began, .mayBegin:
            swallowing = near
        case .none:
            // A wheel, or a trackpad scroll the system sent without phases.
            return near
        case .changed, .ended, .cancelled:
            // A gesture that began before the third finger landed turns into the swipe's.
            if near { swallowing = true }
        }
        return swallowing
    }
}
