import Foundation
import TeaKit
import Testing

/// Fixtures from spike 5: three-finger gesture events with no phase, average
/// finger deltas of about 0.015–0.09 per event, a clear swipe covering 0.15–0.3 of the trackpad
/// in under 150 ms. Left is negative x, up is positive y (origin bottom left).
private struct Fingers {
    var time: TimeInterval = 100
    var positions: [(id: Int, x: Double, y: Double)] = [(1, 0.4, 0.5), (2, 0.5, 0.52), (3, 0.6, 0.49)]
    /// Gesture events arrive about every 8–10 ms during a swipe.
    var interval: TimeInterval = 0.009

    var sample: GestureSample {
        GestureSample(time: time, touches: positions.map { Touch(id: $0.id, x: $0.x, y: $0.y) })
    }

    /// Moves every finger by (dx, dy), returning the next sample.
    mutating func move(_ dx: Double, _ dy: Double, after dt: TimeInterval? = nil) -> GestureSample {
        time += dt ?? interval
        positions = positions.map { ($0.id, $0.x + dx, $0.y + dy) }
        return sample
    }

    mutating func wait(_ dt: TimeInterval) -> GestureSample {
        move(0, 0, after: dt)
    }
}

/// A slow-then-fast-then-slow swipe as the spike logged it: 0.315 in total over 63 ms.
private let swipeDeltas = [-0.015, -0.03, -0.05, -0.09, -0.07, -0.04, -0.02]

private func run(_ r: inout SwipeRecogniser, _ samples: [GestureSample]) -> [SwipeDirection] {
    samples.compactMap { r.feed($0) }
}

/// The spike's swipe in the direction (x, y), e.g. (-1, 0) for left.
private func swipe(_ f: inout Fingers, x: Double = 0, y: Double = 0) -> [GestureSample] {
    [f.sample] + swipeDeltas.map { d in f.move(abs(d) * x, abs(d) * y) }
}

@Suite struct SwipeRecogniserTests {
    @Test func fourDirectionsOncePerSwipe() {
        for (x, y, expected) in [(-1.0, 0.0, SwipeDirection.left), (1, 0, .right), (0, 1, .up), (0, -1, .down)] {
            var r = SwipeRecogniser()
            var f = Fingers()
            #expect(run(&r, swipe(&f, x: x, y: y)) == [expected], "\(expected)")
        }
    }

    @Test func firesWhenTheThresholdIsCrossedNotAtTheEnd() {
        var r = SwipeRecogniser()
        var f = Fingers()
        #expect(r.feed(f.sample) == nil) // starts tracking
        #expect(r.feed(f.move(-0.015, 0)) == nil)
        #expect(r.feed(f.move(-0.03, 0)) == nil)
        #expect(r.feed(f.move(-0.05, 0)) == nil) // 0.095 so far
        #expect(r.feed(f.move(-0.09, 0)) == .left) // 0.185: fires here
        #expect(r.feed(f.move(-0.07, 0)) == nil) // and never again in this swipe
        #expect(r.feed(f.move(0.2, 0)) == nil) // not even when it turns round
    }

    @Test func jitterNeverFires() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var fired: [SwipeDirection] = []
        if let d = r.feed(f.sample) { fired.append(d) }
        // Half a second of resting fingers wobbling by up to 0.01 per event.
        for i in 0..<55 {
            let wobble = [0.008, -0.01, 0.004, -0.006, 0.01, -0.007][i % 6]
            if let d = r.feed(f.move(wobble, -wobble / 2)) { fired.append(d) }
        }
        #expect(fired.isEmpty)
    }

    @Test func idleGapEndsTheSwipe() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = swipe(&f, x: -1)
        // Fingers stay down but stop; no samples for 200 ms, then another swipe.
        samples.append(f.wait(0.2))
        samples += swipeDeltas.map { f.move($0, 0) }
        #expect(run(&r, samples) == [.left, .left])
    }

    @Test func shortPauseIsTheSameSwipe() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = [f.sample, f.move(-0.05, 0), f.move(-0.05, 0)]
        samples.append(f.move(-0.03, 0, after: 0.1)) // under 150 ms: carries on, 0.13
        #expect(run(&r, samples) == [.left])
    }

    @Test func slowDriftAcrossGapsNeverAddsUp() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = [f.sample]
        for _ in 0..<10 { samples.append(f.move(-0.05, 0, after: 0.2)) } // each sample starts afresh
        #expect(run(&r, samples) == [])
    }

    /// A finger dropping out for a moment (3, 2, 2, 3 in the spike's log) is the same swipe:
    /// travel before and after it adds up, and it fires once.
    @Test func fingerBlipIsTheSameSwipe() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = [f.sample, f.move(-0.04, 0), f.move(-0.04, 0)] // 0.08
        let three = f.positions
        f.positions.removeLast()
        samples.append(f.move(-0.02, 0)) // two fingers: skipped
        f.positions.append((3, three[2].x - 0.02, three[2].y))
        samples.append(f.sample)
        samples += [f.move(-0.04, 0), f.move(-0.04, 0), f.move(-0.04, 0)]
        #expect(run(&r, samples) == [.left])
    }

    /// Once macOS turns the swipe into scrolling, gesture events with no touches arrive
    /// between the three-finger ones. They used to reset the swipe on every other event, so
    /// it never got far enough to fire. Replayed from the spike's unfiltered log (2.807 s on).
    @Test func emptySamplesInBetweenAreSkipped() {
        let empty = { (t: TimeInterval) in GestureSample(time: t, touches: []) }
        let three = { (t: TimeInterval, xs: [Double]) in
            GestureSample(time: t, touches: xs.enumerated().map { Touch(id: $0.offset, x: $0.element, y: 0.5) })
        }
        let samples = [
            three(2.807, [0.67, 0.50, 0.81]),
            three(2.811, [0.65, 0.49, 0.80]),
            three(2.824, [0.64, 0.47, 0.79]),
            three(2.828, [0.63, 0.46, 0.78]),
            three(2.836, [0.61, 0.45, 0.76]),
            three(2.844, [0.59, 0.43, 0.74]), // 0.073 so far
            three(2.858, [0.58, 0.42, 0.73]),
            empty(2.858), // scroll began
            three(2.874, [0.55, 0.40, 0.71]),
            empty(2.874),
            three(2.891, [0.50, 0.37, 0.67]), // 0.147: fires
            empty(2.891),
            three(2.907, [0.46, 0.35, 0.64]),
            empty(2.924),
        ]
        var r = SwipeRecogniser()
        #expect(run(&r, samples) == [.left])
    }

    /// Lifting the fingers sends no event that says so; the swipe ends once three-finger
    /// samples stop.
    @Test func liftingEndsTheSwipeAfterTheIdleTimeout() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = swipe(&f, x: -1)
        f.positions.removeLast()
        samples.append(f.move(0, 0)) // two fingers
        samples.append(GestureSample(time: f.time + 0.005, touches: [])) // none
        f.positions.append((3, 0.6, 0.49))
        samples.append(f.move(0, 0, after: 0.2)) // down again, later
        samples += swipeDeltas.map { f.move(-$0, 0) }
        #expect(run(&r, samples) == [.left, .right])
    }

    @Test func otherFingerCountsAreIgnored() {
        for count in [1, 2, 4] {
            var r = SwipeRecogniser()
            var f = Fingers()
            f.positions = (0..<count).map { ($0, 0.3 + 0.1 * Double($0), 0.5) }
            #expect(run(&r, swipe(&f, x: -1)) == [], "\(count) fingers")
        }
        // Configured for four, four fires and three doesn't.
        var four = SwipeRecogniser(fingers: 4)
        var f = Fingers()
        #expect(run(&four, swipe(&f, x: -1)) == [])
        f.positions.append((4, 0.7, 0.5))
        #expect(run(&four, swipe(&f, x: -1)) == [.left])
    }

    @Test func dominantAxisWins() {
        var r = SwipeRecogniser()
        var f = Fingers()
        let samples = [f.sample, f.move(-0.05, 0.03), f.move(-0.05, 0.03), f.move(-0.05, 0.03)]
        #expect(run(&r, samples) == [.left]) // x 0.15 beats y 0.09
        var r2 = SwipeRecogniser()
        var g = Fingers()
        #expect(run(&r2, [g.sample, g.move(0.02, 0.07), g.move(0.02, 0.07)]) == [.up])
    }

    /// A finger whose ID changes (lifted and replaced between two events) doesn't count as
    /// having jumped across the trackpad.
    @Test func newTouchIDsDontJump() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = [f.sample, f.move(-0.01, 0)]
        f.positions[0] = (9, 0.95, 0.5)
        samples.append(f.move(0, 0))
        samples.append(f.move(-0.01, 0))
        #expect(run(&r, samples) == [])
        #expect(abs(r.travel.x + 0.02) < 1e-9)
    }

    @Test func thresholdIsConfigurable() {
        var strict = SwipeRecogniser(threshold: 0.4)
        var f = Fingers()
        #expect(run(&strict, swipe(&f, x: -1)) == []) // 0.315 < 0.4
        var loose = SwipeRecogniser(threshold: 0.04)
        var g = Fingers()
        #expect(run(&loose, [g.sample, g.move(-0.015, 0), g.move(-0.03, 0)]) == [.left])
    }
}

@Suite struct SwallowRuleTests {
    @Test func swallowsOnlyWhatWasAskedFor() {
        let rule = SwallowRule(gestureFingers: [3], scrollModifiers: [[.control, .command]])
        let three = GestureSample(time: 0, touches: (0..<3).map { Touch(id: $0, x: 0, y: 0) })
        let two = GestureSample(time: 0, touches: (0..<2).map { Touch(id: $0, x: 0, y: 0) })
        #expect(rule.swallows(.gesture(three)))
        #expect(!rule.swallows(.gesture(two)))
        let superScroll = ScrollSample(time: 0, deltaX: 0, deltaY: 3, continuous: false, modifiers: [.control, .command])
        var plain = superScroll
        plain.modifiers = []
        var more = superScroll
        more.modifiers = [.control, .command, .shift]
        #expect(rule.swallows(.scroll(superScroll)))
        #expect(!rule.swallows(.scroll(plain)))
        #expect(!rule.swallows(.scroll(more)))
        #expect(!SwallowRule.none.swallows(.gesture(three)))
        #expect(SwallowRule.none.union(rule) == rule)
    }

    /// Hover and click-to-focus watch the pointer; nothing may take it from other apps.
    @Test func pointerAlwaysPassesThrough() {
        let rule = SwallowRule(gestureFingers: [3], scrollModifiers: [[], [.control, .command]])
        for kind in [PointerSample.Kind.moved, .leftDown] {
            #expect(!rule.swallows(.pointer(PointerSample(kind: kind, time: 0, x: 10, y: 10))))
            #expect(!rule.swallows(.pointer(PointerSample(kind: kind, time: 0, x: 10, y: 10, modifiers: [.control, .command]))))
        }
    }
}

/// `#expect` can't take a mutating call.
private func take(_ f: inout SwipeScrollFilter, _ s: ScrollSample) -> Bool {
    f.swallows(s)
}

@Suite struct SwipeScrollFilterTests {
    private func scroll(_ t: TimeInterval, _ phase: ScrollSample.Phase = .changed, momentum: ScrollSample.Momentum = .none) -> ScrollSample {
        ScrollSample(time: t, deltaX: -26, deltaY: 1, continuous: true, phase: phase, momentum: momentum)
    }

    /// The spike's three-finger swipe: scrolling begins 13 ms after a three-finger sample,
    /// and everything up to the end of its momentum is the swipe's.
    @Test func swipeScrollingIsSwallowedThroughItsMomentum() {
        var f = SwipeScrollFilter()
        f.gesture(at: 2.844, swiping: true)
        #expect(take(&f, scroll(2.857, .began)))
        f.gesture(at: 2.874, swiping: true)
        #expect(take(&f, scroll(2.874)))
        #expect(take(&f, scroll(2.907, .ended)))
        #expect(take(&f, scroll(2.910, .none, momentum: .begin)))
        #expect(take(&f, scroll(3.300, .none, momentum: .continue)))
        #expect(take(&f, scroll(3.600, .none, momentum: .end)))
    }

    @Test func twoFingerScrollingPasses() {
        var f = SwipeScrollFilter()
        f.gesture(at: 1.568, swiping: false) // two fingers
        #expect(!take(&f, scroll(1.591, .began)))
        #expect(!take(&f, scroll(1.608)))
        #expect(!take(&f, scroll(1.676, .ended)))
        #expect(!take(&f, scroll(1.681, .none, momentum: .begin)))
    }

    /// A two-finger scroll well after a swipe isn't the swipe's.
    @Test func laterScrollingPasses() {
        var f = SwipeScrollFilter()
        f.gesture(at: 1.0, swiping: true)
        #expect(take(&f, scroll(1.01, .began)))
        #expect(take(&f, scroll(1.05, .ended)))
        #expect(!take(&f, scroll(2.0, .began)))
        #expect(!take(&f, scroll(2.1)))
        #expect(!take(&f, scroll(2.2, .none, momentum: .continue)))
    }

    /// A third finger landing on a two-finger scroll turns it into a swipe.
    @Test func thirdFingerTakesOverAScroll() {
        var f = SwipeScrollFilter()
        #expect(!take(&f, scroll(1.0, .began)))
        f.gesture(at: 1.05, swiping: true)
        #expect(take(&f, scroll(1.06)))
        #expect(take(&f, scroll(1.2, .ended)))
    }

    @Test func wheelScrollingPassesUnlessFingersAreSwiping() {
        var f = SwipeScrollFilter()
        let wheel = ScrollSample(time: 5, deltaX: 0, deltaY: 3, continuous: false)
        #expect(!take(&f, wheel))
        f.gesture(at: 5.95, swiping: true)
        var next = wheel
        next.time = 6
        #expect(take(&f, next))
    }
}

/// Feeds every sample, then says where the swipe stands at `time` (or just after the last one).
private func progress(_ r: inout SwipeRecogniser, _ samples: [GestureSample], at time: TimeInterval? = nil) -> SwipeProgress? {
    for s in samples { _ = r.feed(s) }
    return r.progress(at: time ?? samples.last?.time ?? 0)
}

/// Whether `p` is a swipe that hasn't fired, heading `direction`, `fraction` of the way there.
private func heading(_ p: SwipeProgress?, _ direction: SwipeDirection, _ fraction: Double) -> Bool {
    guard let p else { return false }
    return p.direction == direction && abs(p.fraction - fraction) < 1e-9 && p.steps == 0
}

/// The preview's view of a swipe (design 4.2): progress is read, never fed back, so it can't
/// change when or where a swipe fires.
@Suite struct SwipeProgressTests {
    @Test func nothingBeforeASwipe() {
        let r = SwipeRecogniser()
        #expect(r.progress(at: 100) == nil)
        var two = SwipeRecogniser()
        var f = Fingers()
        f.positions.removeLast()
        let samples = swipe(&f, x: -1)
        #expect(progress(&two, samples) == nil) // other finger counts aren't a swipe
    }

    @Test func restingFingersHaveNoDirection() {
        var r = SwipeRecogniser()
        let f = Fingers()
        #expect(progress(&r, [f.sample]) == SwipeProgress(direction: nil, fraction: 0, steps: 0))
    }

    @Test func fractionGrowsTowardsTheThreshold() {
        var r = SwipeRecogniser()
        var f = Fingers()
        let (start, a, b, c) = (f.sample, f.move(-0.03, 0), f.move(-0.03, 0), f.move(0, 0.1))
        #expect(heading(progress(&r, [start, a]), .left, 0.25))
        #expect(heading(progress(&r, [b]), .left, 0.5))
        #expect(heading(progress(&r, [c]), .up, 0.1 / 0.12)) // y now leads
    }

    @Test func firingLocksTheDirectionAndCountsTheStep() {
        var r = SwipeRecogniser()
        var f = Fingers()
        let fired = SwipeProgress(direction: .left, fraction: 1, steps: 1)
        let samples = swipe(&f, x: -1)
        #expect(progress(&r, samples) == fired)
        // Turning round after the step changes nothing: one step per swipe.
        let back = [f.move(0.3, 0), f.move(0.3, 0)]
        #expect(progress(&r, back) == fired)
    }

    /// There's no lift event: the swipe is over once its samples stop for the idle timeout,
    /// and other finger counts in between neither end it nor keep it going.
    @Test func endsAfterTheIdleTimeout() {
        var r = SwipeRecogniser()
        var f = Fingers()
        let samples = swipe(&f, x: 1)
        let end = f.time
        #expect(progress(&r, samples, at: end + 0.149)?.steps == 1)
        #expect(progress(&r, [GestureSample(time: end + 0.1, touches: [])], at: end + 0.151) == nil)
    }

    @Test func aNewSwipeStartsAfresh() {
        var r = SwipeRecogniser()
        var f = Fingers()
        _ = progress(&r, swipe(&f, x: -1))
        let (later, down) = (f.wait(0.2), f.move(0, -0.06))
        #expect(progress(&r, [later]) == SwipeProgress(direction: nil, fraction: 0, steps: 0))
        #expect(heading(progress(&r, [down]), .down, 0.5))
    }

    /// Reading progress after every sample fires exactly as feeding alone does.
    @Test func readingProgressChangesNothing() {
        var plain = SwipeRecogniser()
        var watched = SwipeRecogniser()
        var f = Fingers()
        var samples = swipe(&f, x: -1)
        samples.append(f.wait(0.2))
        samples += swipeDeltas.map { f.move(0, -$0) }
        var withProgress: [SwipeDirection] = []
        for s in samples {
            if let d = watched.feed(s) { withProgress.append(d) }
            _ = watched.progress(at: s.time)
        }
        #expect(run(&plain, samples) == withProgress)
        #expect(withProgress == [.left, .up])
    }
}
