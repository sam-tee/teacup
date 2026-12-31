import ApplicationServices
import Carbon.HIToolbox
import Foundation
import TeaKit
import TeaUtilsCore

/// Tap-hold for the remapped Caps Lock key (F18, see `CapsLockMapping`).
///
/// A HID-level event tap on a dedicated thread, so typing never waits on the main thread, and
/// so it runs before the input centre's session tap: the window manager's key bindings see the
/// modifiers it adds (design 2.2). All state below is touched only on that thread; the public
/// methods hop onto it.
///
/// Scroll events are in the mask too, so a held Caps Lock adds its
/// modifiers to the wheel as a real modifier key would (`super` + scroll in the window
/// manager). They never decide a pending tap-hold.
final class CapsLockEngine: @unchecked Sendable {
    struct Settings: Equatable {
        var tapKey: CGKeyCode
        var tapModifiers: KeyCombo.Modifiers
        var hold: KeyCombo.Modifiers
        var timeout: TimeInterval
    }

    /// kVK_F18: what Caps Lock is mapped to.
    static let trigger: CGKeyCode = 0x4F

    /// Marks events we post so the tap lets them through untouched.
    private static let marker: Int64 = 0x5443_5550 // 'TCUP'

    private var runLoop: CFRunLoop!
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var timer: CFRunLoopTimer?
    private var machine = TapHold()
    private var settings: Settings?
    /// Secure Input was on at some point during this hold, so the release may have been hidden
    /// from the tap.
    private var secureInputDuringHold = false
    /// Kept across rebuilds of the tap, for `status`.
    let counters = TapCounters()
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.userData = CapsLockEngine.marker
        return s
    }()

    enum StartError: Error, CustomStringConvertible {
        case tapFailed
        var description: String { "could not install the Caps Lock event tap" }
    }

    /// Starts the tap thread. Not from a module's `init`: the CLI creates modules too.
    init() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            runLoop = CFRunLoopGetCurrent()
            // A run loop with no sources returns at once; this keeps it alive.
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(runLoop, keepAlive, .commonModes)
            ready.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "teacup caps lock"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    // MARK: Called from the main thread

    var isRunning: Bool { sync { [self] in tap != nil } }

    func start(_ settings: Settings) throws {
        let failed: Bool = sync { [self] in
            if tap != nil { apply(settings); return false }
            return !install(settings)
        }
        if failed { throw StartError.tapFailed }
    }

    func stop() {
        sync { [self] in
            perform(machine.reset(), proxy: nil, event: nil)
            uninstall()
            settings = nil
        }
    }

    /// Lets go of a held Caps Lock (releasing its modifiers) and forgets a pending one. For
    /// the keyboard cleaner, which is about to swallow the release.
    func releaseAll() {
        sync { [self] in perform(machine.reset(), proxy: nil, event: nil) }
    }

    enum Health { case off, healthy, reenabled, rebuilt, failed }

    /// Re-enables the tap if the system switched it off, or rebuilds it if its port was
    /// invalidated. `.failed` leaves the engine stopped. The callback re-enables after a
    /// timeout itself; this catches what it can't (no callback ever comes for a dead port).
    func ensureHealthy() -> Health {
        sync { [self] in
            guard let tap, let settings else { return .off }
            if CFMachPortIsValid(tap) {
                if CGEvent.tapIsEnabled(tap: tap) {
                    if releaseWasMissed() { perform(machine.reset(), proxy: nil, event: nil) }
                    return .healthy
                }
                perform(machine.reset(), proxy: nil, event: nil)
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) { return .reenabled }
            }
            perform(machine.reset(), proxy: nil, event: nil)
            uninstall()
            if install(settings) { return .rebuilt }
            self.settings = nil
            return .failed
        }
    }

    /// For `status`.
    var tapState: String {
        sync { [self] in
            guard let tap else { return "off" }
            guard CFMachPortIsValid(tap) else { return "INVALID" }
            return CGEvent.tapIsEnabled(tap: tap) ? "enabled" : "NOT ENABLED"
        }
    }

    /// Runs `body` on the tap thread and waits for it.
    private func sync<T>(_ body: @escaping () -> T) -> T {
        if CFRunLoopGetCurrent() === runLoop { return body() }
        var result: T!
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
            result = body()
            done.signal()
        }
        CFRunLoopWakeUp(runLoop)
        done.wait()
        return result
    }

    // MARK: Tap thread

    /// Creates and enables the tap; false if the system refused it.
    private func install(_ settings: Settings) -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged,
                                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: capsLockTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        self.settings = settings
        machine = TapHold()
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(runLoop, tapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func uninstall() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(runLoop, tapSource, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
    }

    private func apply(_ new: Settings) {
        guard new != settings else { return }
        // Let go of anything held under the old settings first.
        perform(machine.reset(), proxy: nil, event: nil)
        settings = new
    }

    fileprivate func handle(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // We may have missed the release; don't leave modifiers stuck.
            perform(machine.reset(), proxy: nil, event: nil)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            counters.disabled(byTimeout: type == .tapDisabledByTimeout)
            return Unmanaged.passUnretained(event)
        }
        let start = TapCounters.now()
        var swallowed = false
        defer { counters.handled(since: start, swallowed: swallowed) }
        guard let settings, event.getIntegerValueField(.eventSourceUserData) != Self.marker else {
            return Unmanaged.passUnretained(event)
        }

        let input: TapHold.Input
        switch type {
        case .keyDown, .keyUp:
            let isTrigger = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)) == Self.trigger
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            switch (isTrigger, type == .keyDown) {
            case (true, true): input = .triggerDown
            case (true, false): input = .triggerUp
            case (false, true): input = isRepeat ? .otherUp : .otherDown
            case (false, false): input = .otherUp
            }
        case .flagsChanged: input = .modifiers
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: input = .otherDown
        default: input = .otherUp // button ups, drags, scrolling
        }

        if releaseWasMissed() {
            perform(machine.reset(), proxy: proxy, event: event)
            event.flags.subtract(Self.flags(settings.hold))
        }
        let effects = machine.handle(input)
        perform(effects, proxy: proxy, event: event)
        if effects.contains(.swallow) {
            swallowed = true
            return nil
        }
        if effects.contains(.addHold) { event.flags.formUnion(Self.flags(settings.hold)) }
        return Unmanaged.passUnretained(event)
    }

    /// Whether Caps Lock was let go without the tap seeing it. With Secure Input on (a focused
    /// password field) macOS gives taps no key events, only clicks, scrolling and modifiers, so
    /// a hold would last until the next press. The key's own state is asked only once Secure
    /// Input has been on during the hold: an ordinary hold relies on the events alone.
    private func releaseWasMissed() -> Bool {
        guard machine.state == .held else {
            secureInputDuringHold = false
            return false
        }
        if IsSecureEventInputEnabled() { secureInputDuringHold = true }
        return secureInputDuringHold && !CGEventSource.keyState(.hidSystemState, key: Self.trigger)
    }

    /// `proxy` is set inside the tap callback: events posted through it enter the stream
    /// just after this tap, ahead of the event being handled. From timers we post at the
    /// HID level instead; the marker stops our own tap from handling them again.
    private func perform(_ effects: TapHold.Effects, proxy: CGEventTapProxy?, event: CGEvent?) {
        if effects.contains(.cancelTimer) || effects.contains(.startTimer) {
            if let timer { CFRunLoopTimerInvalidate(timer) }
            timer = nil
        }
        if effects.contains(.startTimer), let settings {
            let t = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + settings.timeout, 0, 0, 0) {
                [unowned self] _ in
                timer = nil
                perform(machine.handle(.timeout), proxy: nil, event: nil)
            }
            CFRunLoopAddTimer(runLoop, t, .commonModes)
            timer = t
        }
        guard let settings else { return }
        let base = (event?.flags ?? CGEventSource.flagsState(.hidSystemState)).intersection(Self.modifierMask)

        if effects.contains(.tap) {
            let flags = base.union(Self.flags(settings.tapModifiers))
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: settings.tapKey, keyDown: down) else { continue }
                e.flags = flags
                post(e, proxy)
            }
        }
        if effects.contains(.pressHold) {
            // One flagsChanged per modifier, like a real keyboard, so apps that track
            // modifier state (and hold+click) see them.
            var flags = base
            for m in Self.order where settings.hold.contains(m.mod) {
                flags.formUnion(m.flags)
                postModifier(m.keyCode, flags, proxy)
            }
        }
        if effects.contains(.releaseHold) {
            var flags = base.union(Self.flags(settings.hold))
            for m in Self.order.reversed() where settings.hold.contains(m.mod) {
                flags.subtract(m.flags)
                postModifier(m.keyCode, flags, proxy)
            }
        }
    }

    private func postModifier(_ keyCode: CGKeyCode, _ flags: CGEventFlags, _ proxy: CGEventTapProxy?) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) else { return }
        e.type = .flagsChanged
        e.flags = flags
        post(e, proxy)
    }

    private func post(_ e: CGEvent, _ proxy: CGEventTapProxy?) {
        if let proxy { e.tapPostEvent(proxy) } else { e.post(tap: .cghidEventTap) }
    }

    // MARK: Modifier bits

    /// Left-hand device bits (NX_DEVICEL*KEYMASK) alongside the generic ones, as a real
    /// left modifier key sets them.
    private static let order: [(mod: KeyCombo.Modifiers, keyCode: CGKeyCode, flags: CGEventFlags)] = [
        (.control, 0x3B, CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x0001)),
        (.option, 0x3A, CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x0020)),
        (.shift, 0x38, CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x0002)),
        (.command, 0x37, CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x0008)),
    ]

    /// Generic and device-dependent modifier bits; everything else (caps lock, fn,
    /// numeric pad) is left off synthetic events.
    private static let modifierMask = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue
        | CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskShift.rawValue
        | CGEventFlags.maskCommand.rawValue | 0x207F)

    static func flags(_ mods: KeyCombo.Modifiers) -> CGEventFlags {
        order.filter { mods.contains($0.mod) }.reduce(CGEventFlags()) { $0.union($1.flags) }
    }
}

private func capsLockTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<CapsLockEngine>.fromOpaque(refcon).takeUnretainedValue().handle(proxy, type, event)
}
