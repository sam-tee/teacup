import Foundation

// Pure: Foundation only. Clipboard history's rules, taken out of mac-utils' ClipboardHistory
// so they can be tested: what's kept of a copy and what's skipped, how an item is described,
// ordering, de-duplication, pruning, and the plan for importing mac-utils' history. The
// pasteboard, the database and the hash (CryptoKit) stay in TeaUtils.

/// The pasteboard types (UTIs) the history stores, in the order they're read and kept.
public enum ClipType {
    public static let string = "public.utf8-plain-text"
    public static let rtf = "public.rtf"
    public static let html = "public.html"
    public static let png = "public.png"
    public static let tiff = "public.tiff"
    public static let fileURL = "public.file-url"

    public static let storable = [string, rtf, html, png, tiff, fileURL]
    public static let images: Set<String> = [png, tiff]
}

/// One representation of one pasteboard item, e.g. its plain text or its PNG.
public struct ClipRep: Equatable, Sendable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

/// What one copy holds: a pasteboard can carry several items (several files, say), each with
/// several representations.
public typealias ClipContents = [[ClipRep]]

/// One history entry. The pasteboard data itself lives in the database and is read on
/// demand; this is the light row kept in memory for the list and search. As mac-utils has it.
public struct ClipItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image, files, other }

    public var id: Int
    public var kind: Kind
    public var title: String
    /// Plain text (truncated to `textSearchLimit`) for search and quick CLI output.
    public var text: String?
    /// SHA-256 of the contents (`ClipboardHistory.hash`): the same copy twice is one item.
    public var hash: String
    public var firstCopied: Date
    public var lastCopied: Date
    public var copies: Int
    public var pinned: Bool
    /// Bundle ID and name of the app that was frontmost when it was copied.
    public var app: String?
    public var appName: String?

    /// Characters of text kept in memory and in the `text` column; the full text stays in
    /// the contents.
    public static let textSearchLimit = 20_000
    /// Characters of condensed text in a title.
    public static let titleLimit = 300

    public init(id: Int, kind: Kind, title: String, text: String?, hash: String, firstCopied: Date,
                lastCopied: Date, copies: Int = 1, pinned: Bool = false, app: String? = nil, appName: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.hash = hash
        self.firstCopied = firstCopied
        self.lastCopied = lastCopied
        self.copies = copies
        self.pinned = pinned
        self.app = app
        self.appName = appName
    }

    /// A new item for a copy just made (its id is set when it's stored).
    /// `imageSize` gives an image's pixel size, which needs AppKit.
    public static func captured(_ contents: ClipContents, text: String?, hash: String, at date: Date,
                                app: String?, appName: String?,
                                imageSize: (Data) -> (width: Int, height: Int)?) -> ClipItem {
        let (kind, title) = describe(contents, text: text, imageSize: imageSize)
        return ClipItem(id: 0, kind: kind, title: title, text: text.map { String($0.prefix(textSearchLimit)) },
                        hash: hash, firstCopied: date, lastCopied: date, app: app, appName: appName)
    }

    /// Files first (named), then text (condensed), then an image (its size), else the first
    /// type. As mac-utils describes them.
    public static func describe(_ contents: ClipContents, text: String?,
                                imageSize: (Data) -> (width: Int, height: Int)?) -> (Kind, String) {
        let all = contents.flatMap { $0 }
        let fileURLs = all.filter { $0.type == ClipType.fileURL }.compactMap { URL(dataRepresentation: $0.data, relativeTo: nil) }
        if !fileURLs.isEmpty {
            let names = fileURLs.map(\.lastPathComponent)
            let title = names.count == 1 ? names[0] : "\(names.count) files: " + names.joined(separator: ", ")
            return (.files, title)
        }
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let condensed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (.text, String(condensed.prefix(titleLimit)))
        }
        if let img = all.first(where: { ClipType.images.contains($0.type) }), let size = imageSize(img.data) {
            return (.image, "Image \(size.width)×\(size.height)")
        }
        return (.other, all.first?.type ?? "Unknown")
    }

    /// What search matches against: the title (the start of the text) first, so fuzzy
    /// matches prefer it, then the source app and the full (truncated) text.
    public var searchText: String { title + "\n" + (appName ?? "") + "\n" + (text ?? "") }
}

/// The ignore rules (`[clipboard]`'s `ignore_*`, `max_item_mb`, `store_images`,
/// `store_files`): which copies are skipped, and what's kept of the rest. mac-utils' rules,
/// in its order: marker types, then the frontmost app, then the representations, then the text.
public struct ClipFilter {
    /// Markers defined by nspasteboard.org; always ignored, whatever the config says.
    public static let alwaysIgnoredTypes = [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.AutoGeneratedType",
    ]

    /// `ignore_types`' default: password managers and text expanders.
    public static let defaultIgnoredTypes = [
        "com.agilebits.onepassword",
        "com.typeit4me.clipping",
        "de.petermaurer.TransientPasteboardType",
        "Pasteboard generator type",
        "net.antelle.keeweb",
    ]

    /// Why a copy wasn't recorded. Never includes what was copied.
    public enum Skip: Equatable, Sendable, CustomStringConvertible {
        /// A pasteboard type that marks it private or transient.
        case markedType(String)
        /// Copied in an app in `ignore_apps`.
        case app(String)
        /// Nothing the history stores, or everything over `max_item_mb` or switched off.
        case nothingStorable
        /// Only whitespace.
        case blank
        /// Text matching `ignore_regex` (the pattern).
        case pattern(String)

        public var description: String {
            switch self {
            case .markedType(let t): "marked \(t)"
            case .app(let a): "copied in \(a) (ignore_apps)"
            case .nothingStorable: "nothing storable (type, size or store_images/store_files)"
            case .blank: "only whitespace"
            case .pattern(let p): "matches ignore_regex '\(p)'"
            }
        }
    }

    public var ignoreApps: Set<String>
    /// `ignore_types` plus `alwaysIgnoredTypes`.
    public var ignoredTypes: Set<String>
    /// `ignore_regex`, compiled; invalid patterns are left out (`config check` reports them).
    public private(set) var patterns: [NSRegularExpression]
    public var maxItemBytes: Int
    public var storeImages: Bool
    public var storeFiles: Bool

    public init(ignoreApps: [String] = [], ignoreRegex: [String] = [], ignoreTypes: [String] = ClipFilter.defaultIgnoredTypes,
                maxItemMB: Double = 20, storeImages: Bool = true, storeFiles: Bool = true) {
        self.ignoreApps = Set(ignoreApps)
        ignoredTypes = Set(Self.alwaysIgnoredTypes + ignoreTypes)
        patterns = ignoreRegex.compactMap { try? NSRegularExpression(pattern: $0) }
        maxItemBytes = Int(maxItemMB * 1_048_576)
        self.storeImages = storeImages
        self.storeFiles = storeFiles
    }

    /// The checks that need no data: the pasteboard's types and the frontmost app.
    public func skip(types: [String], app: String?) -> Skip? {
        if let marker = types.first(where: { ignoredTypes.contains($0) }) { return .markedType(marker) }
        if let app, ignoreApps.contains(app) { return .app(app) }
        return nil
    }

    /// Whether a representation of this type is worth reading.
    public func wants(type: String) -> Bool {
        guard ClipType.storable.contains(type) else { return false }
        if !storeImages && ClipType.images.contains(type) { return false }
        if !storeFiles && type == ClipType.fileURL { return false }
        return true
    }

    /// What's kept of one pasteboard item's representations: wanted types, not empty, not over
    /// the size limit, and no TIFF next to a PNG (the same image twice; the PNG is smaller).
    public func keep(_ reps: [ClipRep]) -> [ClipRep] {
        var kept = reps.filter { wants(type: $0.type) && !$0.data.isEmpty && $0.data.count <= maxItemBytes }
        if kept.contains(where: { $0.type == ClipType.png }) {
            kept.removeAll { $0.type == ClipType.tiff }
        }
        return kept
    }

    /// The checks on what was kept (`keep` applied to each item, empty items dropped) and the
    /// plain text.
    public func skip(contents: ClipContents, text: String?) -> Skip? {
        guard !contents.isEmpty else { return .nothingStorable }
        guard let text else { return nil }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && contents.allSatisfy({ $0.count == 1 }) {
            return .blank
        }
        let range = NSRange(text.startIndex..., in: text)
        if let p = patterns.first(where: { $0.firstMatch(in: text, range: range) != nil }) {
            return .pattern(p.pattern)
        }
        return nil
    }
}

/// The history in memory, in display order: pinned first, then the most recently copied.
/// Every change here is one the database makes too (ClipboardHistory writes it through).
public struct ClipHistoryList: Equatable, Sendable {
    public private(set) var items: [ClipItem]

    public init(_ items: [ClipItem] = []) {
        self.items = items
        sort()
    }

    public var count: Int { items.count }
    public var pinnedCount: Int { items.count { $0.pinned } }

    public func item(_ id: Int) -> ClipItem? { items.first { $0.id == id } }

    /// The item with these contents, if they were copied before: a new copy of it is a bump,
    /// not a second item.
    public func item(hash: String) -> ClipItem? { items.first { $0.hash == hash } }

    /// The newest unpinned item (`clip last`).
    public var newestUnpinned: ClipItem? { items.filter { !$0.pinned }.max { $0.lastCopied < $1.lastCopied } }

    public mutating func add(_ item: ClipItem) {
        items.append(item)
        sort()
    }

    /// Copied again: newest now, one more copy. Returns the updated item.
    @discardableResult
    public mutating func bump(_ id: Int, at date: Date) -> ClipItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        items[i].lastCopied = date
        items[i].copies += 1
        let item = items[i]
        sort()
        return item
    }

    @discardableResult
    public mutating func remove(_ id: Int) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
        items.remove(at: i)
        return true
    }

    @discardableResult
    public mutating func setPinned(_ id: Int, _ pinned: Bool) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
        items[i].pinned = pinned
        sort()
        return true
    }

    /// Removes the unpinned items, or all of them; returns their ids.
    public mutating func clear(includingPinned: Bool) -> [Int] {
        let removed = items.filter { includingPinned || !$0.pinned }.map(\.id)
        items = includingPinned ? [] : items.filter(\.pinned)
        return removed
    }

    /// The ids `prune(keeping:)` would remove: the oldest unpinned items beyond `limit`.
    /// Pinned items never count and are never removed.
    public static func pruning(_ items: [ClipItem], keeping limit: Int) -> [Int] {
        let unpinned = items.filter { !$0.pinned }.sorted(by: newestFirst)
        return unpinned.dropFirst(max(limit, 0)).map(\.id)
    }

    /// Keeps at most `limit` unpinned items; returns the ids removed.
    public mutating func prune(keeping limit: Int) -> [Int] {
        let removed = Self.pruning(items, keeping: limit)
        guard !removed.isEmpty else { return [] }
        let gone = Set(removed)
        items.removeAll { gone.contains($0.id) }
        return removed
    }

    /// Matching items, best first in fuzzy mode, else in history order.
    public func search(_ query: String, mode: SearchMode) -> [ClipItem] {
        SearchQuery(query, mode: mode).filter(items, text: \.searchText)
    }

    private static func newestFirst(_ a: ClipItem, _ b: ClipItem) -> Bool {
        a.lastCopied != b.lastCopied ? a.lastCopied > b.lastCopied : a.id > b.id
    }

    private mutating func sort() {
        items.sort { a, b in a.pinned != b.pinned ? a.pinned : Self.newestFirst(a, b) }
    }
}

/// Which of mac-utils' items `clip import-mac-utils` brings over: everything whose contents
/// aren't in the history already (by hash), each once.
public struct ClipImportPlan: Equatable, Sendable {
    /// Indices into the source items, in source order.
    public var toImport: [Int]
    /// Items already in the history, or repeated in the source.
    public var duplicates: Int

    public init(sourceHashes: [String], existing: Set<String>) {
        var seen = existing
        toImport = []
        duplicates = 0
        for (i, h) in sourceHashes.enumerated() {
            if seen.insert(h).inserted { toImport.append(i) } else { duplicates += 1 }
        }
    }
}

/// `clip list`'s output, as mac-utils prints it.
public enum ClipListing {
    /// `ID<tab>📌<tab>title`, one item per line.
    public static func text(_ items: [ClipItem]) -> String {
        items.map { "\($0.id)\t\($0.pinned ? "📌" : "")\t\($0.title)" }.joined(separator: "\n")
    }

    /// An array of objects with `id`, `kind`, `title`, `pinned`, `copies`, `lastCopied`
    /// (ISO 8601) and, when known, `app` and `text`.
    public static func json(_ items: [ClipItem]) -> String {
        let iso = ISO8601DateFormatter()
        let rows: [[String: Any]] = items.map { i in
            var row: [String: Any] = ["id": i.id, "kind": i.kind.rawValue, "title": i.title, "pinned": i.pinned,
                                      "copies": i.copies, "lastCopied": iso.string(from: i.lastCopied)]
            if let app = i.app { row["app"] = app }
            if let t = i.text { row["text"] = t }
            return row
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) else {
            return "[]"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
