import AppKit
import ApplicationServices
import TeaKit
import TeaUtilsCore

/// Keyboard cleaning mode, ported from mac-utils: a HID-level event tap swallows every key,
/// modifier and media/brightness key until both ⌘ keys are held for `exit_hold` seconds, the
/// timeout expires, or the on-screen Unlock button is clicked (the mouse keeps working).
///
/// It's a separate mode with its own tap, not part of the input centre: the session tap's
/// rule is to swallow only teacup's own keys (spike 1), and this swallows everything. Its
/// tap is created when cleaning starts, at the head of the HID taps, so it runs before Caps
/// Lock's and the session tap; it's gone when cleaning ends.
///
/// Safety: the timeout timer is armed *before* the tap is installed and tears the tap down
/// on its own, independent of the overlay and the hold-⌘ logic.
@MainActor
final class KeyboardCleaner {
    enum EndReason: String { case keys, timeout, button, cancelled }

    private(set) var isActive = false
    /// Called just before the tap goes in, e.g. to let go of a held Caps Lock: the tap would
    /// swallow its release and leave the modifiers down.
    var beforeStart: (() -> Void)?
    var onChange: (() -> Void)?

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var deadline = Date()
    private var unlock = CleanerUnlock(exitHold: 2)
    private var timeoutTimer: Timer?
    private var tickTimer: Timer?
    private var windows: [NSWindow] = []
    private var overlays: [CleanerOverlayView] = []
    private var waiters: [CheckedContinuation<EndReason, Never>] = []
    private var previousApp: NSRunningApplication?

    enum StartError: Error, CustomStringConvertible {
        case permission, tapFailed
        var description: String {
            switch self {
            case .permission:
                "Accessibility permission is required. Grant it in System Settings › Privacy & Security › Accessibility, then try again."
            case .tapFailed: "could not install the keyboard event tap"
            }
        }
    }

    var remaining: TimeInterval { max(0, deadline.timeIntervalSinceNow) }

    func start(timeout: Double, exitHold: Double) throws {
        guard !isActive else { return }
        // Never prompts (TeaKit's rule).
        guard AXIsProcessTrusted() else { throw StartError.permission }

        let timeout = min(max(timeout, CleanerUnlock.timeoutRange.lowerBound), CleanerUnlock.timeoutRange.upperBound)
        deadline = Date().addingTimeInterval(timeout)
        unlock = CleanerUnlock(exitHold: exitHold)

        // 1. Safety timer first.
        let t = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop(.timeout) }
        }
        RunLoop.main.add(t, forMode: .common)
        timeoutTimer = t

        // 2. Event tap.
        beforeStart?()
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        var mask: CGEventMask = types.reduce(0) { $0 | (1 << $1.rawValue) }
        mask |= 1 << 14 // NX_SYSDEFINED: media, volume, brightness keys
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: cleanerTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            timeoutTimer?.invalidate()
            timeoutTimer = nil
            throw StartError.tapFailed
        }
        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isActive = true
        utilsLog.info("keyboard cleaner: on for up to \(Int(timeout)) s")

        // 3. UI.
        let tick = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(tick, forMode: .common)
        tickTimer = tick
        showOverlay(exitHold: exitHold)
        onChange?()
    }

    func wait() async -> EndReason {
        guard isActive else { return .cancelled }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func stop(_ reason: EndReason) {
        guard isActive else { return }
        isActive = false
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        tickTimer?.invalidate()
        tickTimer = nil
        for w in windows { w.orderOut(nil) }
        windows = []
        overlays = []
        if let previousApp, NSApp.isActive { previousApp.activate() }
        previousApp = nil
        utilsLog.info("keyboard cleaner: off (\(reason.rawValue, privacy: .public))")
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: reason) }
        onChange?()
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let progress = unlock.progress(at: now)
        for o in overlays { o.update(progress: progress, remaining: remaining) }
        if unlock.isUnlocked(at: now) { stop(.keys) }
    }

    /// Runs on the main run loop (the tap source is attached there).
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap, isActive { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type.rawValue == 14 {
            // NX_SYSDEFINED also carries some mouse-button events (subtype 7);
            // only swallow media / volume / brightness keys (subtype 8).
            return NSEvent(cgEvent: event)?.subtype.rawValue == 8 ? nil : Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged {
            unlock.flagsChanged(event.flags.rawValue, at: ProcessInfo.processInfo.systemUptime)
        }
        return nil // swallow
    }

    // MARK: Overlay

    private func showOverlay(exitHold: Double) {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        NSApp.activate()
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.level = .screenSaver
            w.backgroundColor = .clear
            w.isOpaque = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = CleanerOverlayView(exitHold: exitHold) { [weak self] in self?.stop(.button) }
            view.update(progress: 0, remaining: remaining)
            w.contentView = view
            w.orderFrontRegardless()
            windows.append(w)
            overlays.append(view)
        }
        windows.first?.makeKey()
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private func cleanerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
{
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let cleaner = Unmanaged<KeyboardCleaner>.fromOpaque(refcon).takeUnretainedValue()
    return MainActor.assumeIsolated { cleaner.handle(type, event) }
}

/// mac-utils' overlay, in AppKit (no SwiftUI, design 1): a dimmed screen with what to do, the
/// both-⌘ progress, the countdown and an Unlock button.
private final class CleanerOverlayView: NSView {
    private let progress = NSProgressIndicator()
    private let countdown = NSTextField(labelWithString: "")
    private let onUnlock: () -> Void

    init(exitHold: Double, onUnlock: @escaping () -> Void) {
        self.onUnlock = onUnlock
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.94).cgColor
        appearance = NSAppearance(named: .darkAqua)

        let icon = NSImageView()
        if let image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Keyboard") {
            icon.image = image.withSymbolConfiguration(.init(pointSize: 72, weight: .light))
        }
        icon.contentTintColor = .white

        let title = label("Keyboard locked for cleaning", size: 28, weight: .semibold, alpha: 1)
        let hold = Int(exitHold.rounded())
        let hint = label("Hold both ⌘ keys for \(hold) second\(hold == 1 ? "" : "s") to unlock", size: 15, weight: .regular, alpha: 0.75)

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalToConstant: 260).isActive = true

        countdown.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        countdown.textColor = NSColor.white.withAlphaComponent(0.6)

        let button = NSButton(title: "Unlock", target: self, action: #selector(unlockClicked))
        button.controlSize = .large
        button.bezelStyle = .push

        let stack = NSStackView(views: [icon, title, hint, progress, countdown, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        stack.setCustomSpacing(26, after: countdown)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = NSColor.white.withAlphaComponent(alpha)
        l.alignment = .center
        return l
    }

    func update(progress value: Double, remaining: TimeInterval) {
        progress.doubleValue = value
        progress.alphaValue = value > 0 ? 1 : 0.25
        countdown.stringValue = "Unlocks automatically in \(CleanerUnlock.countdown(remaining))"
    }

    @objc private func unlockClicked() { onUnlock() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
