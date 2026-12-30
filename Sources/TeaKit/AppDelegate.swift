import AppKit
import ApplicationServices

/// The menubar app shell every teacup app shares: start-up checks, status item, control socket,
/// config, input centre, warnings, and starting and stopping the modules.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let spec: AppSpec
    let modules: [TeaModule]
    let store: ConfigStore
    let input = InputCentre()
    let warnings = WarningCentre()
    private(set) lazy var host = TeaHost(
        input: input, warnings: warnings, store: store, stateDirectory: Paths.stateDir(for: spec),
        dataDirectory: Paths.dataDir(),
        rebuildBindings: { [weak self] in self?.rebuildBindings() },
        setStatusTitle: { [weak self] in self?.setStatusTitle($0) },
        setStatusSteaming: { [weak self] in self?.setStatusSteaming($0) }
    )
    private(set) lazy var notifier = Notifier(appName: displayName)

    private var statusItem: NSStatusItem?
    private var statusSteaming = false
    private var server: IPCServer?
    private var signalSources: [DispatchSourceSignal] = []
    private var started = false
    /// The app that runs `[keybinds]` instead of this one (`keybindsRunner`): TeaUtils next to
    /// TeaWM. Looked at on launch and whenever a teacup app launches or quits.
    private var keybindsElsewhere: RunningTeaApp?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var keybindsTimer: Timer?
    private lazy var commands: [String: ModuleCommand] =
        Dictionary(modules.flatMap(\.commands).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

    init(spec: AppSpec, modules: [TeaModule]) {
        self.spec = spec
        self.modules = modules
        self.store = ConfigStore(schema: configSchema(for: spec, modules: modules), url: Paths.configFile)
    }

    /// "TeaWM Dev" for the dev build, from its rewritten Info.plist.
    var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? spec.name
    }

    var socketPath: String { Paths.socket(for: spec).path }

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOnSignals()

        // Same app, same state directory: the socket answers. LaunchServices normally stops a
        // second copy, but not one started straight from the binary.
        if let fd = try? UnixSocket.connect(socketPath) {
            close(fd)
            return refuse("another \(displayName) is already running (\(socketPath) answers)")
        }
        let conflicts = runningConflicts()
        if !conflicts.isEmpty {
            return refuse(conflicts.map(\.description).joined(separator: "; "))
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusIcon()

        do {
            try Paths.ensurePrivateDir(Paths.stateDir(for: spec))
            let server = IPCServer(path: socketPath) { [weak self] args in
                guard let self else { return .fail("app is shutting down") }
                return await self.handle(args)
            }
            try server.start()
            self.server = server
        } catch {
            ipcLog.error("control socket failed: \(String(describing: error), privacy: .public)")
        }

        // Config first: modules get theirs (and register their bindings) before they start.
        store.apply = { [weak self] config in self?.apply(config) ?? [] }
        store.onChange = { [weak self] in self?.problemsChanged() }
        warnings.onChange = { [weak self] in self?.problemsChanged() }
        input.onStateChange = { [weak self] in self?.inputStateChanged() }
        keybindsElsewhere = findKeybindsRunner()
        observeTeaApps()
        store.start()

        for module in modules { module.start(host: host) }
        input.start()
        started = true
        // Long enough for the modules' start-up checks to report, so they arrive as one.
        notifier.arm(after: 3)
        log.info("\(self.displayName, privacy: .public) started with modules \(self.moduleList, privacy: .public); accessibility \(AXIsProcessTrusted() ? "granted" : "missing", privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        for o in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        workspaceObservers = []
        keybindsTimer?.invalidate()
        keybindsTimer = nil
        server?.stop()
        input.stop()
        if started { for module in modules.reversed() { module.stop() } }
    }

    /// Ctrl-C from the dev script, `kill` or a closed terminal quit normally, so modules can undo
    /// what they changed outside the app.
    private func quitOnSignals() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Config

    /// Brings a config into force: TeaKit's `[keybinds]` first, then each module's bindings,
    /// into one new table that replaces the old one in a single step. `[keybinds]` only if
    /// this app runs them (`keybindsRunner`); a clash with them is still a config problem.
    private func apply(_ config: TeaConfig) -> [String] {
        var registrar = BindingRegistrar()
        if keybindsElsewhere == nil {
            for bind in config.keybinds {
                registrar.register(binding: bind.combo, id: bind.id) { KeybindRunner.run(bind) }
            }
        }
        for module in modules { module.apply(config, bindings: &registrar) }
        input.setBindings(registrar.build())
        return registrar.problems
    }

    /// A module's runtime state changed what it binds (`TeaHost.rebuildBindings`). Clashes
    /// were already reported when the config was loaded; anything new is only logged.
    private func rebuildBindings() {
        for p in apply(store.config) where !store.problems.contains(p) {
            log.warning("\(p, privacy: .public)")
        }
    }

    private func setStatusTitle(_ text: String?) {
        guard let item = statusItem, let button = item.button else { return }
        if let text, !text.isEmpty {
            item.length = NSStatusItem.variableLength
            button.title = text
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
            item.length = NSStatusItem.squareLength
        }
    }

    private func setStatusSteaming(_ on: Bool) {
        guard on != statusSteaming else { return }
        statusSteaming = on
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let description = statusSteaming ? "\(displayName), sleep suspended" : displayName
        button.image = StatusIcon.image(steaming: statusSteaming, accessibilityDescription: description)
        button.toolTip = description
    }

    private func inputStateChanged() {
        let message: String? = switch input.state {
        case .waitingForAccessibility:
            "Accessibility not granted: key bindings and gestures are off until you grant it to \(displayName) in System Settings › Privacy & Security › Accessibility"
        case .failed: "the input tap could not be created; key bindings and gestures are off (retrying)"
        case .disabled: "macOS disabled the input tap and it would not come back (retrying)"
        case .notStarted, .enabled: nil
        }
        warnings.set("accessibility", source: "teakit", message)
    }

    /// Everything worth a notification: config problems and warnings.
    private func problemsChanged() {
        notifier.update(store.problems.map { "config: \($0)" } + warnings.all.map(\.message))
    }

    // MARK: Keybinds in the split pair

    /// `quitting`: an app whose quit is being announced, in case it's still listed.
    private func findKeybindsRunner(quitting: Int32? = nil) -> RunningTeaApp? {
        guard !spec.modules.contains(.utils) else { return nil }
        return keybindsRunner(for: spec, ownBundleID: Bundle.main.bundleIdentifier ?? spec.bundleID,
                              ownPID: getpid(), running: runningTeaApps().filter { $0.pid != quitting })
    }

    /// TeaUtils starting or quitting next to TeaWM moves `[keybinds]` between them: looked at
    /// when a teacup app launches or quits, and every 5 s in case that wasn't announced. Both
    /// may register them for those few seconds at most; a session tap that matches a binding
    /// swallows the key, so the other app's tap shouldn't see it, and one press should still
    /// run one command (testing-stage-6c section 5 checks).
    private func observeTeaApps() {
        guard !spec.modules.contains(.utils) else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier, AppSpec.forBundleID(id) != nil else { return }
                let quitting = name == NSWorkspace.didTerminateApplicationNotification ? app?.processIdentifier : nil
                MainActor.assumeIsolated { self?.recheckKeybinds(quitting: quitting) }
            })
        }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recheckKeybinds() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        keybindsTimer = t
    }

    private func recheckKeybinds(quitting: Int32? = nil) {
        let now = findKeybindsRunner(quitting: quitting)
        guard now != keybindsElsewhere else { return }
        keybindsElsewhere = now
        log.notice("keybinds: \(now.map { "now run by \($0)" } ?? "run here again", privacy: .public)")
        if started { rebuildBindings() }
    }

    /// For `status`.
    private var keybindsDescription: String {
        let n = store.config.keybinds.count
        let count = "\(n) keybind\(n == 1 ? "" : "s")"
        if let other = keybindsElsewhere { return "\(count), run by \(other), not here" }
        return "\(count), run here"
    }

    // MARK: No double running

    /// Asks LaunchServices which teacup apps are running. Every known bundle ID, installed and
    /// dev, is checked by ID, so this needs no shared lock file or socket between the apps and
    /// can't be fooled by a stale one. An app the user started from Finder, `open` or launchd
    /// is listed; so is one started straight from its binary, because NSApplication registers
    /// it with LaunchServices as it starts.
    private func runningConflicts() -> [Conflict] {
        findConflicts(for: spec, ownPID: getpid(), running: runningTeaApps())
    }

    private func runningTeaApps() -> [(bundleID: String, pid: Int32)] {
        AppSpec.all.flatMap(\.bundleIDs).flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { !$0.isTerminated }
                .map { (bundleID: id, pid: $0.processIdentifier) }
        }
    }

    /// Refuses to start: logs, tells a terminal if there is one, otherwise shows an alert, since
    /// an app started at login has nowhere else to say why it isn't there.
    private func refuse(_ reason: String) {
        let message = "\(displayName) did not start: \(reason)"
        log.error("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        if isatty(STDERR_FILENO) == 0 {
            let alert = NSAlert()
            alert.messageText = "\(displayName) did not start"
            alert.informativeText = reason.prefix(1).uppercased() + reason.dropFirst() + ". Quit it first."
            alert.addButton(withTitle: "OK")
            NSApp.activate()
            alert.runModal()
        }
        exit(1)
    }

    // MARK: Menu

    var moduleList: String { modules.map(\.id.rawValue).joined(separator: ", ") }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title = NSMenuItem(title: "\(displayName) \(appVersion)", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        // Each module's own sections.
        for section in modules.flatMap({ $0.menuSections() }) {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: section.title))
            if section.items.isEmpty {
                menu.addItem(disabled("Nothing here yet"))
            }
            for mi in section.items { menu.addItem(mi) }
        }

        // TeaKit's: problems first, since the menu is where you look when something's wrong.
        menu.addItem(.separator())
        let problems = store.problems
        let warns = warnings.all
        if !problems.isEmpty || !warns.isEmpty {
            menu.addItem(.sectionHeader(title: "Problems"))
            for p in problems { menu.addItem(problemItem("Config: " + p)) }
            for w in warns { menu.addItem(problemItem(w.message)) }
            menu.addItem(.separator())
        }

        if AXIsProcessTrusted() {
            menu.addItem(disabled("Accessibility Granted"))
        } else {
            menu.addItem(item("Grant Accessibility…", #selector(openAccessibilitySettings)))
        }
        let binds = NSMenuItem(title: "Keybinds", action: nil, keyEquivalent: "")
        binds.submenu = keybindsMenu()
        menu.addItem(binds)
        menu.addItem(item("Reload Config", #selector(reloadConfig)))
        menu.addItem(item("Open Config", #selector(openConfig)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit \(displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        SwitchMenuItemView.alignTitles(in: menu)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: "")
        mi.target = self
        return mi
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    /// A problem row: shortened in the menu, whole in its tooltip; clicking opens the config.
    private func problemItem(_ text: String) -> NSMenuItem {
        let short = text.count > 70 ? String(text.prefix(69)) + "…" : text
        let mi = item("⚠︎ " + short, #selector(openConfig))
        mi.toolTip = text
        return mi
    }

    /// `[keybinds]`: clicking one runs it, as if its keys had been pressed.
    private func keybindsMenu() -> NSMenu {
        let menu = NSMenu()
        let binds = store.config.keybinds
        if binds.isEmpty {
            menu.addItem(disabled("No keybinds set"))
        } else if let other = keybindsElsewhere {
            // Their keys are TeaUtils'; a click here still runs one.
            menu.addItem(disabled("Keys handled by \(other.app.name)\(other.bundleID.hasSuffix(AppSpec.devSuffix) ? " Dev" : "")"))
        }
        let active = Set(input.bindings.bindings.values.map(\.id))
        for bind in binds {
            var title = bind.command
            if title.count > 48 { title = String(title.prefix(47)) + "…" }
            let ok = keybindsElsewhere != nil || active.contains(bind.id)
            let mi = item(ok ? title : "⚠︎ " + title, #selector(runKeybind(_:)))
            mi.representedObject = bind.name
            mi.toolTip = "\(bind.combo.display)  \(bind.name)\n\(bind.command)"
            mi.showShortcut(bind.combo)
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        menu.addItem(item("Edit Keybinds…", #selector(openConfig)))
        return menu
    }

    @objc func runKeybind(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let bind = store.config.keybinds.first(where: { $0.name == name }) else { return }
        KeybindRunner.run(bind)
    }

    @objc func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func reloadConfig() { store.reloadNow() }

    /// Opens the config in its default app, or shows it in Finder if `.toml` has none.
    @objc func openConfig() {
        let url = store.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
            return
        }
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Commands from the CLI

    func handle(_ argv: [String]) async -> IPCResponse {
        ipcLog.debug("command: \(argv.joined(separator: " "), privacy: .public)")
        guard let cmd = argv.first else { return .ok(usage) }
        switch cmd {
        case "status":
            switch Array(argv.dropFirst()) {
            case []: return .ok(statusReport().text())
            case ["--json"]: return .ok(statusReport().json())
            default: return .fail("usage: \(spec.cliName) status [--json]", code: 2)
            }
        case "reload":
            store.reloadNow()
            if store.problems.isEmpty { return .ok("\(store.url.path): \(store.stateDescription)") }
            return .fail((["\(store.url.path): \(store.stateDescription)"] + store.problems).joined(separator: "\n"))
        case "quit":
            // After the reply has gone out, so the CLI doesn't report a crash.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) }
            return .ok()
        case "help", "-h", "--help":
            return .ok(usage)
        case "version", "--version":
            return .ok("\(spec.cliName) \(appVersion)")
        case "config":
            // The CLI answers these itself; only an old CLI would send them here.
            return .fail("\(spec.cliName) config: runs in the CLI, not the app", code: 2)
        default:
            if let command = commands[cmd] {
                return await command.run(Array(argv.dropFirst()))
            }
            // Every app accepts the same command tree (design 2.4), so a command for a module
            // this app doesn't contain gets a pointer to the app that does.
            if let owner = ModuleID.owning(command: cmd) {
                if spec.modules.contains(owner) {
                    return .fail("\(spec.cliName) \(cmd): not implemented yet", code: 2)
                }
                let others = AppSpec.all.filter { $0.modules.contains(owner) }.map(\.cliName)
                return .fail("\(spec.cliName) \(cmd): \(spec.name) doesn't contain the \(owner) module; use \(others.joined(separator: " or "))", code: 2)
            }
            return .fail("unknown command '\(cmd)'\n\n\(usage)", code: 2)
        }
    }

    private var usage: String { usageText(for: spec, commands: modules.flatMap(\.commands)) }

    func statusReport() -> StatusReport {
        let c = input.counters.snapshot
        let now = TapCounters.now()
        let table = input.bindings
        let keybindCommands = Dictionary(store.config.keybinds.map { ($0.id, $0.command) }, uniquingKeysWith: { a, _ in a })
        return StatusReport(
            app: .init(name: displayName, version: appVersion, bundleID: Bundle.main.bundleIdentifier ?? spec.bundleID,
                       path: Bundle.main.bundlePath, pid: getpid()),
            modules: modules.map { .init(id: $0.id.rawValue, name: $0.displayName, status: $0.statusLines()) },
            accessibility: AXIsProcessTrusted(),
            socket: socketPath,
            config: .init(path: store.url.path, state: store.stateDescription,
                          exists: !store.fileMissing, lastRead: store.lastRead, lastLoaded: store.lastApplied,
                          keptLastGood: store.keptLastGood, problems: store.problems,
                          superModifiers: "\(store.config.superModifiers.configName) (\(store.config.superModifiers.display))"),
            input: .init(tap: input.stateDescription, events: c.events, swallowed: c.swallowed, reenables: c.reenables,
                         disabledByTimeout: c.timeouts, disabledByUserInput: c.userInputDisables,
                         slowestCallbackMicroseconds: c.maxCallbackNs / 1000,
                         lastEventSecondsAgo: c.lastEventNs == 0 ? nil : (now &- c.lastEventNs) / 1_000_000_000,
                         bindings: table.count, subscribers: input.subscriberCount,
                         gestures: input.gestureSummary, keybinds: keybindsDescription,
                         hotkeys: input.hotkeySummary),
            bindings: table.sorted.map { .init(id: $0.id, combo: $0.combo.display, command: keybindCommands[$0.id]) },
            warnings: warnings.all.map { .init(source: $0.source, message: $0.message) }
        )
    }
}

public extension NSMenuItem {
    /// Purely informational: shows a global shortcut (a key binding) next to the item.
    func showShortcut(_ combo: KeyCombo) {
        keyEquivalent = Self.keyEquivalent(for: combo.key)
        var mask: NSEvent.ModifierFlags = []
        if combo.modifiers.contains(.command) { mask.insert(.command) }
        if combo.modifiers.contains(.control) { mask.insert(.control) }
        if combo.modifiers.contains(.option) { mask.insert(.option) }
        if combo.modifiers.contains(.shift) { mask.insert(.shift) }
        keyEquivalentModifierMask = mask
    }

    /// The character NSMenuItem draws for a key name (so ↩, ←, F5 etc. show up too).
    private static func keyEquivalent(for key: String) -> String {
        func fn(_ code: Int) -> String { String(Character(UnicodeScalar(UInt16(code))!)) }
        switch key {
        case "return": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "delete": return "\u{8}"
        case "escape": return "\u{1b}"
        case "left": return fn(NSLeftArrowFunctionKey)
        case "right": return fn(NSRightArrowFunctionKey)
        case "up": return fn(NSUpArrowFunctionKey)
        case "down": return fn(NSDownArrowFunctionKey)
        default:
            if key.count == 1 { return key }
            if KeyCombo.isFunctionKey(key), let n = Int(key.dropFirst()), (1...20).contains(n) { return fn(NSF1FunctionKey + n - 1) }
            return ""
        }
    }
}
