import Foundation
import TeaKit
import Testing

/// Fixtures from spike 5 (docs/spikes.md): three-finger gesture events with no phase, average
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

    @Test func fingerCountChangeEndsTheSwipe() {
        var r = SwipeRecogniser()
        var f = Fingers()
        var samples = [f.sample, f.move(-0.04, 0), f.move(-0.04, 0)] // 0.08
        // One finger lifts and lands again: travel before it doesn't count.
        let three = f.positions
        f.positions.removeLast()
        samples.append(f.move(-0.02, 0))
        f.positions.append((3, three[2].x - 0.02, three[2].y))
        samples.append(f.sample)
        samples += [f.move(-0.04, 0), f.move(-0.04, 0)] // 0.08 again
        #expect(run(&r, samples) == [])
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

    @Test func emptyTouchListEndsTheSwipe() {
        var r = SwipeRecogniser()
        var f = Fingers()
        _ = run(&r, [f.sample, f.move(-0.06, 0)])
        #expect(r.isTracking)
        #expect(r.feed(GestureSample(time: f.time + 0.01, touches: [])) == nil)
        #expect(!r.isTracking)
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
}
