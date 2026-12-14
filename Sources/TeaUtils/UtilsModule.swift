import AppKit
import ApplicationServices
import TeaKit
import TeaUtilsCore

let utilsLog = Log.logger("utils")

/// The utilities from mac-utils (roadmap step 6). This batch has the input-level ones:
/// Caps Lock tap-hold, reverse mouse scroll and the keyboard cleaner. Clipboard history, the
/// colour picker and sleep suspend come in later batches; their config sections are free-form
/// until then.
///
/// **Not next to mac-utils.** While mac-utils (process `MacUtils`) runs, none of them run:
/// both would remap Caps Lock (with the same F18 entry, so the HID property can't say whose
/// it is), and both would reverse the wheel, cancelling out. Checked at start, when an app
/// launches or quits, and every 5 s; they start within 5 s of mac-utils quitting. While it
/// runs, nothing here touches the Caps Lock mapping (`CapsLockController.relinquish`).
@MainActor
public final class UtilsModule: NSObject, TeaModule {
    public let id = ModuleID.utils
    public let displayName = "Utilities"

    private var host: TeaHost?
    private var started = false
    private var capsSettings = CapsLockSettings()
    private var scrollSettings = ScrollSettings()
    private var cleanerSettings = CleanerSettings()
    /// The menu's and CLI's switches, until the app quits; nil follows the config.
    private var capsOverride: Bool?
    private var scrollOverride: Bool?
    /// mac-utils' processes, while it runs.
    private var macUtils: [String] = []
    private var capsLock: CapsLockController?
    private let reverser = ScrollReverser()
    private var cleaner: KeyboardCleaner?
    private var checkTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// mac-utils' executable name (`proc_name`), and its bundle ID for the launch and quit
    /// notifications.
    nonisolated static let macUtilsProcess = "MacUtils"
    nonisolated static let macUtilsBundleID = "party.samtee.MacUtils"
    static let checkInterval: TimeInterval = 5

    public override init() {}

    public var configSections: [ConfigSection] { UtilsSections.all }

    public var commands: [ModuleCommand] {
        let clip = ModuleCommand(name: "clip", summary: "clipboard history (a later batch of roadmap step 6)") { _ in
            .fail("clip: no clipboard history yet (a later batch of roadmap step 6)", code: 2)
        }
        let scroll = ModuleCommand(name: "scroll", summary: "reverse mouse scroll: on, off, toggle or status") { [weak self] args in
            guard let self else { return .fail("scroll: shutting down") }
            return self.switchCommand("scroll", args, current: self.scrollOn) { self.scrollOverride = $0 }
        }
        let caps = ModuleCommand(name: "caps-lock", summary: "Caps Lock tap-hold: on, off, toggle or status") { [weak self] args in
            guard let self else { return .fail("caps-lock: shutting down") }
            return self.switchCommand("caps-lock", args, current: self.capsOn) { self.capsOverride = $0 }
        }
        let clean: @MainActor @Sendable ([String]) async -> IPCResponse = { [weak self] args in
            guard let self else { return .fail("clean: shutting down") }
            return await self.cleanCommand(args)
        }
        return [
            clip, scroll, caps,
            ModuleCommand(name: "clean", summary: "keyboard cleaner: lock the keyboard [--timeout SECONDS]", run: clean),
            ModuleCommand(name: "cleaner", summary: "the same as clean", run: clean),
        ]
    }

    private var capsOn: Bool { capsOverride ?? capsSettings.enabled }
    private var scrollOn: Bool { scrollOverride ?? scrollSettings.reverseMouse }
    private var blocked: Bool { !macUtils.isEmpty }

    // MARK: Config

    public func apply(_ config: TeaConfig, bindings: inout BindingRegistrar) {
        capsSettings = config.section("caps_lock", as: CapsLockSettings.self) ?? CapsLockSettings(hold: config.superModifiers)
        scrollSettings = config.section("scroll", as: ScrollSettings.self) ?? ScrollSettings()
        cleanerSettings = config.section("cleaner", as: CleanerSettings.self) ?? CleanerSettings()
        // Not from inside apply: it writes HID properties and installs taps.
        if started {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.reconcile() }
            }
        }
    }

    // MARK: Lifecycle

    public func start(host: TeaHost) {
        self.host = host
        started = true
        let caps = CapsLockController(stateDirectory: host.stateDirectory)
        caps.onChange = { [weak self] in self?.updateWarnings() }
        capsLock = caps

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let isMacUtils = app?.bundleIdentifier == Self.macUtilsBundleID
                    || app?.executableURL?.lastPathComponent == Self.macUtilsProcess
                guard isMacUtils else { return }
                MainActor.assumeIsolated { self?.checkMacUtils() }
            })
        }
        // `nix run .#test` copies and anything started outside LaunchServices aren't announced.
        let t = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMacUtils() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        checkTimer = t

        macUtils = Self.runningMacUtils()
        reconcile()
    }

    public func stop() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        checkTimer?.invalidate()
        checkTimer = nil
        cleaner?.stop(.cancelled)
        host?.input.setScrollRewriter(nil)
        // Takes the mapping off only if this process owns it: never while mac-utils runs.
        capsLock?.shutdown()
        started = false
    }

    static func runningMacUtils() -> [String] {
        RunningProcesses.named([macUtilsProcess])
    }

    private func checkMacUtils() {
        let now = Self.runningMacUtils()
        guard now != macUtils else { return }
        macUtils = now
        utilsLog.notice("mac-utils \(now.isEmpty ? "quit; starting the utilities" : "is running; stopping the utilities", privacy: .public)")
        reconcile()
    }

    /// Starts or stops each utility to match the config, the switches and mac-utils.
    private func reconcile() {
        guard started, let host, let capsLock else { return }
        if blocked {
            capsLock.relinquish()
            host.input.setScrollRewriter(nil)
        } else {
            capsLock.set(capsOn ? capsSettings : nil)
            host.input.setScrollRewriter(scrollOn ? reverser.rewriter : nil)
        }
        updateWarnings()
    }

    private func updateWarnings() {
        guard let host else { return }
        host.warnings.set("mac-utils", source: "utils", blocked
            ? "mac-utils is running, so teacup's utilities (Caps Lock, reverse scroll, cleaner) stay off until it quits"
            : nil)
        // Accessibility has its own warning; anything else that stops Caps Lock is worth one.
        let problem = capsLock?.problem.flatMap { $0 == "waiting for Accessibility" ? nil : $0 }
        host.warnings.set("caps-lock", source: "utils", problem.map { "Caps Lock tap-hold is off: \($0)" })
    }

    // MARK: Status

    public func statusLines() -> [String] {
        var lines: [String] = []
        if blocked { lines.append("off: mac-utils is running (\(macUtils.joined(separator: ", ")))") }
        let capsLine = blocked ? "off (mac-utils)" : (capsLock?.statusLine ?? "off")
        lines.append("caps lock: \(capsLine)\(capsOverride != nil ? " (switched from the menu)" : "")")
        if let report = capsLock?.tapReport, report != "off" { lines.append("caps tap: \(report)") }
        let reversing = !blocked && scrollOn
        lines.append("scroll: mouse wheels \(reversing ? "reversed" : "not reversed")"
            + (reversing ? ", \(reverser.count) events so far" : "")
            + (scrollOverride != nil ? " (switched from the menu)" : ""))
        if let cleaner, cleaner.isActive {
            lines.append("cleaner: active, unlocks in \(CleanerUnlock.countdown(cleaner.remaining))")
        } else {
            lines.append("cleaner: idle")
        }
        return lines
    }

    // MARK: Menu

    public func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if blocked {
            let mi = NSMenuItem(title: "Off: mac-utils is running", action: nil, keyEquivalent: "")
            mi.isEnabled = false
            items.append(mi)
        }
        items.append(switchItem("Caps Lock Tap-Hold", isOn: capsOn) { [weak self] on in
            self?.capsOverride = on
            self?.reconcile()
        })
        items.append(switchItem("Reverse Mouse Scroll", isOn: scrollOn) { [weak self] on in
            self?.scrollOverride = on
            self?.reconcile()
        })
        let clean = NSMenuItem(title: "Keyboard Cleaner", action: blocked ? nil : #selector(startCleanerFromMenu), keyEquivalent: "")
        clean.target = self
        clean.isEnabled = !blocked
        items.append(clean)
        return items
    }

    private func switchItem(_ title: String, isOn: Bool, onToggle: @escaping (Bool) -> Void) -> NSMenuItem {
        let mi = NSMenuItem()
        let view = SwitchMenuItemView(title: title, isOn: isOn, onToggle: onToggle)
        view.toolTip = "For this session only; the config is what lasts"
        mi.view = view
        return mi
    }

    @objc private func startCleanerFromMenu() {
        // Once the menu has closed, so the overlay can take focus.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                do {
                    try self.startCleaner(timeout: self.cleanerSettings.timeout)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "Keyboard Cleaner"
                    alert.informativeText = String(describing: error)
                    alert.addButton(withTitle: "OK")
                    NSApp.activate()
                    alert.runModal()
                }
            }
        }
    }

    // MARK: Keyboard cleaner

    private func startCleaner(timeout: Double) throws {
        let c = cleaner ?? KeyboardCleaner()
        cleaner = c
        c.beforeStart = { [weak self] in self?.capsLock?.releaseAll() }
        try c.start(timeout: timeout, exitHold: cleanerSettings.exitHold)
    }

    private func cleanCommand(_ args: [String]) async -> IPCResponse {
        var timeout = cleanerSettings.timeout
        var rest = args[...]
        while let a = rest.first {
            rest = rest.dropFirst()
            switch a {
            case "--timeout", "-t":
                guard let v = rest.first, let t = Double(v), CleanerUnlock.timeoutRange.contains(t) else {
                    return .fail("clean: --timeout must be between 5 and 600 seconds", code: 2)
                }
                rest = rest.dropFirst()
                timeout = t
            case "help", "-h", "--help":
                return .ok("usage: clean [--timeout SECONDS]\n\nLocks the keyboard until both ⌘ keys are held for \(cleanerSettings.exitHold) s, the timeout (default \(Int(cleanerSettings.timeout)) s) passes, or Unlock is clicked. Prints how it ended.")
            default:
                return .fail("clean: unexpected argument '\(a)' (usage: clean [--timeout SECONDS])", code: 2)
            }
        }
        guard !blocked else { return .fail("clean: mac-utils is running, so teacup's utilities are off; use `mac-utils clean`") }
        if cleaner?.isActive == true { return .fail("clean: cleaning mode is already active") }
        do {
            try startCleaner(timeout: timeout)
        } catch {
            return .fail("clean: \(error)")
        }
        guard let cleaner else { return .fail("clean: not started") }
        let reason = await cleaner.wait()
        return .ok("unlocked (\(reason.rawValue))")
    }

    // MARK: Switch commands

    private func switchCommand(_ name: String, _ args: [String], current: Bool, set: (Bool) -> Void) -> IPCResponse {
        guard args.count <= 1 else { return .fail("usage: \(name) [on|off|toggle|status]", code: 2) }
        let want: Bool
        switch args.first ?? "status" {
        case "on": want = true
        case "off": want = false
        case "toggle": want = !current
        case "status":
            return .ok((current ? "on" : "off") + (blocked ? " (but mac-utils is running, so it isn't)" : ""))
        default:
            return .fail("\(name): unknown action '\(args[0])' (on, off, toggle, status)", code: 2)
        }
        set(want)
        reconcile()
        return .ok((want ? "on" : "off") + " until the app quits" + (blocked ? " (but mac-utils is running, so it isn't)" : ""))
    }
}
