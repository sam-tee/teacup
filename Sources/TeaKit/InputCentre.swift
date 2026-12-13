import AppKit
import ApplicationServices
import os

/// The one session-level event tap every module registers with (design 2.2): key bindings,
/// trackpad gestures, scrolling, and (for subscribers that ask) pointer moves and clicks.
///
/// Rules the tap keeps, because it sits in front of every app:
///  * **Swallow only teacup's own keys.** Spike 1 found that a session tap that swallows an
///    event stops it before Carbon hotkeys are matched, so anything else it held back would
///    silently break other apps' hotkeys (mac-utils' launchers among them). A key event is
///    swallowed only if its keyDown matched a registered binding; that keyDown's keyUp goes
///    with it. Everything else, flagsChanged included, passes through untouched.
///  * **Never do work in the callback.** It runs on its own thread, matches with one
///    dictionary lookup, and hands actions and samples to the main actor.
///  * **Heal itself.** macOS disables a tap that is slow or that it distrusts; the callback
///    re-enables it at once, and a periodic check catches a tap that died silently.
///  * **Never prompt.** Without Accessibility it waits, polling, and says so in `status`; the
///    grant is the user's to give from the menu or System Settings.
@MainActor
public final class InputCentre {
    public enum TapState: Equatable {
        case notStarted
        case waitingForAccessibility
        case enabled
        /// macOS disabled it and it wouldn't come back; the health check keeps trying.
        case disabled
        /// Accessibility is granted but the tap couldn't be created; retried on the poll.
        case failed
    }

    public private(set) var state: TapState = .notStarted {
        didSet { if state != oldValue { onStateChange?() } }
    }
    /// For the warnings registry and the menu.
    var onStateChange: (() -> Void)?

    let counters = TapCounters()
    /// What the gesture events decoded to, for `status`: where swipes stop if they do.
    public private(set) var gestureStats = GestureStats()
    private let shared = TapShared()
    private var tap: InputTap?
    private var pollTimer: Timer?
    private var healthTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var reportedDisables: UInt64 = 0

    private struct Subscriber {
        let swallow: SwallowRule
        let pointer: Bool
        let handler: @MainActor (InputSample) -> Void
    }
    private var subscribers: [String: Subscriber] = [:]

    /// How often to look for the Accessibility grant while waiting for it.
    static let accessibilityPoll: TimeInterval = 3

    init() {}

    // MARK: Registration

    /// The bindings in force. Called with a freshly built table on every config that comes
    /// into force; the tap sees the old table or the new one, never a mixture.
    public var bindings: BindingTable { shared.snapshot.table }

    func setBindings(_ table: BindingTable) {
        shared.update { $0.table = table }
    }

    /// Delivers every gesture and scroll sample to `handler` on the main actor, until
    /// `unsubscribe(id:)`. `swallow` says which of them other apps must not see; it's fixed
    /// when subscribing, because the tap decides on its own thread before the handler runs.
    /// Subscribing again with the same `id` replaces the earlier subscription.
    ///
    /// With `pointer`, the handler also gets mouse moves (throttled to about 60 a second, the
    /// latest position always delivered) and left mouse-downs. Those always pass through to
    /// other apps. Samples from the tap reach the main actor in the order they happened, so a
    /// click arrives before anything an app does in response to it.
    public func subscribe(id: String, swallow: SwallowRule = .none, pointer: Bool = false,
                          handler: @escaping @MainActor (InputSample) -> Void) {
        subscribers[id] = Subscriber(swallow: swallow, pointer: pointer, handler: handler)
        publishSubscribers()
    }

    public func unsubscribe(id: String) {
        subscribers[id] = nil
        publishSubscribers()
    }

    public var subscriberCount: Int { subscribers.count }

    private func publishSubscribers() {
        let rule = subscribers.values.reduce(SwallowRule.none) { $0.union($1.swallow) }
        let wanted = !subscribers.isEmpty
        let pointer = subscribers.values.contains { $0.pointer }
        shared.update {
            $0.swallow = rule
            $0.wantsSamples = wanted
            $0.wantsPointer = pointer
        }
    }

    /// Touches are read here, on the main thread, as the spike and AeroSwipe read them. On the
    /// tap's own thread `NSEvent(cgEvent:)` gave no three-finger touches at all in the first
    /// test day (swipes never registered, and almost nothing was swallowed).
    ///
    /// The touches are AeroSwipe's choice: every touch on the pad except resting ones (a palm
    /// or thumb lying still) and those lifting off.
    fileprivate func gestureEvent(_ event: CGEvent, time: TimeInterval) {
        gestureStats.events &+= 1
        guard let ns = NSEvent(cgEvent: event), ns.type == .gesture else {
            gestureStats.undecoded &+= 1
            return
        }
        let touches = ns.allTouches()
            .filter { !$0.isResting && $0.phase != .ended && $0.phase != .cancelled }
            .enumerated().map { i, t in
                Touch(id: (t.identity as? NSObject)?.hash ?? i,
                      x: Double(t.normalizedPosition.x), y: Double(t.normalizedPosition.y))
            }
        let sample = GestureSample(time: time, touches: touches, modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue))
        gestureStats.count(fingers: sample.fingers)
        if shared.snapshot.swallow.gestureFingers.contains(sample.fingers) {
            gestureStats.swipeFingerSamples &+= 1
            shared.update { $0.lastSwipeSample = max($0.lastSwipeSample, time) }
        }
        deliver(.gesture(sample))
    }

    fileprivate func deliver(_ sample: InputSample) {
        if case .pointer = sample {
            for s in subscribers.values where s.pointer { s.handler(sample) }
        } else {
            for s in subscribers.values { s.handler(sample) }
        }
    }

    // MARK: Lifecycle

    func start() {
        observeWake()
        install()
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        healthTimer?.invalidate()
        healthTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        tap?.stop()
        tap = nil
        state = .notStarted
    }

    /// Installs the tap if Accessibility allows it, otherwise waits for the grant. Only ever
    /// asks `AXIsProcessTrusted()`, which doesn't prompt.
    private func install() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else {
            if state != .waitingForAccessibility {
                inputLog.notice("no Accessibility permission; key bindings and gestures are off until it is granted")
            }
            state = .waitingForAccessibility
            startPolling()
            return
        }
        let centre = Unchecked(self)
        let callbacks = InputTap.Callbacks(
            fire: { binding in
                DispatchQueue.main.async { MainActor.assumeIsolated { binding.action() } }
            },
            deliver: { sample in
                DispatchQueue.main.async { MainActor.assumeIsolated { centre.value.deliver(sample) } }
            },
            deliverGesture: { event, time in
                let e = Unchecked(event)
                DispatchQueue.main.async { MainActor.assumeIsolated { centre.value.gestureEvent(e.value, time: time) } }
            },
            deliverMove: { sample in
                MainActor.assumeIsolated { centre.value.deliver(.pointer(sample)) }
            }
        )
        guard let t = InputTap(shared: shared, counters: counters, callbacks: callbacks) else {
            if state != .failed { inputLog.error("could not create the input tap; retrying every \(Self.accessibilityPoll) s") }
            state = .failed
            startPolling()
            return
        }
        tap = t
        pollTimer?.invalidate()
        pollTimer = nil
        startHealthChecks()
        state = .enabled
        inputLog.info("input tap installed")
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let t = Timer(timeInterval: Self.accessibilityPoll, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.install() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    // MARK: Self-healing (as mac-utils' ScrollReverser)

    /// The HID system can invalidate taps over sleep; revive it, or rebuild it if it's gone.
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth("after wake") }
        }
    }

    /// Catches a tap the system disabled or invalidated without telling the callback, and a
    /// revoked Accessibility grant (the tap then simply stops seeing keys).
    private func startHealthChecks() {
        guard healthTimer == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth("periodic check") }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        healthTimer = t
    }

    private func checkHealth(_ reason: String) {
        counters.logNewDisables(reported: &reportedDisables)
        guard let tap else { return }
        guard AXIsProcessTrusted() else {
            inputLog.warning("Accessibility was revoked (\(reason, privacy: .public)); removing the input tap until it is granted again")
            tap.stop()
            self.tap = nil
            healthTimer?.invalidate()
            healthTimer = nil
            install()
            return
        }
        if tap.isEnabled {
            state = .enabled
            return
        }
        if tap.reenable() {
            counters.reenabledByHealthCheck()
            inputLog.info("input tap was disabled (\(reason, privacy: .public)); re-enabled it")
            state = .enabled
            return
        }
        inputLog.info("input tap would not re-enable (\(reason, privacy: .public)); recreating it")
        tap.stop()
        self.tap = nil
        install()
        if self.tap != nil { counters.reenabledByHealthCheck() } else { state = .disabled }
    }

    // MARK: Status

    public var stateDescription: String {
        switch state {
        case .notStarted: "not started"
        case .waitingForAccessibility: "waiting for Accessibility (checking every \(Int(Self.accessibilityPoll)) s)"
        case .enabled: tap?.isEnabled == false ? "NOT ENABLED (re-enabling)" : "enabled"
        case .disabled: "disabled by macOS (retrying)"
        case .failed: "could not be created (retrying)"
        }
    }
}

/// Carries a main-actor object into a `@Sendable` closure that only touches it on the main
/// actor.
private struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// What the tap thread reads on every event, under an unfair lock: a few pointer copies, no
/// allocation.
final class TapShared: @unchecked Sendable {
    struct Snapshot {
        var table: BindingTable = .empty
        var swallow: SwallowRule = .none
        /// Any subscribers at all; without them scroll and gesture events pass straight through
        /// without being decoded.
        var wantsSamples = false
        /// Any subscriber that asked for pointer samples; without one, mouse events pass
        /// straight through.
        var wantsPointer = false
        /// When the main thread last decoded a gesture event with a swallowed finger count
        /// (seconds of uptime, as the tap stamped it): the scrolling around it is the swipe's.
        var lastSwipeSample: TimeInterval = -.infinity
    }

    private let lock = OSAllocatedUnfairLock(initialState: Snapshot())

    var snapshot: Snapshot { lock.withLock { $0 } }

    func update(_ body: (inout Snapshot) -> Void) { lock.withLock { body(&$0) } }
}

/// The event tap plus the thread whose run loop delivers its events. Adapted from mac-utils'
/// ScrollReverser: the run loop is its own, so typing never waits behind the main thread.
private final class InputTap: @unchecked Sendable {
    struct Callbacks {
        let fire: @Sendable (Binding) -> Void
        /// Hops to the main queue itself.
        let deliver: @Sendable (InputSample) -> Void
        /// A copy of a gesture event and when the tap saw it; hops to the main queue itself.
        let deliverGesture: @Sendable (CGEvent, TimeInterval) -> Void
        /// Called on the main queue by the move throttle.
        let deliverMove: @Sendable (PointerSample) -> Void
    }

    /// NSEvent types with no CGEventType case. Spike 5: three-finger swipes arrive as type 29
    /// (NSEventTypeGesture) with the touches attached.
    static let gestureType: UInt32 = 29

    static let mask: CGEventMask = {
        // Mouse moves and clicks are in the mask whether or not anyone wants them: the mask is
        // fixed when the tap is created, and an unwanted one costs one lock read.
        let types: [UInt32] = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
                               CGEventType.flagsChanged.rawValue, CGEventType.scrollWheel.rawValue, gestureType,
                               CGEventType.mouseMoved.rawValue, CGEventType.leftMouseDown.rawValue]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }()

    // Written once in init, before the thread starts; read-only afterwards.
    private var port: CFMachPort!
    private var source: CFRunLoopSource!
    private var runLoop: CFRunLoop?
    private let shared: TapShared
    private let counters: TapCounters
    private let callbacks: Callbacks
    private let moves: MoveThrottle
    private let ready = DispatchSemaphore(value: 0)

    /// Keycodes whose keyDown was swallowed and whose keyUp hasn't come yet. Tap thread only.
    /// Matching the keyUp by keycode rather than by modifiers matters: people let go of ctrl
    /// before the key, and a config reload can land between down and up.
    private var pressed: Set<UInt16> = []
    /// The scrolling that comes with a swallowed swipe. Tap thread only.
    private var swipeScroll = SwipeScrollFilter()

    /// Sample times, in seconds of system uptime. Not `CGEvent.timestamp`, which is
    /// documented as nanoseconds but reportedly in mach ticks on Apple silicon (41.7 ns each).
    /// Samples are only compared with each other, so when the tap sees an event is close enough.
    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    init?(shared: TapShared, counters: TapCounters, callbacks: Callbacks) {
        self.shared = shared
        self.counters = counters
        self.callbacks = callbacks
        self.moves = MoveThrottle(deliver: callbacks.deliverMove)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: Self.mask, callback: inputTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        else { return nil }
        self.port = port
        self.source = source

        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            // If the system invalidates the port, its source goes and a run loop with no
            // sources returns at once; this keeps the thread until stop() so the health check
            // can see the dead tap and replace it.
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(loop, keepAlive, .commonModes)
            CFRunLoopAddSource(loop, source, .commonModes)
            runLoop = loop
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun() // until stop()
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFRunLoopTimerInvalidate(keepAlive)
        }
        thread.name = "teacup input tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    /// Valid and enabled. Asks the window server, so keep it off the tap thread.
    var isEnabled: Bool { CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port) }

    /// Returns whether the tap is enabled afterwards. Not for the tap thread.
    func reenable() -> Bool {
        guard CFMachPortIsValid(port) else { return false }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        return CGEvent.tapIsEnabled(tap: port)
    }

    func stop() {
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    /// Runs on the tap thread, for every event in the mask: keep it short.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        // Control messages, not real events: re-enable and pass through. One window-server
        // call and no checks; the periodic health check confirms it worked.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            CGEvent.tapEnable(tap: port, enable: true)
            counters.disabled(byTimeout: type == .tapDisabledByTimeout)
            // We may have missed keyUps while disabled; don't hold on to keys for ever.
            pressed.removeAll()
            return Unmanaged.passUnretained(event)
        }
        let start = TapCounters.now()
        var swallow = false
        defer { counters.handled(since: start, swallowed: swallow) }

        switch type {
        case .keyDown:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            guard let binding = shared.snapshot.table.match(keyCode: code, eventFlags: event.flags.rawValue) else {
                // Still holding a bound key after letting go of its modifiers: its repeats
                // belong to the binding, not to the focused app.
                if isRepeat, pressed.contains(code) {
                    swallow = true
                    break
                }
                // A press we let through: its keyUp must go through too.
                pressed.remove(code)
                break
            }
            swallow = true
            pressed.insert(code)
            if !isRepeat || binding.repeats { callbacks.fire(binding) }
        case .keyUp:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            swallow = pressed.remove(code) != nil
        case .mouseMoved, .leftMouseDown:
            // Never swallowed. Moves are throttled here, before the hop to the main queue, so a
            // fast mouse can't flood it; clicks go at once, ahead of the app's reaction.
            let snap = shared.snapshot
            guard snap.wantsPointer else { break }
            let loc = event.location
            let sample = PointerSample(kind: type == .mouseMoved ? .moved : .leftDown,
                                       time: Self.now(), x: Double(loc.x), y: Double(loc.y),
                                       modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue))
            if type == .mouseMoved {
                moves.offer(sample)
            } else {
                callbacks.deliver(.pointer(sample))
            }
        case .scrollWheel:
            let snap = shared.snapshot
            guard snap.wantsSamples else { break }
            let scroll = scrollSample(event)
            let sample = InputSample.scroll(scroll)
            swipeScroll.gesture(at: snap.lastSwipeSample, swiping: true)
            // Both run: the filter has to see every phase to follow the gesture.
            let fromSwipe = swipeScroll.swallows(scroll)
            swallow = snap.swallow.swallows(sample) || fromSwipe
            callbacks.deliver(sample)
        default:
            guard type.rawValue == Self.gestureType else { break } // flagsChanged: always passes
            let snap = shared.snapshot
            // Passed through: apps only see these touches if they ask for them, and deciding
            // would mean decoding here. The scrolling a swipe causes is what gets swallowed.
            guard snap.wantsSamples, let copy = event.copy() else { break }
            callbacks.deliverGesture(copy, Self.now())
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    private func scrollSample(_ event: CGEvent) -> ScrollSample {
        ScrollSample(
            time: Self.now(),
            deltaX: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
            deltaY: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
            continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
            phase: ScrollSample.Phase(rawValue: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase))) ?? .none,
            momentum: ScrollSample.Momentum(rawValue: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase))) ?? .none,
            modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue)
        )
    }
}

/// Coalesces mouse moves to at most one delivery per frame (about 60 Hz). Each delivery
/// carries the latest position, so the pointer's resting place is never lost, which hover
/// focus depends on.
private final class MoveThrottle: @unchecked Sendable {
    static let intervalNs: UInt64 = 16_666_667

    private struct State {
        var latest: PointerSample?
        var scheduled = false
        var lastDeliveredNs: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let deliver: @Sendable (PointerSample) -> Void

    init(deliver: @escaping @Sendable (PointerSample) -> Void) { self.deliver = deliver }

    /// Tap thread: one lock, and at most one dispatch per frame.
    func offer(_ sample: PointerSample) {
        let now = TapCounters.now()
        let delay: UInt64? = state.withLock { s in
            s.latest = sample
            if s.scheduled { return nil }
            s.scheduled = true
            let due = s.lastDeliveredNs &+ Self.intervalNs
            return due > now ? due - now : 0
        }
        guard let delay else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(delay))) { [self] in
            let latest: PointerSample? = state.withLock { s in
                let l = s.latest
                s.latest = nil
                s.scheduled = false
                s.lastDeliveredNs = TapCounters.now()
                return l
            }
            if let latest { deliver(latest) }
        }
    }
}

private func inputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
