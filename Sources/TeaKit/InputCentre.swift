import AppKit
import ApplicationServices
import os

/// The event taps every module registers with (design 2.2). Two of them:
///  * a **session-level tap on its own thread** for key bindings, (for subscribers that ask)
///    pointer moves and clicks, and the scroll rewriter (reverse mouse scroll), so typing and
///    scrolling never wait behind the main thread;
///  * a **HID-level tap on the main run loop** for trackpad gestures and scrolling, as Paneru
///    and AeroSwipe have theirs. Touches are read with `NSEvent(cgEvent:)` inside its callback.
///    Read on the session tap's thread they never came through; read later from a copy, on the
///    main thread, they did until the Mac slept, and then every gesture decoded with no
///    fingers (step 4 test). It's rebuilt on every wake. It's appended at the tail of the HID
///    taps, so every other HID tap has run first: Caps Lock's (TeaUtils, in this app or
///    another) has added its hold modifiers, and `super` + scroll sees them.
///
/// The gesture tap and the trackpad (MultitouchSupport) run **only while some module
/// subscribes** (the WM, while it runs): a process with the utilities alone has no gesture
/// tap, reads no trackpad frames, and its wake rebuilds, re-attaches and health checks of them
/// do nothing. They start once the session tap is in and a subscriber is there, whichever
/// comes second, and stop when the last one unsubscribes. Resubscribing with the same id (the
/// WM does on every reload and check) changes nothing. Reverse mouse scroll doesn't need
/// them: the scroll rewriter is on the session tap.
///
/// Order, whichever apps the modules run in: HID taps (Caps Lock, then the WM swallowing
/// swipe scrolling and `super` + scroll), then the session tap (key bindings, then the scroll
/// rewriter). So the WM always sees a scroll's deltas as macOS made them, never reversed, and
/// only what it lets through gets reversed.
///
/// While Secure Input is on (a focused password field) macOS keeps key presses from every tap,
/// so the bindings are registered as Carbon hotkeys too; see `SecureInputHotkeys`.
///
/// Rules the tap keeps, because it sits in front of every app:
///  * **Swallow only teacup's own keys.** Spike 1 found that a session tap that swallows an
///    event stops it before Carbon hotkeys are matched, so anything else it held back would
///    silently break other apps' hotkeys (launchers among them). A key event is
///    swallowed only if its keyDown matched a registered binding; that keyDown's keyUp goes
///    with it. Everything else, flagsChanged included, passes through, and untouched apart
///    from the scroll events a scroll rewriter flips.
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
    private var tap: InputTap? {
        didSet { updateHotkeys() }
    }
    /// The bindings again, for password fields. Registered exactly while there's a tap, so
    /// without Accessibility no keys are taken for bindings that couldn't do their work.
    private lazy var hotkeys = SecureInputHotkeys { [shared] in shared.snapshot.lastSwallowed }
    /// The gesture and scroll tap (main run loop). Its state is main-actor only.
    private var gesturePort: CFMachPort?
    private var gestureSource: CFRunLoopSource?
    /// The scrolling that comes with a swallowed swipe.
    private var swipeScroll = SwipeScrollFilter()
    private var wakeRebuild: DispatchWorkItem?
    /// Swipes come from the trackpad itself while this is true (see Multitouch); otherwise
    /// from the gesture events, decoded with NSEvent.
    private var multitouchDevices = 0
    private var multitouchWatcher: MultitouchDeviceWatcher?
    private var reattachWork: DispatchWorkItem?
    /// The gesture tap and multitouch have been started for the subscribers, and not stopped
    /// since (see the type comment). What runs while it's true is exactly what ran before
    /// step 6c, when they always did.
    private var gestureInput = false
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
        updateHotkeys()
    }

    private func updateHotkeys() { hotkeys.update(tap == nil ? .empty : bindings) }

    /// For `status`.
    var hotkeySummary: String { hotkeys.summary }

    /// Lets a module flip scroll events before apps see them (reverse mouse scroll); nil
    /// removes it. One at a time: the last one set wins. It runs on the session tap's thread
    /// for every scroll event, after every HID tap (so after the WM has swallowed what it
    /// wanted), and must be quick: no locks held long, no main-thread work.
    public func setScrollRewriter(_ rewriter: ScrollRewriter?) {
        shared.update { $0.scrollRewriter = rewriter }
    }

    public var hasScrollRewriter: Bool { shared.snapshot.scrollRewriter != nil }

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
        updateGestureInput()
    }

    fileprivate func deliver(_ sample: InputSample) {
        if case .pointer = sample {
            for s in subscribers.values where s.pointer { s.handler(sample) }
        } else {
            for s in subscribers.values { s.handler(sample) }
        }
    }

    // MARK: The gesture and scroll tap

    /// Runs inside the HID tap's callback on the main thread: decode, decide, and hand the
    /// sample on asynchronously so the callback stays short. Returns whether to swallow.
    fileprivate func gestureTapEvent(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let gesturePort { CGEvent.tapEnable(tap: gesturePort, enable: true) }
            counters.disabled(byTimeout: type == .tapDisabledByTimeout)
            return false
        }
        let snap = shared.snapshot
        guard snap.wantsSamples else { return false }
        let start = TapCounters.now()
        var swallow = false
        defer { counters.handled(since: start, swallowed: swallow) }
        let time = ProcessInfo.processInfo.systemUptime
        let sample: InputSample
        if type == .scrollWheel {
            let scroll = ScrollSample(
                time: time,
                deltaX: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
                deltaY: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: ScrollSample.Phase(rawValue: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase))) ?? .none,
                momentum: ScrollSample.Momentum(rawValue: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase))) ?? .none,
                modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue)
            )
            sample = .scroll(scroll)
            if multitouchDevices > 0 { swipeScroll.gesture(at: snap.lastSwipeSample, swiping: true) }
            // Both run: the filter has to see every phase to follow the gesture.
            let fromSwipe = swipeScroll.swallows(scroll)
            swallow = snap.swallow.swallows(sample) || fromSwipe
        } else if type.rawValue == Self.gestureType, multitouchDevices > 0 {
            // The trackpad itself says how many fingers are down: swallow the gesture events
            // of a swipe (as Paneru does, so macOS has less to turn into scrolling), without
            // decoding them.
            let fingers = snap.multitouchFingers
            // Exactly the swiping count: four-finger system gestures (Mission Control) must pass.
            return snap.swallow.gestureFingers.contains(fingers)
        } else if type.rawValue == Self.gestureType {
            gestureStats.events &+= 1
            // Every finger on the pad except those lifting off. Resting ones (a thumb lying
            // still) are left out too, as AeroSwipe does, but only while some aren't resting:
            // Paneru doesn't filter them at all, and after a sleep swipes stopped with the
            // filter on (step 4), as if every finger came back flagged resting.
            typealias Decoded = (touches: [Touch], raw: Int, resting: Int)
            let decoded = autoreleasepool { () -> Decoded? in
                guard let ns = NSEvent(cgEvent: event), ns.type == .gesture else { return nil }
                let down = Array(ns.allTouches().filter { $0.phase != .ended && $0.phase != .cancelled })
                let moving = down.filter { !$0.isResting }
                let chosen = moving.isEmpty ? down : moving
                let touches = chosen.enumerated().map { i, t in
                    Touch(id: (t.identity as? NSObject)?.hash ?? i,
                          x: Double(t.normalizedPosition.x), y: Double(t.normalizedPosition.y))
                }
                return (touches, down.count, down.count - moving.count)
            }
            guard let (touches, raw, resting) = decoded else {
                gestureStats.undecoded &+= 1
                return false
            }
            gestureStats.count(raw: raw, resting: resting)
            let g = GestureSample(time: time, touches: touches, modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue))
            gestureStats.count(fingers: g.fingers)
            sample = .gesture(g)
            // Swallowed, as Paneru does: macOS then has less to turn into scrolling.
            swallow = snap.swallow.swallows(sample)
            if swallow { gestureStats.swipeFingerSamples &+= 1 }
            swipeScroll.gesture(at: time, swiping: swallow)
        } else {
            return false
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.deliver(sample) }
        }
        return swallow
    }

    /// NSEvent types with no CGEventType case. Spike 5: three-finger swipes arrive as type 29
    /// (NSEventTypeGesture) with the touches attached.
    static let gestureType: UInt32 = 29

    private func installGestureTap() -> Bool {
        let mask = (CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)) | (CGEventMask(1) << CGEventMask(Self.gestureType))
        // At the tail: see the type comment. Spike 5 and step 4 ran it at the head; nothing
        // in it depends on going before other HID taps.
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .tailAppendEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: gestureTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        gesturePort = port
        gestureSource = source
        return true
    }

    private func removeGestureTap() {
        if let gestureSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), gestureSource, .commonModes) }
        if let gesturePort {
            CGEvent.tapEnable(tap: gesturePort, enable: false)
            CFMachPortInvalidate(gesturePort)
        }
        gesturePort = nil
        gestureSource = nil
        swipeScroll = SwipeScrollFilter()
    }

    private var gestureTapEnabled: Bool {
        guard let gesturePort else { return false }
        return CFMachPortIsValid(gesturePort) && CGEvent.tapIsEnabled(tap: gesturePort)
    }

    /// After wake the trackpad comes back as a new device, and the old tap's gesture events
    /// decoded with no fingers. A fresh tap is cheap: rebuild it on wake and again shortly
    /// after, in case the trackpad came back late.
    private func rebuildGestureTap(_ reason: String) {
        guard tap != nil, gestureInput else { return }
        removeGestureTap()
        if installGestureTap() {
            inputLog.info("gesture tap rebuilt (\(reason, privacy: .public))")
        } else {
            inputLog.error("could not rebuild the gesture tap (\(reason, privacy: .public)); the health check retries")
        }
    }

    // MARK: Only when wanted

    /// Starts the gesture tap and multitouch once the session tap is in and some module has
    /// subscribed, and stops them when none has. Called on every (un)subscribe and from
    /// `install()`; idempotent, so the WM resubscribing changes nothing.
    private func updateGestureInput() {
        if subscribers.isEmpty {
            // Also after the paths that tear the session tap down, which leave multitouch
            // attached (as they always have) until the next install.
            if gestureInput || multitouchWatcher != nil { stopGestureInput() }
        } else if tap != nil, !gestureInput {
            startGestureInput()
        }
    }

    /// What `install()` did unconditionally before step 6c, in the same order.
    private func startGestureInput() {
        gestureInput = true
        if !installGestureTap() {
            inputLog.error("could not create the gesture tap; the health check retries")
        }
        startMultitouch()
        inputLog.info("gesture tap and trackpad started (subscribers: \(self.subscribers.keys.sorted().joined(separator: ", "), privacy: .public))")
    }

    private func stopGestureInput() {
        gestureInput = false
        stopMultitouch()
        removeGestureTap()
        inputLog.info("gesture tap and trackpad stopped: no module subscribes to gestures or scrolling")
    }

    /// For `status`: what the gesture tap has seen, or that there is none.
    public var gestureSummary: String {
        gestureInput ? gestureStats.summary : "off: no module takes gestures or scrolling (no gesture tap; the trackpad isn't read)"
    }

    // MARK: Multitouch

    /// Starts reading the trackpad directly, or leaves gestures to NSEvent if the private
    /// framework isn't there or has no devices.
    private func startMultitouch() {
        guard let mt = Multitouch.shared else {
            inputLog.notice("MultitouchSupport unavailable; reading swipes from gesture events")
            gestureStats.source = "gesture events"
            return
        }
        let shared = self.shared
        let centre = Unchecked(self)
        mt.setHandler { _, touches, time in
            let n = touches.count
            shared.update { s in
                s.multitouchFingers = n
                if s.swallow.gestureFingers.contains(n) { s.lastSwipeSample = time }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { centre.value.multitouchFrame(touches, time: time) }
            }
        }
        attachMultitouch("start")
        if multitouchWatcher == nil {
            multitouchWatcher = MultitouchDeviceWatcher { [weak self] in self?.scheduleReattach("a multitouch device appeared") }
        }
    }

    private func attachMultitouch(_ reason: String) {
        guard let mt = Multitouch.shared else { return }
        multitouchDevices = mt.attach()
        shared.update { $0.multitouchFingers = 0 }
        gestureStats.source = multitouchDevices > 0 ? "trackpad (\(multitouchDevices) device\(multitouchDevices == 1 ? "" : "s"))" : "gesture events (no multitouch devices)"
        inputLog.info("multitouch: \(self.multitouchDevices) device(s) attached (\(reason, privacy: .public))")
    }

    /// Wake fires several device changes at once: re-attach once they've settled.
    private func scheduleReattach(_ reason: String) {
        reattachWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.attachMultitouch(reason) }
        }
        reattachWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func stopMultitouch() {
        reattachWork?.cancel()
        reattachWork = nil
        multitouchWatcher?.stop()
        multitouchWatcher = nil
        Multitouch.shared?.setHandler(nil)
        Multitouch.shared?.detach()
        multitouchDevices = 0
    }

    private func multitouchFrame(_ touches: [Touch], time: TimeInterval) {
        gestureStats.events &+= 1
        gestureStats.count(fingers: touches.count)
        guard shared.snapshot.wantsSamples else { return }
        deliver(.gesture(GestureSample(time: time, touches: touches)))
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
        wakeRebuild?.cancel()
        wakeRebuild = nil
        stopMultitouch()
        removeGestureTap()
        gestureInput = false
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
        // The gesture tap and the trackpad, if a module has subscribed already (the WM does in
        // its start, which comes first); otherwise when one does.
        updateGestureInput()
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

    // MARK: Self-healing

    /// The HID system can invalidate taps over sleep; revive it, or rebuild it if it's gone.
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkHealth("after wake")
                self.rebuildGestureTap("wake")
                if self.gestureInput, self.multitouchDevices > 0 || Multitouch.shared != nil { self.scheduleReattach("wake") }
                self.wakeRebuild?.cancel()
                let again = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.rebuildGestureTap("3 s after wake") }
                }
                self.wakeRebuild = again
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: again)
            }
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
            removeGestureTap()
            // install() starts it again, with multitouch, as it always has.
            gestureInput = false
            tap.stop()
            self.tap = nil
            healthTimer?.invalidate()
            healthTimer = nil
            install()
            return
        }
        if gestureInput, !gestureTapEnabled {
            if let gesturePort, CFMachPortIsValid(gesturePort) {
                CGEvent.tapEnable(tap: gesturePort, enable: true)
            }
            if !gestureTapEnabled { rebuildGestureTap(reason) }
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
        removeGestureTap()
        gestureInput = false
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
        case .enabled:
            (tap?.isEnabled == false ? "NOT ENABLED (re-enabling)" : "enabled")
                + (!gestureInput ? "; no gesture tap (nothing subscribes)" : gestureTapEnabled ? "" : "; gesture tap NOT ENABLED (rebuilding)")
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
        /// Fingers on the trackpad at its last frame (Multitouch), for swallowing a swipe's
        /// gesture events.
        var multitouchFingers = 0
        /// When the trackpad last had a swiping finger count down (seconds of uptime): the
        /// scrolling around it is the swipe's.
        var lastSwipeSample: TimeInterval = -.infinity
        /// Flips scroll events on the session tap (reverse mouse scroll); nil leaves them alone.
        var scrollRewriter: ScrollRewriter?
        /// So the Carbon hotkeys can tell a new press from one the tap already ran.
        var lastSwallowed: SwallowedPress?
    }

    private let lock = OSAllocatedUnfairLock(initialState: Snapshot())

    var snapshot: Snapshot { lock.withLock { $0 } }

    func update(_ body: (inout Snapshot) -> Void) { lock.withLock { body(&$0) } }
}

/// The event tap plus the thread whose run loop delivers its events. The run loop is its own,
/// so typing never waits behind the main thread.
private final class InputTap: @unchecked Sendable {
    struct Callbacks {
        let fire: @Sendable (Binding) -> Void
        /// Hops to the main queue itself.
        let deliver: @Sendable (InputSample) -> Void
        /// Called on the main queue by the move throttle.
        let deliverMove: @Sendable (PointerSample) -> Void
    }

    static let mask: CGEventMask = {
        // Mouse moves, clicks and scrolling are in the mask whether or not anyone wants them:
        // the mask is fixed when the tap is created, and an unwanted one costs one lock read.
        let types: [UInt32] = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
                               CGEventType.flagsChanged.rawValue,
                               CGEventType.mouseMoved.rawValue, CGEventType.leftMouseDown.rawValue,
                               CGEventType.scrollWheel.rawValue]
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

    /// Sample times, in seconds of system uptime, taken when the tap sees the event, so every
    /// sample time is on the same clock. Samples are only compared with each other, and the
    /// moment the tap sees an event is close enough to when it happened.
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

    private func noteSwallowed(_ code: UInt16, isRepeat: Bool) {
        let press = SwallowedPress(keyCode: code, keyUps: SecureInputHotkeys.keyUps, time: Self.now(), isRepeat: isRepeat)
        shared.update { $0.lastSwallowed = press }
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
                    noteSwallowed(code, isRepeat: true)
                    break
                }
                // A press we let through: its keyUp must go through too.
                pressed.remove(code)
                break
            }
            swallow = true
            pressed.insert(code)
            noteSwallowed(code, isRepeat: isRepeat)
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
            // Never swallowed here: the WM's scroll handling is on the HID tap, before this.
            guard let rewrite = shared.snapshot.scrollRewriter else { break }
            let info = ScrollEventInfo(
                scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
                scrollCount: event.getIntegerValueField(.scrollWheelEventScrollCount),
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                sourcePID: Int32(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
            )
            let flip = rewrite(info)
            if flip.contains(.vertical) {
                event.flipScroll(lines: .scrollWheelEventDeltaAxis1, fixedPoint: .scrollWheelEventFixedPtDeltaAxis1,
                                 points: .scrollWheelEventPointDeltaAxis1)
            }
            if flip.contains(.horizontal) {
                event.flipScroll(lines: .scrollWheelEventDeltaAxis2, fixedPoint: .scrollWheelEventFixedPtDeltaAxis2,
                                 points: .scrollWheelEventPointDeltaAxis2)
            }
        default:
            break // flagsChanged: always passes
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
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

private extension CGEvent {
    /// Flips one scroll axis. Read everything first, then
    /// write the line delta before the others: setting it makes macOS recompute the
    /// fixed-point and point deltas, so writing those last keeps the original (smooth) values
    /// instead of the recomputed ones.
    func flipScroll(lines: CGEventField, fixedPoint: CGEventField, points: CGEventField) {
        let d = ScrollDeltas(lines: getIntegerValueField(lines),
                             fixedPoint: getDoubleValueField(fixedPoint),
                             points: getIntegerValueField(points))
        guard d != ScrollDeltas(lines: 0, fixedPoint: 0, points: 0) else { return }
        let r = d.reversed
        setIntegerValueField(lines, value: r.lines)
        setDoubleValueField(fixedPoint, value: r.fixedPoint)
        setIntegerValueField(points, value: r.points)
    }
}

private func inputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

/// The gesture and scroll tap's callback: on the main run loop, so the centre is reached
/// directly.
private func gestureTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let centre = Unmanaged<InputCentre>.fromOpaque(refcon).takeUnretainedValue()
    let swallow = MainActor.assumeIsolated { centre.gestureTapEvent(type, event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
