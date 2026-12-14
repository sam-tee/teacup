import AppKit
import ApplicationServices
import TeaKit
import TeaUtilsCore

let utilsLog = Log.logger("utils")

/// The utilities from mac-utils (roadmap step 6): clipboard history, Caps Lock tap-hold,
/// reverse mouse scroll, the keyboard cleaner, the colour picker and sleep suspend.
///
/// **Not next to mac-utils.** While mac-utils (process `MacUtils`) runs, none of them run:
/// both would remap Caps Lock (with the same F18 entry, so the HID property can't say whose
/// it is), both would reverse the wheel, cancelling out, and both would record every copy
/// (and claim `ctrl-shift-v` and `ctrl-cmd-p`). Checked at start, when an app launches or
/// quits, and every 5 s; they start within 5 s of mac-utils quitting. While it runs, nothing
/// here touches the Caps Lock mapping (`CapsLockController.relinquish`), the clipboard
/// history neither polls nor has its database open, no hotkey is bound (so mac-utils' own get
/// the keys), and sleep suspend lets go of its assertion until mac-utils quits.
@MainActor
public final class UtilsModule: NSObject, TeaModule {
    public let id = ModuleID.utils
    public let displayName = "Utilities"

    private var host: TeaHost?
    private var started = false
    private var capsSettings = CapsLockSettings()
    private var scrollSettings = ScrollSettings()
    private var cleanerSettings = CleanerSettings()
    private var clipSettings = ClipboardSettings()
    private var colourSettings = ColourSettings()
    private var suspendSettings = SuspendSettings()
    /// The menu's and CLI's switches, until the app quits; nil follows the config.
    private var capsOverride: Bool?
    private var scrollOverride: Bool?
    /// Sleep suspend as switched from the menu, the CLI or its hotkey: off at every start.
    private var suspendWanted = false
    /// mac-utils' processes, while it runs.
    private var macUtils: [String] = []
    private var capsLock: CapsLockController?
    private let reverser = ScrollReverser()
    private var cleaner: KeyboardCleaner?
    private var clipboard: ClipboardHistory?
    private var panel: HistoryPanel?
    private let picker = ColourPicker()
    private let suspend = SuspendController()
    /// A pick failed for want of Screen Recording; warned about until it's granted.
    private var pickNeedsScreenRecording = false
    /// The hotkeys in the last binding table, by id.
    private var registeredHotkeys: Set<String> = []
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
        let clipRun: @MainActor @Sendable ([String]) async -> IPCResponse = { [weak self] args in
            guard let self else { return .fail("clip: shutting down") }
            return await self.clipCommand(args)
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
        let colour: @MainActor @Sendable ([String]) async -> IPCResponse = { [weak self] args in
            guard let self else { return .fail("colour: shutting down") }
            return await self.colourCommand(args)
        }
        let suspend = ModuleCommand(name: "suspend", summary: "sleep suspend: on, off, toggle or status") { [weak self] args in
            guard let self else { return .fail("suspend: shutting down") }
            return self.suspendCommand(args)
        }
        return [
            ModuleCommand(name: "clip", summary: "clipboard history: show, list, get, select, pin, import-mac-utils… (clip help)", run: clipRun),
            ModuleCommand(name: "clipboard", summary: "the same as clip", run: clipRun),
            scroll, caps,
            ModuleCommand(name: "clean", summary: "keyboard cleaner: lock the keyboard [--timeout SECONDS]", run: clean),
            ModuleCommand(name: "cleaner", summary: "the same as clean", run: clean),
            ModuleCommand(name: "colour", summary: "colour picker: pick and print a colour [--format F] [--no-copy] [--at X,Y] (colour help)", run: colour),
            ModuleCommand(name: "color", summary: "the same as colour", run: colour),
            suspend,
        ]
    }

    private var capsOn: Bool { capsOverride ?? capsSettings.enabled }
    private var scrollOn: Bool { scrollOverride ?? scrollSettings.reverseMouse }
    private var blocked: Bool { !macUtils.isEmpty }
    /// The clipboard history records copies only while this holds.
    private var clipRuns: Bool { started && !blocked && clipSettings.enabled }
    /// The hotkeys to bind now, by id. Only while the utilities may run, so otherwise the keys
    /// reach other apps (and mac-utils' own hotkeys); the clipboard's only while it records.
    private var wantedHotkeys: [(id: String, combo: KeyCombo, action: @MainActor () -> Void)] {
        guard started, !blocked else { return [] }
        var keys: [(id: String, combo: KeyCombo, action: @MainActor () -> Void)] = []
        if clipRuns, let k = clipSettings.hotkey {
            keys.append((ClipboardSettings.hotkeyID, k, { [weak self] in self?.togglePanel() }))
        }
        if let k = colourSettings.hotkey {
            keys.append((ColourSettings.hotkeyID, k, { [weak self] in self?.pickColourInteractively() }))
        }
        if let k = suspendSettings.hotkey {
            keys.append((SuspendSettings.hotkeyID, k, { [weak self] in self?.setSuspend(!(self?.suspendWanted ?? true)) }))
        }
        if let k = cleanerSettings.hotkey {
            keys.append((CleanerSettings.hotkeyID, k, { [weak self] in self?.startCleanerFromMenu() }))
        }
        return keys
    }

    // MARK: Config

    public func apply(_ config: TeaConfig, bindings: inout BindingRegistrar) {
        capsSettings = config.section("caps_lock", as: CapsLockSettings.self) ?? CapsLockSettings(hold: config.superModifiers)
        scrollSettings = config.section("scroll", as: ScrollSettings.self) ?? ScrollSettings()
        cleanerSettings = config.section("cleaner", as: CleanerSettings.self) ?? CleanerSettings()
        clipSettings = config.section("clipboard", as: ClipboardSettings.self) ?? ClipboardSettings()
        colourSettings = config.section("colour", as: ColourSettings.self) ?? ColourSettings()
        suspendSettings = config.section("suspend", as: SuspendSettings.self) ?? SuspendSettings()
        let keys = wantedHotkeys
        registeredHotkeys = Set(keys.map(\.id))
        for k in keys {
            let action = k.action
            bindings.register(binding: k.combo, id: k.id) { action() }
        }
        // Not from inside apply: it writes HID properties and installs taps, and may rebuild
        // the bindings, which calls apply.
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
        let clip = ClipboardHistory(dbURL: host.dataDirectory.appending(path: "clipboard/history.sqlite"))
        clip.onChange = { [weak self] in self?.panel?.reload() }
        clipboard = clip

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
            MainActor.assumeIsolated {
                self?.checkMacUtils()
                // A Screen Recording grant clears its warning within 5 s.
                if self?.pickNeedsScreenRecording == true, ScreenSampler.hasAccess { self?.updateWarnings() }
            }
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
        picker.cancel()
        suspend.set(false)
        panel?.close()
        clipboard?.stop()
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
        guard started, let host, let capsLock, let clipboard else { return }
        suspend.preventDisplaySleep = suspendSettings.preventDisplaySleep
        if blocked {
            capsLock.relinquish()
            host.input.setScrollRewriter(nil)
            picker.cancel()
            suspend.set(false)
        } else {
            capsLock.set(capsOn ? capsSettings : nil)
            host.input.setScrollRewriter(scrollOn ? reverser.rewriter : nil)
            if !suspend.set(suspendWanted) { suspendWanted = false }
        }
        clipboard.apply(clipSettings)
        if clipRuns {
            clipboard.start()
        } else {
            panel?.close()
            clipboard.stop()
        }
        if registeredHotkeys != Set(wantedHotkeys.map(\.id)) { host.rebuildBindings() }
        updateWarnings()
    }

    private func updateWarnings() {
        guard let host else { return }
        host.warnings.set("mac-utils", source: "utils", blocked
            ? "mac-utils is running, so teacup's utilities (clipboard history, Caps Lock, reverse scroll, cleaner, colour picker, sleep suspend) stay off until it quits"
            : nil)
        if pickNeedsScreenRecording, ScreenSampler.hasAccess { pickNeedsScreenRecording = false }
        host.warnings.set("screen-recording", source: "utils", pickNeedsScreenRecording && !blocked
            ? "The colour picker needs Screen Recording: \(PickerError.howToGrant)"
            : nil)
        host.warnings.set("clipboard", source: "utils", clipRuns
            ? clipboard?.storeProblem.map { "Clipboard history isn't being saved: \($0)" }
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
        lines += clipStatusLines()
        let access = ScreenSampler.hasAccess ? "Screen Recording granted" : "Screen Recording NOT granted (\(PickerError.howToGrant))"
        let pickerState = blocked ? "off (mac-utils)" : picker.isActive ? "open" : "ready"
        lines.append("colour: \(pickerState), \(access); `colour` prints \(colourSettings.format.rawValue)")
        let suspendState: String
        if suspend.isOn {
            suspendState = "on: \(suspend.assertionType) held as '\(SuspendController.assertionName)'"
        } else {
            suspendState = "off" + (suspendWanted && blocked ? " (switched on, but mac-utils is running)" : "")
        }
        lines.append("suspend: \(suspendState)")
        return lines
    }

    private func clipStatusLines() -> [String] {
        guard let clipboard else { return [] }
        let state: String
        if blocked {
            state = "off (mac-utils)"
        } else if !clipSettings.enabled {
            state = "off ([clipboard] enabled = false)"
        } else {
            let list = clipboard.list
            state = "\(list.count) item\(list.count == 1 ? "" : "s") (\(list.pinnedCount) pinned), "
                + (clipboard.paused ? "paused (switched from the menu)" : "recording every \(clipSettings.pollInterval) s")
                + (clipboard.ignoreNext ? ", ignoring the next copy" : "")
                + ", search \(clipSettings.searchMode.rawValue)"
        }
        var lines = ["clipboard: \(state)"]
        let size = ByteCountFormatter.string(fromByteCount: ClipStore.fileSize(at: clipboard.dbURL), countStyle: .file)
        lines.append("clipboard db: \(clipboard.dbURL.path) (\(size))"
            + (clipRuns ? clipboard.storeProblem.map { "; not saved: \($0)" } ?? "" : ", closed"))
        func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .standard) }
        var last: [String] = []
        if let c = clipboard.lastCapture {
            last.append("recorded \(time(c.date)) (\(c.kind.rawValue)\(c.app.map { ", \($0)" } ?? ""))")
        }
        if let s = clipboard.lastSkip { last.append("skipped \(time(s.date)) (\(s.reason))") }
        lines.append("clipboard last: " + (last.isEmpty ? "nothing since the app started" : last.joined(separator: "; ")))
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
        items.append(switchItem("Suspend Sleep", isOn: suspendWanted && !blocked) { [weak self] on in
            self?.setSuspend(on)
        })
        let colour = NSMenuItem(title: "Colour Picker", action: blocked ? nil : #selector(pickColourFromMenu), keyEquivalent: "")
        colour.target = self
        colour.isEnabled = !blocked
        if registeredHotkeys.contains(ColourSettings.hotkeyID), let combo = colourSettings.hotkey { colour.showShortcut(combo) }
        items.append(colour)
        if !blocked, !ScreenSampler.hasAccess {
            // Opens System Settings at the list; adding the app there is yours to do.
            let grant = NSMenuItem(title: "Grant Screen Recording…", action: #selector(openScreenRecordingSettings), keyEquivalent: "")
            grant.target = self
            grant.toolTip = "The colour picker needs it: " + PickerError.howToGrant
            items.append(grant)
        }
        let clean = NSMenuItem(title: "Keyboard Cleaner", action: blocked ? nil : #selector(startCleanerFromMenu), keyEquivalent: "")
        clean.target = self
        clean.isEnabled = !blocked
        if registeredHotkeys.contains(CleanerSettings.hotkeyID), let combo = cleanerSettings.hotkey { clean.showShortcut(combo) }
        items.append(clean)

        let history = NSMenuItem(title: "Clipboard History…", action: clipRuns ? #selector(showHistoryFromMenu) : nil, keyEquivalent: "")
        history.target = self
        history.isEnabled = clipRuns
        if registeredHotkeys.contains(ClipboardSettings.hotkeyID), let combo = clipSettings.hotkey { history.showShortcut(combo) }
        if !clipSettings.enabled { history.toolTip = "[clipboard] enabled = false" }
        items.append(history)
        if clipRuns, let clipboard {
            items.append(switchItem("Record Clipboard", isOn: !clipboard.paused) { [weak self] on in
                self?.clipboard?.setPaused(!on)
            })
            let ignore = NSMenuItem(title: "Ignore Next Copy", action: #selector(ignoreNextCopy), keyEquivalent: "")
            ignore.target = self
            ignore.state = clipboard.ignoreNext ? .on : .off
            items.append(ignore)
        }
        return items
    }

    @objc private func showHistoryFromMenu() {
        // Once the menu has closed, so the panel can take focus.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.historyPanel()?.show() }
        }
    }

    @objc private func ignoreNextCopy() { clipboard?.setIgnoreNext() }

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

    // MARK: Sleep suspend

    /// The menu's switch, the hotkey and `suspend on|off|toggle`: until the app quits.
    @discardableResult
    private func setSuspend(_ on: Bool) -> Bool {
        suspendWanted = on
        reconcile()
        utilsLog.notice("suspend: \(on ? "on" : "off", privacy: .public)\(self.blocked ? " (mac-utils is running, so not held)" : "", privacy: .public)")
        return blocked || suspend.isOn == on
    }

    private func suspendCommand(_ args: [String]) -> IPCResponse {
        guard args.count <= 1 else { return .fail("usage: suspend [on|off|toggle|status]", code: 2) }
        let want: Bool
        switch args.first ?? "status" {
        case "on": want = true
        case "off": want = false
        case "toggle": want = !suspendWanted
        case "status":
            return .ok((suspend.isOn ? "on" : "off") + (suspendWanted && blocked ? " (switched on, but mac-utils is running, so it isn't)" : ""))
        case "help", "-h", "--help":
            return .ok("usage: suspend [on|off|toggle|status]\n\nKeeps the Mac awake (and the display, with [suspend] prevent_display_sleep) until switched off or the app quits. Off at every start.")
        default:
            return .fail("suspend: unknown action '\(args[0])' (on, off, toggle, status)", code: 2)
        }
        guard setSuspend(want) else { return .fail("suspend: could not take the power assertion (see the log)") }
        if blocked { return .ok("\(want ? "on" : "off") (but mac-utils is running, so it isn't; use `mac-utils suspend`)") }
        return .ok(want ? "on until switched off or the app quits" : "off")
    }

    // MARK: Colour picker

    @objc private func pickColourFromMenu() {
        // Once the menu has closed, so the picker can take focus.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.pickColourInteractively() }
        }
    }

    /// The menu and the hotkey: pick, copy hex, show it. Pressing the hotkey again closes the
    /// picker. Without Screen Recording it says how to grant it, and never asks macOS to.
    private func pickColourInteractively() {
        guard !blocked else { return }
        guard !picker.isActive else { return picker.cancel() }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let rgb = try await self.picker.pick() else { return }
                Self.copyToPasteboard(rgb.hex)
                Toast.show("Copied \(rgb.hex)", swatch: rgb)
            } catch {
                self.pickerFailed(error)
                self.showPickerError(error)
            }
        }
    }

    private func pickerFailed(_ error: Error) {
        guard case PickerError.permission = error else { return }
        pickNeedsScreenRecording = true
        updateWarnings()
    }

    private func showPickerError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Colour Picker"
        alert.informativeText = String(describing: error).prefix(1).uppercased() + String(describing: error).dropFirst() + "."
        alert.addButton(withTitle: "OK")
        let permission: Bool
        if case PickerError.permission = error { permission = true } else { permission = false }
        if permission { alert.addButton(withTitle: "Open Settings") }
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { openScreenRecordingSettings() }
    }

    @objc private func openScreenRecordingSettings() {
        if let url = PickerError.settingsURL { NSWorkspace.shared.open(url) }
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static let colourUsage = """
    usage: colour [--format hex|rgb|hsl|json] [--no-copy] [--at X,Y [--copy]]

    Opens the picker and prints the colour you click, in --format (default [colour] format),
    and copies it unless --no-copy. Esc or Ctrl-C cancels. With --at X,Y it samples that point
    (screen points from the top-left corner) with no picker, and copies only with --copy.
    Needs Screen Recording, which is never asked for.
    """

    /// `colour …`, as mac-utils' `colour`. Ctrl-C in the CLI cancels the task, which closes
    /// the picker.
    private func colourCommand(_ argv: [String]) async -> IPCResponse {
        var args: Args
        do {
            args = try Args(argv, valued: ["--format", "--at"], aliases: ["-f": "--format"])
        } catch {
            return .fail("colour: \(error)", code: 2)
        }
        if ["help", "-h"].contains(args.positionals.first) || args.flag("--help") { return .ok(Self.colourUsage) }
        let formatName = args.value("--format")
        let at = args.value("--at")
        let noCopy = args.flag("--no-copy")
        let forceCopy = args.flag("--copy")
        do {
            try args.finish()
        } catch {
            return .fail("colour: \(error)", code: 2)
        }
        if let p = args.positionals.first { return .fail("colour: unexpected argument '\(p)' (see `colour help`)", code: 2) }
        var format = colourSettings.format
        if let formatName {
            guard let f = ColourFormat(rawValue: formatName) else {
                return .fail("colour: unknown format '\(formatName)' (\(ColourFormat.allCases.map(\.rawValue).joined(separator: ", ")))", code: 2)
            }
            format = f
        }
        guard !blocked else { return .fail("colour: mac-utils is running, so teacup's utilities are off; use `mac-utils colour`") }

        let rgb: RGB
        let copy: Bool
        do {
            if let at {
                let parts = at.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard parts.count == 2, let x = parts[0], let y = parts[1] else {
                    return .fail("colour: --at expects X,Y (screen points, top-left origin)", code: 2)
                }
                rgb = try await ScreenSampler.sampleOnce(at: CGPoint(x: x, y: y))
                copy = forceCopy
            } else {
                let picker = self.picker
                let picked = try await withTaskCancellationHandler {
                    try await picker.pick()
                } onCancel: {
                    Task { @MainActor in picker.cancel() }
                }
                guard let picked else { return .fail("cancelled") }
                rgb = picked
                copy = !noCopy
            }
        } catch {
            pickerFailed(error)
            return .fail("colour: \(error)")
        }
        let text = format.format(rgb)
        if copy {
            Self.copyToPasteboard(text)
            if at == nil { Toast.show("Copied \(text)", swatch: rgb) }
        }
        return .ok(text)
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

    // MARK: Clipboard history

    /// The popup, built on first use; nil while the history isn't running.
    private func historyPanel() -> HistoryPanel? {
        guard clipRuns, let clipboard else { return nil }
        let p = panel ?? HistoryPanel(history: clipboard)
        panel = p
        return p
    }

    /// The hotkey's action: open the popup, or close it if it's open.
    private func togglePanel() { historyPanel()?.toggle() }

    static let clipUsage = """
    usage: clip <action>

      show                  open the history popup (the default)
      list [-n N] [--json] [-s QUERY [--mode exact|fuzzy|regexp]]
                            list items, newest first; with -s, only matches (best first in fuzzy mode)
      last | get ID         print the newest unpinned item's text, or a given item's
      select ID [--paste]   put an item back on top of the clipboard (and paste it into the
                            frontmost app); `copy` is the same
      delete ID | pin ID | unpin ID
      clear [--all]         remove the unpinned items (or all of them)
      pause | resume        stop or start recording copies, until the app quits
      ignore-next           don't record the next copy
      import-mac-utils [PATH]
                            copy mac-utils' history in (default
                            ~/.local/share/mac-utils/clipboard/history.sqlite; quit mac-utils
                            first). Reads a copy of its files, never the files themselves;
                            items already here are skipped. Prints what it did.
    """

    private func clipCommand(_ argv: [String]) async -> IPCResponse {
        // Options may come before the action too (`clip -n 5 list`), as in mac-utils.
        var args: Args
        do {
            args = try Args(argv, valued: ["--count", "--search", "--mode"], aliases: ["-n": "--count", "-s": "--search"])
        } catch {
            return .fail("clip: \(error)", code: 2)
        }
        let action = args.positionals.first ?? "show"
        if ["help", "-h"].contains(action) || args.flag("--help") { return .ok(Self.clipUsage) }
        guard !blocked else {
            return .fail("clip: mac-utils is running, so teacup's utilities are off; use `mac-utils clip`")
        }
        guard clipSettings.enabled else { return .fail("clip: clipboard history is off ([clipboard] enabled = false)") }
        guard let history = clipboard, history.isRunning else { return .fail("clip: clipboard history isn't running") }
        do {
            return try await clip(history, action: action, args)
        } catch let e as ArgsError {
            return .fail("clip \(action): \(e.message)", code: 2)
        } catch {
            return .fail("clip \(action): \(error)")
        }
    }

    private func clip(_ history: ClipboardHistory, action: String, _ parsed: Args) async throws -> IPCResponse {
        var args = parsed
        let rest = Array(args.positionals.dropFirst())

        func id() throws -> Int {
            guard let s = rest.first, let n = Int(s) else { throw ArgsError(message: "needs an item ID (see `clip list`)") }
            guard history.item(n) != nil else { throw ArgsError(message: "no item with ID \(n)") }
            return n
        }
        func noMore(_ allowed: Int = 0) throws {
            try args.finish()
            if rest.count > allowed { throw ArgsError(message: "unexpected argument '\(rest[allowed])'") }
        }

        switch action {
        case "show":
            try noMore()
            historyPanel()?.show()
            return .ok()
        case "list":
            let json = args.flag("--json")
            let countArg = args.value("--count")
            let searchArg = args.value("--search")
            let modeArg = args.value("--mode")
            try noMore()
            var mode = history.searchMode
            if let modeArg {
                guard let m = SearchMode(rawValue: modeArg) else {
                    throw ArgsError(message: "--mode expects \(SearchMode.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                mode = m
            }
            var items = searchArg.map { history.list.search($0, mode: mode) } ?? history.items
            if let countArg {
                guard let n = Int(countArg), n > 0 else { throw ArgsError(message: "-n expects a positive number") }
                items = Array(items.prefix(n))
            }
            return .ok(json ? ClipListing.json(items) : ClipListing.text(items))
        case "last", "get":
            try noMore(action == "get" ? 1 : 0)
            let item = action == "last" ? history.list.newestUnpinned : history.item(try id())
            guard let item else { return .fail("history is empty") }
            if let text = history.fullText(item) { return .ok(text) }
            return IPCResponse(stdout: item.title, stderr: "(not text: \(item.kind.rawValue))", code: 0)
        case "select", "copy":
            let paste = args.flag("--paste")
            try noMore(1)
            guard history.select(try id()) else { return .fail("could not write to the clipboard") }
            if paste, !Paster.paste() {
                return .fail("copied, but pasting needs Accessibility for \(Paster.appName)")
            }
            return .ok()
        case "delete", "rm":
            try noMore(1)
            history.delete(try id())
            return .ok()
        case "pin", "unpin":
            try noMore(1)
            history.setPinned(try id(), action == "pin")
            return .ok()
        case "clear":
            let all = args.flag("--all")
            try noMore()
            let n = history.clear(includingPinned: all)
            return .ok("removed \(n) item\(n == 1 ? "" : "s")")
        case "pause", "resume":
            try noMore()
            history.setPaused(action == "pause")
            return .ok(action == "pause" ? "paused until the app quits (or `clip resume`)" : "recording")
        case "ignore-next":
            try noMore()
            history.setIgnoreNext()
            return .ok("the next copy won't be recorded")
        case "import-mac-utils":
            try noMore(1)
            return try await importMacUtils(history, path: rest.first)
        default:
            throw ArgsError(message: "unknown action (see `clip help`)")
        }
    }

    /// `clip import-mac-utils [PATH]`: opt-in, never automatic. mac-utils' files are only
    /// copied (`MacUtilsImport`), and only while it isn't running.
    private func importMacUtils(_ history: ClipboardHistory, path: String?) async throws -> IPCResponse {
        let url: URL
        if let path {
            // Resolved here, in the app, whose working directory isn't the shell's.
            let expanded = NSString(string: path).expandingTildeInPath
            guard expanded.hasPrefix("/") else {
                throw ArgsError(message: "give an absolute path or one starting with ~ (the app can't see your shell's directory)")
            }
            url = URL(fileURLWithPath: expanded)
        } else {
            url = MacUtilsImport.defaultURL
        }
        // Again now, not as of the last 5 s check: its files must not be changing.
        let running = Self.runningMacUtils()
        guard running.isEmpty else {
            return .fail("clip import-mac-utils: mac-utils is running (\(running.joined(separator: ", "))); quit it first")
        }
        // Reading 20 MB or so of copies off the main thread; the insert is one transaction.
        let source = try await Task.detached { try MacUtilsImport.read(url) }.value
        let r = try history.importItems(source.items, withoutContents: source.withoutContents)
        utilsLog.notice("clipboard: imported \(r.imported) of \(r.found) items from \(url.path, privacy: .public)")
        var lines = ["imported \(r.imported) of \(r.found) items from \(url.path) (\(r.pinned) pinned)"]
        if r.duplicates > 0 { lines.append("skipped \(r.duplicates) already in the history") }
        if r.withoutContents > 0 { lines.append("skipped \(r.withoutContents) with no contents") }
        if r.pruned > 0 {
            lines.append("then pruned \(r.pruned) of them, the oldest, to keep history_size = \(clipSettings.historySize) unpinned items")
        }
        lines.append("mac-utils' files were only copied; nothing was written to them")
        return .ok(lines.joined(separator: "\n"))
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
