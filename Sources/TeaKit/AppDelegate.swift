import AppKit
import ApplicationServices

/// The menubar app shell every teacup app shares: start-up checks, status item, control socket,
/// and starting and stopping the modules.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let spec: AppSpec
    let modules: [TeaModule]

    private var statusItem: NSStatusItem?
    private var server: IPCServer?
    private var signalSources: [DispatchSourceSignal] = []
    private var started = false

    init(spec: AppSpec, modules: [TeaModule]) {
        self.spec = spec
        self.modules = modules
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
        item.button?.image = StatusIcon.image(accessibilityDescription: displayName)
        item.button?.toolTip = displayName
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        do {
            try Paths.ensurePrivateDir(Paths.stateDir(for: spec))
            let server = IPCServer(path: socketPath) { [weak self] args in
                guard let self else { return .fail("app is shutting down") }
                return self.handle(args)
            }
            try server.start()
            self.server = server
        } catch {
            log.error("control socket failed: \(String(describing: error), privacy: .public)")
        }

        for module in modules { module.start() }
        started = true
        log.info("\(self.displayName, privacy: .public) started with modules \(self.moduleList, privacy: .public); accessibility \(AXIsProcessTrusted() ? "granted" : "missing", privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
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

    // MARK: No double running

    /// Asks LaunchServices which teacup apps are running. Every known bundle ID, installed and
    /// dev, is checked by ID, so this needs no shared lock file or socket between the apps and
    /// can't be fooled by a stale one. An app the user started from Finder, `open` or launchd
    /// is listed; so is one started straight from its binary, because NSApplication registers
    /// it with LaunchServices as it starts.
    private func runningConflicts() -> [Conflict] {
        let running = AppSpec.all.flatMap(\.bundleIDs).flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { !$0.isTerminated }
                .map { (bundleID: id, pid: $0.processIdentifier) }
        }
        return findConflicts(for: spec, ownPID: getpid(), running: running)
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

        menu.addItem(.sectionHeader(title: "Modules"))
        for module in modules {
            let mi = NSMenuItem(title: module.displayName, action: nil, keyEquivalent: "")
            mi.isEnabled = false
            menu.addItem(mi)
        }

        menu.addItem(.separator())
        if AXIsProcessTrusted() {
            let ok = NSMenuItem(title: "Accessibility Granted", action: nil, keyEquivalent: "")
            ok.isEnabled = false
            menu.addItem(ok)
        } else {
            let grant = NSMenuItem(title: "Grant Accessibility…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit \(displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Commands from the CLI

    func handle(_ argv: [String]) -> IPCResponse {
        guard let cmd = argv.first else { return .ok(usageText(for: spec)) }
        switch cmd {
        case "status":
            return .ok(statusReport())
        case "quit":
            // After the reply has gone out, so the CLI doesn't report a crash.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) }
            return .ok()
        case "help", "-h", "--help":
            return .ok(usageText(for: spec))
        default:
            // Every app accepts the same command tree (design 2.4), so a command for a module
            // this app doesn't contain gets a pointer to the app that does.
            if let owner = ModuleID.owning(command: cmd) {
                if spec.modules.contains(owner) {
                    return .fail("\(spec.cliName) \(cmd): not implemented yet", code: 2)
                }
                let others = AppSpec.all.filter { $0.modules.contains(owner) }.map(\.cliName)
                return .fail("\(spec.cliName) \(cmd): \(spec.name) doesn't contain the \(owner) module; use \(others.joined(separator: " or "))", code: 2)
            }
            return .fail("unknown command '\(cmd)'\n\n\(usageText(for: spec))", code: 2)
        }
    }

    func statusReport() -> String {
        let id = Bundle.main.bundleIdentifier ?? spec.bundleID
        var lines: [String] = []
        lines.append("app:           \(displayName) \(appVersion) (\(id))")
        lines.append("path:          \(Bundle.main.bundlePath)")
        lines.append("pid:           \(getpid())")
        lines.append("modules:       " + modules.map { "\($0.id) (\($0.displayName))" }.joined(separator: ", "))
        lines.append("accessibility: \(AXIsProcessTrusted() ? "yes" : "no")")
        lines.append("socket:        \(socketPath)")
        lines.append("config:        \(Paths.configFile.path) (not read yet)")
        return lines.joined(separator: "\n")
    }
}

extension ModuleID {
    /// Top-level CLI commands and the module they belong to, including modules this binary
    /// wasn't built with, so the error can say which app to use instead.
    static func owning(command: String) -> ModuleID? {
        switch command {
        case "wm": return .wm
        case "clip", "clipboard", "colour", "color", "suspend", "scroll", "clean", "cleaner", "caps-lock": return .utils
        default: return nil
        }
    }
}
