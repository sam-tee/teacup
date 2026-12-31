import Foundation

/// Loads the config and reloads it live.
///
/// Which config is in force:
///  * a file with no problems comes into force as it is;
///  * a file with problems leaves **the last good config** in force, and the problems are
///    reported (status, menu, a notification), so a typo while editing never takes your key
///    bindings away;
///  * until a good config has been loaded (a first launch with a broken file), the valid parts
///    of the file are used, with defaults for the rest, or plain defaults after a syntax error;
///  * a missing file is the defaults, which is a valid config.
@MainActor
final class ConfigStore {
    let schema: ConfigSchema
    let url: URL

    /// The config in force.
    private(set) var config: TeaConfig
    /// Problems from the last read, plus any found while applying it.
    private(set) var problems: [String] = []
    private(set) var lastRead: Date?
    /// When the config in force came into force.
    private(set) var lastApplied: Date?
    private(set) var fileMissing = false
    /// The last read had problems and an earlier good config was kept.
    private(set) var keptLastGood = false
    private var hasGoodConfig = false
    private var lastText: String?
    /// The last read failed, so the next that works counts even if the text is the same.
    private var readFailed = false

    /// Brings a config into force; returns problems found while applying it (binding clashes
    /// the schema couldn't see).
    var apply: ((TeaConfig) -> [String])?
    /// After every read that changed anything.
    var onChange: (() -> Void)?

    private var watchers: [DispatchSourceFileSystemObject] = []
    private var reloadPending = false

    init(schema: ConfigSchema, url: URL) {
        self.schema = schema
        self.url = url
        self.config = schema.defaults
    }

    func start() {
        reload(force: true)
        watch()
    }

    /// `reload` from the CLI or the menu: reads the file even if it looks unchanged, and
    /// watches again, in case the file or its directory has appeared since the last try.
    func reloadNow() {
        reload(force: true)
        watch()
    }

    /// Reads the file and brings it into force if it's good. Without `force`, an unchanged
    /// file is left alone (the watchers fire for unrelated changes in the same directory).
    func reload(force: Bool) {
        let fm = FileManager.default
        let text: String
        let readProblem: String?
        if !fm.fileExists(atPath: url.path) {
            fileMissing = true
            text = ""
            readProblem = nil
        } else if let t = try? String(contentsOf: url, encoding: .utf8) {
            fileMissing = false
            text = t
            readProblem = nil
        } else {
            fileMissing = false
            text = lastText ?? ""
            readProblem = "could not read \(url.path)"
        }
        if !force, readProblem == nil, !readFailed, text == lastText { return }
        readFailed = readProblem != nil
        lastRead = Date()

        var found: [String]
        if let readProblem {
            found = [readProblem]
            keptLastGood = hasGoodConfig
        } else {
            lastText = text
            let result = schema.parse(text)
            found = result.problems
            if let parsed = result.config, result.problems.isEmpty || !hasGoodConfig {
                found += (apply?(parsed) ?? []).filter { !found.contains($0) }
                config = parsed
                lastApplied = lastRead
                hasGoodConfig = found.isEmpty
                keptLastGood = false
            } else {
                keptLastGood = hasGoodConfig
            }
        }
        // Nothing usable at all on the first read (a syntax error): modules still need a config.
        if lastApplied == nil {
            _ = apply?(config)
            lastApplied = lastRead
        }
        problems = found

        if found.isEmpty {
            configLog.info("loaded \(self.url.path, privacy: .public)\(self.fileMissing ? " (not found; using defaults)" : "", privacy: .public)")
        } else {
            let verdict = keptLastGood ? "keeping the last good config" : "using what was valid, with defaults for the rest"
            configLog.warning("\(self.url.path, privacy: .public): \(found.count) problem(s), \(verdict, privacy: .public)")
            for p in found { configLog.warning("\(p, privacy: .public)") }
        }
        onChange?()
    }

    /// Watches the file's directory (editors that save by rename, and nix-darwin swapping the
    /// symlink) and the file itself, through the symlink if it is one (in-place writes).
    /// Re-armed after every reload, because a replaced file orphans the watched inode. Not
    /// the symlink target's directory: under nix-darwin that's /nix/store, which changes all
    /// the time. If the directory doesn't exist yet, the nearest one above it that does is
    /// watched instead, until it appears.
    private func watch() {
        for w in watchers { w.cancel() }
        watchers = []
        var directory = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.path), directory.path != "/" {
            directory.deleteLastPathComponent()
        }
        let paths = [directory.path, url.resolvingSymlinksInPath().path]
        for path in Set(paths) {
            if let w = makeWatcher(path) { watchers.append(w) }
        }
        if watchers.isEmpty {
            configLog.notice("can't watch \(directory.path, privacy: .public); use `reload` after changing the config")
        }
    }

    private func makeWatcher(_ path: String) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .attrib, .link],
                                                            queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        return src
    }

    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        // Editors write in several steps; read once they've finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadPending = false
                self.reload(force: false)
                self.watch()
            }
        }
    }

    // MARK: Status

    var stateDescription: String {
        guard let lastRead else { return "not read yet" }
        let read = Self.time(lastRead)
        if !problems.isEmpty {
            if keptLastGood, let lastApplied {
                return "read \(read): \(problems.count) problem(s); keeping the config loaded \(Self.time(lastApplied))"
            }
            return "read \(read): \(problems.count) problem(s); using what was valid, with defaults for the rest"
        }
        if fileMissing { return "not found; using defaults (read \(read))" }
        return "loaded \(lastApplied.map(Self.time) ?? read)"
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }
}
