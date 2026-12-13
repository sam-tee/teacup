import AppKit
import ApplicationServices
import os

/// The one session-level event tap every module registers with (design 2.2): key bindings,
/// trackpad gestures and scrolling.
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
    private let shared = TapShared()
    private var tap: InputTap?
    private var pollTimer: Timer?
    private var healthTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var reportedDisables: UInt64 = 0

    private struct Subscriber {
        let swallow: SwallowRule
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
    public func subscribe(id: String, swallow: SwallowRule = .none, handler: @escaping @MainActor (InputSample) -> Void) {
        subscribers[id] = Subscriber(swallow: swallow, handler: handler)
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
        shared.update {
            $0.swallow = rule
            $0.wantsSamples = wanted
        }
    }

    fileprivate func deliver(_ sample: InputSample) {
        for s in subscribers.values { s.handler(sample) }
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
        let deliver: @Sendable (InputSample) -> Void
    }

    /// NSEvent types with no CGEventType case. Spike 5: three-finger swipes arrive as type 29
    /// (NSEventTypeGesture) with the touches attached.
    static let gestureType: UInt32 = 29

    static let mask: CGEventMask = {
        let types: [UInt32] = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
                               CGEventType.flagsChanged.rawValue, CGEventType.scrollWheel.rawValue, gestureType]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }()

    // Written once in init, before the thread starts; read-only afterwards.
    private var port: CFMachPort!
    private var source: CFRunLoopSource!
    private var runLoop: CFRunLoop?
    private let shared: TapShared
    private let counters: TapCounters
    private let callbacks: Callbacks
    private let ready = DispatchSemaphore(value: 0)

    /// Keycodes whose keyDown was swallowed and whose keyUp hasn't come yet. Tap thread only.
    /// Matching the keyUp by keycode rather than by modifiers matters: people let go of ctrl
    /// before the key, and a config reload can land between down and up.
    private var pressed: Set<UInt16> = []

    init?(shared: TapShared, counters: TapCounters, callbacks: Callbacks) {
        self.shared = shared
        self.counters = counters
        self.callbacks = callbacks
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
        case .scrollWheel:
            let snap = shared.snapshot
            guard snap.wantsSamples else { break }
            let sample = InputSample.scroll(scrollSample(event))
            swallow = snap.swallow.swallows(sample)
            callbacks.deliver(sample)
        default:
            guard type.rawValue == Self.gestureType else { break } // flagsChanged: always passes
            let snap = shared.snapshot
            guard snap.wantsSamples, let sample = gestureSample(event) else { break }
            swallow = snap.swallow.swallows(sample)
            callbacks.deliver(sample)
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    private func scrollSample(_ event: CGEvent) -> ScrollSample {
        ScrollSample(
            time: Double(event.timestamp) / 1e9,
            deltaX: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
            deltaY: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
            continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
            phase: ScrollSample.Phase(rawValue: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase))) ?? .none,
            momentum: ScrollSample.Momentum(rawValue: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase))) ?? .none,
            modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue)
        )
    }

    /// The touches come from NSEvent, as in the spike; there is no CGEvent field for them.
    private func gestureSample(_ event: CGEvent) -> InputSample? {
        guard let ns = NSEvent(cgEvent: event), ns.type == .gesture else { return nil }
        let touches = ns.touches(matching: .touching, in: nil).enumerated().map { i, t in
            Touch(id: (t.identity as? NSObject)?.hash ?? i,
                  x: Double(t.normalizedPosition.x), y: Double(t.normalizedPosition.y))
        }
        return .gesture(GestureSample(time: Double(event.timestamp) / 1e9, touches: touches,
                                      modifiers: KeyCombo.Modifiers(eventFlags: event.flags.rawValue)))
    }
}

private func inputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
