import Foundation
import TeaKit
import TeaWMCore

/// Turns trackpad swipes and `super` + scroll into commands (design 4.2). Pure, so its
/// direction conventions are tested.
public struct GestureMapper {
    public var swipes: SwipeRecogniser
    public var direction: WMSettings.SwipeDirection
    public var superModifiers: KeyCombo.Modifiers

    /// A continuous (trackpad or Magic Mouse) scroll fires once it has travelled this far, in
    /// points, and then not again until the gesture ends: one gesture, one step.
    public static let scrollThreshold = 30.0
    /// A continuous scroll without phases ends after this long without events.
    static let scrollIdle: TimeInterval = 0.3

    private var scrolled = (x: 0.0, y: 0.0)
    private var scrollFired = false
    private var lastScroll: TimeInterval = -1

    public init(fingers: Int = 3, direction: WMSettings.SwipeDirection = .natural, superModifiers: KeyCombo.Modifiers = KeyCombo.defaultSuper) {
        swipes = SwipeRecogniser(fingers: fingers)
        self.direction = direction
        self.superModifiers = superModifiers
    }

    /// Paneru's natural convention: fingers moving left focus the column to the right, as if
    /// dragging the strip; up is the next workspace. `reversed` flips left and right only.
    public func command(for swipe: SwipeDirection) -> Command {
        let natural = direction == .natural
        switch swipe {
        case .left: return .focus(natural ? .right : .left)
        case .right: return .focus(natural ? .left : .right)
        case .up: return .workspaceNext
        case .down: return .workspacePrev
        }
    }

    public mutating func gesture(_ g: GestureSample) -> Command? {
        swipes.feed(g).map(command(for:))
    }

    /// The swipe in progress at `time`, for the preview; nil once it's over.
    public func swipeProgress(at time: TimeInterval) -> SwipeProgress? {
        swipes.progress(at: time)
    }

    /// `super` + scroll: one notch of a wheel, or one scroll gesture, is one step. Horizontal
    /// moves focus, vertical switches workspace, in the same sense as swipes (content moving
    /// left, as fingers moving left under natural scrolling, focuses right).
    ///
    /// The deltas are always as macOS made them, never reversed by the utilities' reverse
    /// mouse scroll: that runs on the session tap, after the HID tap that reads and swallows
    /// these, whichever apps the two modules run in (design 2.2). So a wheel's direction here
    /// follows macOS's Natural scrolling setting only.
    public mutating func scroll(_ s: ScrollSample) -> Command? {
        guard s.modifiers == superModifiers else {
            resetScroll()
            return nil
        }
        guard s.continuous else {
            return step(dx: s.deltaX, dy: s.deltaY)
        }
        // The fling after the fingers lift belongs to the gesture that already stepped.
        guard s.momentum == .none else { return nil }
        if s.phase == .began || s.phase == .mayBegin || (s.phase == .none && s.time - lastScroll > Self.scrollIdle) {
            resetScroll()
        }
        lastScroll = s.time
        scrolled.x += s.deltaX
        scrolled.y += s.deltaY
        var out: Command?
        if !scrollFired, max(abs(scrolled.x), abs(scrolled.y)) >= Self.scrollThreshold {
            scrollFired = true
            out = step(dx: scrolled.x, dy: scrolled.y)
        }
        if s.phase == .ended || s.phase == .cancelled { resetScroll() }
        return out
    }

    private func step(dx: Double, dy: Double) -> Command? {
        if dx == 0, dy == 0 { return nil }
        if abs(dy) >= abs(dx) { return dy < 0 ? .workspaceNext : .workspacePrev }
        return .focus(dx < 0 ? .right : .left)
    }

    private mutating func resetScroll() {
        scrolled = (0, 0)
        scrollFired = false
    }
}
