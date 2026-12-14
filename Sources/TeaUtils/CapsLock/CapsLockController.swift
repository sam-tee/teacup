import AppKit
import ApplicationServices
import IOKit
import TeaKit
import TeaUtilsCore

/// Caps Lock tap-hold: maps Caps Lock to F18 at the HID level, then `CapsLockEngine` turns F18
/// into the tap key or the hold modifiers. Ported from mac-utils' CapsLockController.
///
/// The mapping is written by `/usr/bin/hidutil` (`CapsLockMapping`), and only what a fresh read
/// shows afterwards counts. If no keyboard took it, the mapping isn't claimed, `status` says
/// `inactive (why)`, and the 15 s check and every wake or new keyboard try again.
///
/// Order matters so Caps Lock is never left dead: the mapping goes on only once the event tap
/// is running, and comes off whenever the feature is turned off or the app quits. Only a
/// mapping made here is removed, and the mapping it replaced is put back. A crash leaves the
/// mapping on, recorded in `caps-lock.json` in the app's state directory; the next start
/// takes it over, or takes it off if Caps Lock is now off.
///
/// mac-utils makes the identical entry, so while it runs nothing here touches the mapping
/// (`relinquish`): not on start, not on quit, not from the record a crash left.
@MainActor
final class CapsLockController {
    private var engine: CapsLockEngine?
    private let recordURL: URL
    private var record: KeyMappingRecord
    /// This process put the mapping on (or took over one a crash left) and still owns it: some
    /// keyboard carried it on the last read.
    private(set) var mappedHere = false
    /// The keyboards the mapping didn't take on, and why, as last logged; so a failure that
    /// lasts is logged once, not every 15 s.
    private var mappingFailure: String?
    private var settings: CapsLockSettings?
    /// Why it isn't running although it should be, for `status` and the warnings.
    private(set) var problem: String?
    private var accessibilityTimer: Timer?
    private var notifyPort: IONotificationPortRef?
    private var wakeObserver: NSObjectProtocol?
    private var reapplyWork: DispatchWorkItem?
    private var healthTimer: Timer?
    private var reportedDisables: UInt64 = 0
    var onChange: (() -> Void)?

    init(stateDirectory: URL) {
        recordURL = stateDirectory.appending(path: "caps-lock.json")
        record = (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(KeyMappingRecord.self, from: $0) }
            ?? KeyMappingRecord()
    }

    var isRunning: Bool { engine?.isRunning == true }

    /// The mapping should be on: Caps Lock is on and its tap is running.
    private var wantsMapping: Bool { settings != nil && isRunning }

    /// The one way in while the utilities may run: on with these settings, or off (nil).
    func set(_ wanted: CapsLockSettings?) {
        guard let wanted else { return disable() }
        settings = wanted
        start()
    }

    /// mac-utils started (or was already running): stop the tap and leave the mapping to it.
    /// Its entry is the same as ours and it has already taken it on (its `set(true)` saw no
    /// change), so taking ours off would break its Caps Lock. Forgets that the mapping is ours,
    /// so a quit while mac-utils runs touches nothing.
    func relinquish() {
        stopWatching()
        engine?.stop()
        settings = nil
        if mappedHere || record.mapped {
            utilsLog.notice("caps lock: mac-utils is running; leaving the Caps Lock → F18 mapping to it")
        }
        mappedHere = false
        mappingFailure = nil
        // Keeps what ours replaced: mac-utils takes its entry off without putting that back,
        // so when the utilities map again after it quits, their own quit still can.
        saveRecord(KeyMappingRecord(mapped: false, replaced: record.replaced))
        setProblem(nil)
    }

    /// On quit.
    func shutdown() {
        stopWatching()
        engine?.stop()
        if mappedHere { unmap() }
    }

    private var engineSettings: CapsLockEngine.Settings? {
        settings.map {
            CapsLockEngine.Settings(tapKey: $0.tap.keyCode, tapModifiers: $0.tap.modifiers,
                                    hold: $0.hold, timeout: Double($0.timeoutMs) / 1000)
        }
    }

    private func start() {
        guard let es = engineSettings else { return }
        // Never prompts (TeaKit's rule): it waits for the grant, polling.
        guard AXIsProcessTrusted() else {
            // A mapping a crash left would make Caps Lock dead until then.
            if record.mapped, !mappedHere { unmap() }
            setProblem("waiting for Accessibility")
            if accessibilityTimer == nil {
                let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, AXIsProcessTrusted() else { return }
                        self.accessibilityTimer?.invalidate()
                        self.accessibilityTimer = nil
                        self.start()
                    }
                }
                RunLoop.main.add(t, forMode: .common)
                accessibilityTimer = t
            }
            return
        }
        let engine = self.engine ?? CapsLockEngine()
        self.engine = engine
        do {
            try engine.start(es)
        } catch {
            return setProblem(String(describing: error))
        }
        observeDevices()
        startHealthChecks()
        // After the above, so a mapping that doesn't take is retried. `map` sets the problem
        // either way.
        if mappedHere {
            setProblem(nil)
        } else {
            mappingFailure = nil
            map()
        }
    }

    private func disable() {
        settings = nil
        stopWatching()
        engine?.stop()
        // Also clears a mapping left behind by a crash, but never one made by another tool.
        if mappedHere || record.mapped { unmap() }
        mappingFailure = nil
        setProblem(nil)
    }

    private func stopWatching() {
        accessibilityTimer?.invalidate()
        accessibilityTimer = nil
        stopHealthChecks()
        stopObservingDevices()
    }

    /// Puts the mapping on every keyboard that lacks it: at start (`reason` nil), and again
    /// from the health check, after wake and for a new keyboard. Only claims it, and only
    /// clears the problem, if a keyboard carries it afterwards.
    private func map(_ reason: String? = nil) {
        var r = record
        let o = CapsLockMapping.add(record: &r)
        mappedHere = r.mapped
        saveRecord(r)
        if let reason {
            if o.changed > 0 {
                utilsLog.notice("caps lock: the F18 mapping was missing on \(o.changed) keyboard(s) (\(reason, privacy: .public)); put it back")
            }
        } else if o.failed.isEmpty || o.changed > 0 {
            utilsLog.info("caps lock: Caps Lock → F18 on (\(o.changed) keyboard(s) changed)")
        }
        let failure = o.failed.isEmpty ? nil : "\(o.failed.joined(separator: ", ")): \(o.reason)"
        if failure != mappingFailure {
            if let failure {
                let context = reason.map { " (\($0))" } ?? ""
                if o.carrying.isEmpty {
                    utilsLog.error("caps lock: the Caps Lock → F18 mapping didn't take on any keyboard\(context, privacy: .public), so Caps Lock tap-hold is inactive; trying again every 15 s. \(failure, privacy: .public)")
                } else {
                    utilsLog.error("caps lock: the F18 mapping is missing on some keyboards and couldn't be put back\(context, privacy: .public); trying again every 15 s. \(failure, privacy: .public)")
                }
            } else {
                utilsLog.notice("caps lock: the F18 mapping is on every keyboard again")
            }
            mappingFailure = failure
        }
        setProblem(o.carrying.isEmpty && !o.failed.isEmpty ? o.reason : nil)
    }

    /// Takes the mapping off. If a keyboard still carries it afterwards, the record keeps
    /// claiming it (with what to put back), so the next start tries again.
    private func unmap() {
        let o = CapsLockMapping.remove(record: record)
        mappedHere = false
        saveRecord(KeyMappingPlan.confirmRemove(record, carrying: o.carrying))
        if o.failed.isEmpty {
            utilsLog.info("caps lock: Caps Lock → F18 off (\(o.changed) keyboard(s) changed)")
        } else {
            utilsLog.error("caps lock: could not take the Caps Lock → F18 mapping off \(o.failed.joined(separator: ", "), privacy: .public): \(o.reason, privacy: .public). Caps Lock sends F18 there until it comes off (the next start tries again)")
        }
    }

    private func saveRecord(_ r: KeyMappingRecord) {
        guard r != record else { return }
        record = r
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(r).write(to: recordURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recordURL.path)
        } catch {
            utilsLog.error("caps lock: could not save \(self.recordURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Status

    var statusLine: String {
        guard let s = settings else { return "off" }
        let state = problem.map { "inactive (\($0))" } ?? "on"
        var line = "\(state): tap \(s.tap.display), hold \(s.hold.display) after \(s.timeoutMs) ms"
        if isRunning {
            let c = CapsLockMapping.coverage()
            line += "; F18 on \(c.mapped) of \(c.keyboards) keyboard\(c.keyboards == 1 ? "" : "s")"
        }
        return line
    }

    /// For `status`.
    var tapReport: String {
        guard let engine else { return "off" }
        let state = engine.tapState
        return state == "off" ? state : engine.counters.describe(state)
    }

    /// For the keyboard cleaner, which is about to swallow Caps Lock's release.
    func releaseAll() { engine?.releaseAll() }

    // MARK: Keeping the tap alive

    /// The callback re-enables the tap after a timeout itself; this catches a tap the system
    /// disabled for good or invalidated (over sleep, say), which gets no callback. It also
    /// puts the mapping back on a keyboard that lost it (nix-darwin's activation runs
    /// `hidutil property --set` for `remapCapsLockToEscape`, which overwrites ours), and keeps
    /// trying while it hasn't taken at all.
    private func startHealthChecks() {
        guard healthTimer == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkTap("periodic check") }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        healthTimer = t
    }

    private func stopHealthChecks() {
        healthTimer?.invalidate()
        healthTimer = nil
    }

    private func checkTap(_ reason: String) {
        guard let engine else { return }
        engine.counters.logNewDisables("caps lock", reported: &reportedDisables)
        switch engine.ensureHealthy() {
        case .off:
            return
        case .healthy:
            break
        case .reenabled:
            utilsLog.info("caps lock tap was disabled (\(reason, privacy: .public)); re-enabled it")
        case .rebuilt:
            utilsLog.info("caps lock tap was gone (\(reason, privacy: .public)); recreated it")
        case .failed:
            // Without the tap, Caps Lock would be a dead F18: take the mapping off.
            utilsLog.error("caps lock tap was gone (\(reason, privacy: .public)) and could not be recreated; Caps Lock mapping removed")
            stopHealthChecks()
            if mappedHere { unmap() }
            setProblem("the event tap was lost; reload the config or restart the app")
            return
        }
        if wantsMapping { map(reason) }
    }

    private func setProblem(_ p: String?) {
        guard p != problem else { return }
        problem = p
        onChange?()
    }

    // MARK: Keeping the mapping on new keyboards

    /// The mapping is set per keyboard, so a keyboard that's plugged in, reconnects over
    /// Bluetooth or comes back after sleep needs it again.
    private func observeDevices() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.checkTap("after wake")
                    self?.scheduleReapply("after wake")
                }
            }
        }
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        var iterator: io_iterator_t = 0
        let rc = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOHIDDevice"),
                                                  { refcon, iterator in
                                                      drain(iterator)
                                                      guard let refcon else { return }
                                                      let c = Unmanaged<CapsLockController>.fromOpaque(refcon).takeUnretainedValue()
                                                      MainActor.assumeIsolated { c.scheduleReapply("a device connected") }
                                                  },
                                                  Unmanaged.passUnretained(self).toOpaque(), &iterator)
        // Arms the notification; the devices already present are covered by `map`.
        if rc == KERN_SUCCESS { drain(iterator) }
    }

    private func stopObservingDevices() {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        if let notifyPort { IONotificationPortDestroy(notifyPort) } // also releases the iterator's port
        notifyPort = nil
        reapplyWork?.cancel()
        reapplyWork = nil
    }

    /// The HID service for a new device shows up a little after the device itself.
    private func scheduleReapply(_ reason: String) {
        reapplyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wantsMapping else { return }
                self.map(reason)
            }
        }
        reapplyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}

private func drain(_ iterator: io_iterator_t) {
    while case let obj = IOIteratorNext(iterator), obj != 0 { IOObjectRelease(obj) }
}
