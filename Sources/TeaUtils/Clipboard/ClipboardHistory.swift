import AppKit
import TeaUtilsCore

/// Clipboard history: polls the general pasteboard, applies the ignore rules, de-duplicates,
/// and writes every change straight through to the database (`ClipStore`).
///
/// Runs only between `start` and `stop`, which the module calls as the config allows:
/// stopped, there's no polling and the database is closed, so nothing is read or written.
@MainActor
final class ClipboardHistory {
    private(set) var list = ClipHistoryList()
    var items: [ClipItem] { list.items }
    private(set) var paused = false
    private(set) var ignoreNext = false
    /// What the clipboard holds now, i.e. what ⌘V pastes, as far as the history knows: the
    /// item it was recorded or bumped as, or that it isn't in the history (copied while
    /// recording was off, skipped by an ignore rule, or deleted since).
    enum Current: Equatable {
        case empty
        case item(Int)
        case notInHistory
    }

    private var currentState = Current.empty
    /// Something changed that the panel or menu shows.
    var onChange: (() -> Void)?

    private var settings = ClipboardSettings()
    private var filter = ClipFilter()
    var searchMode: SearchMode { settings.searchMode }
    private var changeCount = 0
    private var timer: Timer?
    private var deactivationObserver: NSObjectProtocol?

    let dbURL: URL
    private var store: ClipStore?
    /// Why the history isn't being saved, if it isn't.
    private(set) var storeProblem: String?

    /// For `status`: when the last copy was recorded or skipped, and what or why. Never the
    /// contents.
    private(set) var lastCapture: (date: Date, kind: ClipItem.Kind, app: String?)?
    private(set) var lastSkip: (date: Date, reason: ClipFilter.Skip)?

    init(dbURL: URL) {
        self.dbURL = dbURL
    }

    var isRunning: Bool { timer != nil }

    // MARK: Lifecycle

    func apply(_ s: ClipboardSettings) {
        let intervalChanged = s.pollInterval != settings.pollInterval
        settings = s
        filter = ClipFilter(ignoreApps: s.ignoreApps, ignoreRegex: s.ignoreRegex, ignoreTypes: s.ignoreTypes,
                            maxItemMB: s.maxItemMB, storeImages: s.storeImages, storeFiles: s.storeFiles)
        guard isRunning else { return }
        prune()
        if intervalChanged { restartTimer() }
        onChange?()
    }

    /// Opens the database, loads the history and starts polling. Whatever is on the clipboard
    /// now (copied while stopped) isn't recorded.
    func start() {
        guard !isRunning else { return }
        open()
        changeCount = NSPasteboard.general.changeCount
        identifyCurrent()
        restartTimer()
        // A copy made just before you switch apps belongs to the app you left, so `ignore_apps`
        // must see that one, not whichever is in front at the next poll.
        deactivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            let left = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.poll(copiedIn: left) }
        }
        prune()
        onChange?()
    }

    /// Stops polling and closes the database.
    func stop() {
        guard isRunning else { return }
        timer?.invalidate()
        timer = nil
        if let deactivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(deactivationObserver) }
        deactivationObserver = nil
        store = nil
        list = ClipHistoryList()
        ignoreNext = false
        currentState = .empty
        onChange?()
    }

    private func open() {
        do {
            store = try ClipStore(url: dbURL)
            storeProblem = nil
        } catch {
            utilsLog.error("clipboard: cannot open \(self.dbURL.path, privacy: .public): \(String(describing: error), privacy: .public); history won't be saved")
            storeProblem = "can't open \(dbURL.path): \(error)"
            store = try? ClipStore(inMemory: ())
        }
        do {
            list = ClipHistoryList(try store?.loadItems() ?? [])
        } catch {
            utilsLog.error("clipboard: cannot read the history: \(String(describing: error), privacy: .public)")
            storeProblem = "can't read \(dbURL.path): \(error)"
            list = ClipHistoryList()
        }
    }

    private func restartTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: settings.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = settings.pollInterval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setPaused(_ p: Bool) {
        paused = p
        // Don't capture whatever was copied while paused once we resume.
        changeCount = NSPasteboard.general.changeCount
        onChange?()
    }

    func setIgnoreNext() {
        // A copy made since the last poll isn't the next one.
        if isRunning { poll() }
        ignoreNext = true
        onChange?()
    }

    // MARK: Capture

    /// What ⌘V pastes now. Catches up with the pasteboard first, so it's right even between
    /// polls (the menu asks as it opens).
    var current: Current {
        guard isRunning else { return .empty }
        poll()
        if case let .item(id) = currentState, list.item(id) == nil { return .notInHistory }
        return currentState
    }

    /// - Parameter app: the app the copy was made in, if it's not the one in front.
    private func poll(copiedIn app: NSRunningApplication? = nil) {
        let pb = NSPasteboard.general
        guard pb.changeCount != changeCount else { return }
        changeCount = pb.changeCount
        // Until a capture below says which item it is.
        currentState = (pb.pasteboardItems ?? []).isEmpty ? .empty : .notInHistory
        if paused { return }
        if ignoreNext {
            ignoreNext = false
            onChange?()
            return
        }
        capture(pb, from: app ?? NSWorkspace.shared.frontmostApplication)
    }

    /// At start: which item, if any, is on the clipboard already. Reads it as a capture
    /// would, but records nothing.
    private func identifyCurrent() {
        let pb = NSPasteboard.general
        guard !(pb.pasteboardItems ?? []).isEmpty else { return currentState = .empty }
        let contents = readContents(pb)
        let found = contents.isEmpty ? nil : list.item(hash: ClipStore.hash(contents))
        currentState = found.map { .item($0.id) } ?? .notInHistory
    }

    /// The pasteboard's contents as the history stores them: the storable types the filter
    /// wants, per pasteboard item.
    private func readContents(_ pb: NSPasteboard) -> ClipContents {
        var contents: ClipContents = []
        for pbItem in pb.pasteboardItems ?? [] {
            let types = Set(pbItem.types.map(\.rawValue))
            var reps: [ClipRep] = []
            for t in ClipType.storable where types.contains(t) && filter.wants(type: t) {
                guard let d = pbItem.data(forType: NSPasteboard.PasteboardType(t)) else { continue }
                reps.append(ClipRep(type: t, data: d))
            }
            let kept = filter.keep(reps)
            if !kept.isEmpty { contents.append(kept) }
        }
        return contents
    }

    private func capture(_ pb: NSPasteboard, from front: NSRunningApplication?) {
        if let skip = filter.skip(types: (pb.types ?? []).map(\.rawValue), app: front?.bundleIdentifier) {
            return skipped(skip)
        }
        let contents = readContents(pb)
        let text = pb.string(forType: .string)
        if let skip = filter.skip(contents: contents, text: text) { return skipped(skip) }


        let hash = ClipStore.hash(contents)
        let now = Date()
        if let existing = list.item(hash: hash) {
            currentState = .item(existing.id)
            bump(existing.id, at: now)
            lastCapture = (now, existing.kind, front?.localizedName)
            return
        }
        var item = ClipItem.captured(contents, text: text, hash: hash, at: now, app: front?.bundleIdentifier,
                                     appName: front?.localizedName, imageSize: Self.pixelSize)
        do {
            guard let store else { return }
            item.id = try store.insert(item, contents: contents)
        } catch {
            utilsLog.error("clipboard: failed to store item: \(String(describing: error), privacy: .public)")
            return
        }
        list.add(item)
        currentState = .item(item.id)
        lastCapture = (now, item.kind, front?.localizedName)
        prune()
        onChange?()
    }

    private func skipped(_ reason: ClipFilter.Skip) {
        lastSkip = (Date(), reason)
        // The reason never includes what was copied; an ignore_regex pattern is config.
        utilsLog.info("clipboard: skipped a copy: \(reason.description, privacy: .public)")
        onChange?()
    }

    static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        NSBitmapImageRep(data: data).map { ($0.pixelsWide, $0.pixelsHigh) }
    }

    // MARK: Actions

    func item(_ id: Int) -> ClipItem? { list.item(id) }

    /// Puts an item back on top of the clipboard (no paste).
    @discardableResult
    func select(_ id: Int) -> Bool {
        guard list.item(id) != nil, let contents = try? store?.contents(id), !contents.isEmpty else { return false }
        let pbItems = contents.map { reps in
            let pi = NSPasteboardItem()
            for rep in reps { pi.setData(rep.data, forType: NSPasteboard.PasteboardType(rep.type)) }
            return pi
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects(pbItems) else { return false }
        // Our own write: bump the existing entry instead of recording a duplicate.
        changeCount = pb.changeCount
        currentState = .item(id)
        bump(id, at: Date())
        return true
    }

    private func bump(_ id: Int, at date: Date) {
        guard let item = list.bump(id, at: date) else { return }
        write { try $0.touch(item) }
        onChange?()
    }

    /// False if there's no such item, or it couldn't be deleted from the database (it's kept
    /// then: it would be back at the next start).
    @discardableResult
    func delete(_ id: Int) -> Bool {
        guard list.item(id) != nil, write({ try $0.delete([id]) }) else { return false }
        list.remove(id)
        onChange?()
        return true
    }

    @discardableResult
    func setPinned(_ id: Int, _ pinned: Bool) -> Bool {
        guard list.setPinned(id, pinned) else { return false }
        write { try $0.setPinned(id, pinned) }
        if !pinned { prune() }
        onChange?()
        return true
    }

    /// Returns how many items went, or nil if they couldn't be deleted from the database.
    @discardableResult
    func clear(includingPinned: Bool) -> Int? {
        var rest = list
        let removed = rest.clear(includingPinned: includingPinned)
        guard write({ try $0.delete(removed) }) else { return nil }
        list = rest
        onChange?()
        return removed.count
    }

    /// Full text of an item (the in-memory copy may be truncated).
    func fullText(_ item: ClipItem) -> String? {
        (try? store?.text(item.id)) ?? item.text
    }

    func imageData(_ item: ClipItem) -> Data? {
        try? store?.firstData(item.id, types: [ClipType.png, ClipType.tiff])
    }

    // MARK: Persistence

    @discardableResult
    private func prune() -> [Int] {
        let removed = list.prune(keeping: settings.historySize)
        write { try $0.delete(removed) }
        return removed
    }

    /// Whether it worked; the log says why if not.
    @discardableResult
    private func write(_ body: (ClipStore) throws -> Void) -> Bool {
        guard let store else { return false }
        do {
            try body(store)
            return true
        } catch {
            utilsLog.error("clipboard: write failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
