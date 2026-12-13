import AppKit

// Test 5: with macOS's own three-finger swipes off, what does the session tap get for a
// three-finger swipe? Logs gesture and scroll events with their phases and, for gesture
// events, the touches and how far the fingers moved since the last event.

// NSEvent types that have no CGEventType case. The tap mask needs them as raw bits.
private enum GestureType: UInt32 {
    case rotate = 18, beginGesture = 19, endGesture = 20, gesture = 29, magnify = 30, swipe = 31
    case smartMagnify = 32, pressure = 34, directTouch = 37
}

nonisolated(unsafe) private var lastTouches: [NSObject: CGPoint] = [:]
nonisolated(unsafe) private var fingerFilter: Int?
nonisolated(unsafe) private var showScroll = true

private func phaseName(_ p: NSEvent.Phase) -> String {
    if p.isEmpty { return "-" }
    var parts: [String] = []
    if p.contains(.mayBegin) { parts.append("mayBegin") }
    if p.contains(.began) { parts.append("began") }
    if p.contains(.stationary) { parts.append("stationary") }
    if p.contains(.changed) { parts.append("changed") }
    if p.contains(.ended) { parts.append("ended") }
    if p.contains(.cancelled) { parts.append("cancelled") }
    return parts.joined(separator: "|")
}

private let gestureCallback: CGEventTapCallBack = { _, type, event, _ in
    if handleTapDisabled(type) { return Unmanaged.passUnretained(event) }
    guard let ns = NSEvent(cgEvent: event) else {
        say("type=\(type.rawValue) (no NSEvent)")
        return Unmanaged.passUnretained(event)
    }
    let d2 = { (x: CGFloat) in String(format: "%+.3f", Double(x)) }
    switch ns.type {
    case .scrollWheel:
        guard showScroll else { break }
        say("scroll   phase=\(phaseName(ns.phase)) momentum=\(phaseName(ns.momentumPhase)) "
            + "scrollingDelta=\(d2(ns.scrollingDeltaX)),\(d2(ns.scrollingDeltaY)) delta=\(d2(ns.deltaX)),\(d2(ns.deltaY)) "
            + "precise=\(ns.hasPreciseScrollingDeltas) mods=\(modifierString(event.flags))")
    case .gesture:
        let touches = ns.touches(matching: .touching, in: nil)
        if let f = fingerFilter, touches.count != f { break }
        var current: [NSObject: CGPoint] = [:]
        var dx: CGFloat = 0, dy: CGFloat = 0, matched = 0
        for t in touches {
            let key = t.identity as! NSObject
            current[key] = t.normalizedPosition
            if let prev = lastTouches[key] {
                dx += t.normalizedPosition.x - prev.x
                dy += t.normalizedPosition.y - prev.y
                matched += 1
            }
        }
        lastTouches = current
        let avg = matched > 0 ? "avg-finger-delta=\(d2(dx / CGFloat(matched))),\(d2(dy / CGFloat(matched)))" : "avg-finger-delta=-"
        let positions = touches.map { String(format: "(%.2f,%.2f)", $0.normalizedPosition.x, $0.normalizedPosition.y) }.joined(separator: " ")
        say("gesture  fingers=\(touches.count) phase=\(phaseName(ns.phase)) \(avg) touches=\(positions)")
    case .swipe:
        say("swipe    delta=\(d2(ns.deltaX)),\(d2(ns.deltaY)) phase=\(phaseName(ns.phase))")
    case .magnify:
        say("magnify  m=\(d2(ns.magnification)) phase=\(phaseName(ns.phase))")
    case .rotate:
        say("rotate   r=\(d2(CGFloat(ns.rotation))) phase=\(phaseName(ns.phase))")
    case .beginGesture, .endGesture:
        say(ns.type == .beginGesture ? "beginGesture" : "endGesture")
    default:
        // Not every accessor is valid for every type (AppKit raises), so only the type.
        say("type=\(ns.type.rawValue)")
    }
    return Unmanaged.passUnretained(event)
}

func runGestures(_ argv: [String]) {
    var args = argv
    if let f = option(&args, "--fingers") {
        guard let n = Int(f) else { fail("--fingers expects a number") }
        fingerFilter = n
    }
    showScroll = !flag(&args, "--no-scroll")
    exitAfter(&args)
    guard args.isEmpty else { fail("unexpected argument \(args[0])") }
    reportTrust()
    var mask: CGEventMask = 1 << CGEventType.scrollWheel.rawValue
    for t in [GestureType.rotate, .beginGesture, .endGesture, .gesture, .magnify, .swipe, .smartMagnify, .pressure, .directTouch] {
        mask |= CGEventMask(1) << CGEventMask(t.rawValue)
    }
    activeTap = installTap(mask: mask, callback: gestureCallback)
    say("session tap installed for scroll and gesture events. Swipe; Ctrl-C to stop.")
    CFRunLoopRun()
}
