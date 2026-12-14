import CryptoKit
import Foundation
import TeaKit
import TeaUtilsCore

/// The clipboard history's database: mac-utils' schema and settings (WAL, `secure_delete`,
/// owner-only files), at `$XDG_DATA_HOME/teacup/clipboard/history.sqlite`. Every change is
/// written straight through; nothing is rewritten wholesale. No pasteboard here, so the tests
/// can use it.
final class ClipStore {
    /// nil for the in-memory fallback.
    let url: URL?
    private let db: SQLiteDB

    /// mac-utils' schema, unchanged, so its rows map across one to one. `user_version` 1, as
    /// in mac-utils.
    static let schema = """
        CREATE TABLE IF NOT EXISTS items (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            kind         TEXT    NOT NULL,
            title        TEXT    NOT NULL,
            text         TEXT,
            hash         TEXT    NOT NULL UNIQUE,
            first_copied REAL    NOT NULL,
            last_copied  REAL    NOT NULL,
            copies       INTEGER NOT NULL DEFAULT 1,
            pinned       INTEGER NOT NULL DEFAULT 0,
            app          TEXT,
            app_name     TEXT
        );
        CREATE TABLE IF NOT EXISTS contents (
            item_id   INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
            pb_index  INTEGER NOT NULL,
            rep_index INTEGER NOT NULL,
            type      TEXT    NOT NULL,
            data      BLOB    NOT NULL,
            PRIMARY KEY (item_id, pb_index, rep_index)
        ) WITHOUT ROWID;
        """
    static let version = 1

    /// Opens (creating) the database at `url`: its directory and the one above owner-only
    /// (0700), the file owner-only (0600) before SQLite first writes it; SQLite gives `-wal`
    /// and `-shm` the same mode.
    init(url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try Paths.ensurePrivateDir(dir.deletingLastPathComponent())
        try Paths.ensurePrivateDir(dir)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        db = try SQLiteDB(path: url.path)
        self.url = url
        try db.exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            PRAGMA secure_delete = ON;
            """)
        try db.exec(Self.schema)
        try db.exec("PRAGMA user_version = \(Self.version)")
    }

    /// History that lasts until the app quits, for when the file can't be opened.
    init(inMemory: ()) throws {
        db = try SQLiteDB(path: ":memory:")
        url = nil
        try db.exec("PRAGMA foreign_keys = ON;" + Self.schema)
    }

    /// Bytes on disk: the database at `url` and its write-ahead log. Doesn't open it.
    static func fileSize(at url: URL) -> Int64 {
        [url.path, url.path + "-wal"].reduce(0) { sum, p in
            let size = (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber
            return sum + (size?.int64Value ?? 0)
        }
    }

    // MARK: Items

    func loadItems() throws -> [ClipItem] {
        var loaded: [ClipItem] = []
        try db.run("SELECT \(Self.itemColumns) FROM items") { r in loaded.append(Self.item(r)) }
        return loaded
    }

    /// What `item(_:)` reads, in order.
    static let itemColumns = "id, kind, title, text, hash, first_copied, last_copied, copies, pinned, app, app_name"

    static func item(_ r: SQLiteDB.Row) -> ClipItem {
        ClipItem(id: Int(r.int(0)), kind: ClipItem.Kind(rawValue: r.text(1) ?? "") ?? .other, title: r.text(2) ?? "",
                 text: r.text(3), hash: r.text(4) ?? "",
                 firstCopied: Date(timeIntervalSince1970: r.double(5)), lastCopied: Date(timeIntervalSince1970: r.double(6)),
                 copies: Int(r.int(7)), pinned: r.int(8) != 0, app: r.text(9), appName: r.text(10))
    }

    /// Stores a new item and its contents in one transaction; returns its id.
    func insert(_ item: ClipItem, contents: ClipContents) throws -> Int {
        try db.transaction { try insertRows(item, contents: contents) }
    }

    private func insertRows(_ item: ClipItem, contents: ClipContents) throws -> Int {
        let rowid = try db.run("""
            INSERT INTO items (kind, title, text, hash, first_copied, last_copied, copies, pinned, app, app_name)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(item.kind.rawValue), .text(item.title), .optText(item.text), .text(item.hash),
                  .date(item.firstCopied), .date(item.lastCopied), .int(Int64(item.copies)), .bool(item.pinned),
                  .optText(item.app), .optText(item.appName)])
        for (i, reps) in contents.enumerated() {
            for (j, rep) in reps.enumerated() {
                try db.run("INSERT INTO contents (item_id, pb_index, rep_index, type, data) VALUES (?, ?, ?, ?, ?)",
                           [.int(rowid), .int(Int64(i)), .int(Int64(j)), .text(rep.type), .blob(rep.data)])
            }
        }
        return Int(rowid)
    }

    /// Copied again.
    func touch(_ item: ClipItem) throws {
        try db.run("UPDATE items SET last_copied = ?, copies = ? WHERE id = ?",
                   [.date(item.lastCopied), .int(Int64(item.copies)), .int(Int64(item.id))])
    }

    func setPinned(_ id: Int, _ pinned: Bool) throws {
        try db.run("UPDATE items SET pinned = ? WHERE id = ?", [.bool(pinned), .int(Int64(id))])
    }

    /// Deletes items; their contents go with them (`ON DELETE CASCADE`), overwritten on disk
    /// (`secure_delete`).
    func delete(_ ids: [Int]) throws {
        guard !ids.isEmpty else { return }
        try db.run("DELETE FROM items WHERE id IN (\(ids.map(String.init).joined(separator: ",")))")
    }

    // MARK: Contents

    func contents(_ id: Int) throws -> ClipContents {
        var rows: [Int: [ClipRep]] = [:]
        try db.run("SELECT pb_index, type, data FROM contents WHERE item_id = ? ORDER BY pb_index, rep_index", [.int(Int64(id))]) { r in
            rows[Int(r.int(0)), default: []].append(ClipRep(type: r.text(1) ?? "", data: r.blob(2)))
        }
        return rows.sorted { $0.key < $1.key }.map(\.value)
    }

    /// The first representation of any of `types`, e.g. the plain text or the image.
    func firstData(_ id: Int, types: [String]) throws -> Data? {
        guard !types.isEmpty else { return nil }
        var data: Data?
        let marks = Array(repeating: "?", count: types.count).joined(separator: ", ")
        try db.run("SELECT data FROM contents WHERE item_id = ? AND type IN (\(marks)) ORDER BY pb_index, rep_index LIMIT 1",
                   [.int(Int64(id))] + types.map { .text($0) }) { r in data = r.blob(0) }
        return data
    }

    // MARK: Import

    struct ImportReport: Equatable {
        /// Items in the source, with or without contents.
        var found = 0
        var imported = 0
        var pinned = 0
        /// Already in the history (same contents), so left out.
        var duplicates = 0
        var withoutContents = 0
        /// Imported items over `history_size` that were pruned straight away, the oldest first.
        var pruned = 0
    }

    /// Adds items from elsewhere (mac-utils' history) whose contents aren't in `list` yet, all
    /// in one transaction, each with a new id, keeping their dates, copies and pins. Then
    /// prunes to `historySize` unpinned items, as after any new copy.
    func importItems(_ source: [(item: ClipItem, contents: ClipContents)], withoutContents: Int,
                     into list: inout ClipHistoryList, historySize: Int) throws -> ImportReport {
        let plan = ClipImportPlan(sourceHashes: source.map(\.item.hash), existing: Set(list.items.map(\.hash)))
        let batch = plan.toImport.map { source[$0] }
        let ids = try db.transaction { try batch.map { try insertRows($0.item, contents: $0.contents) } }
        for (entry, id) in zip(batch, ids) {
            var item = entry.item
            item.id = id
            list.add(item)
        }
        let removed = list.prune(keeping: historySize)
        try delete(removed)
        let gone = Set(removed)
        return ImportReport(found: source.count + withoutContents, imported: ids.count,
                            pinned: batch.count { $0.item.pinned }, duplicates: plan.duplicates,
                            withoutContents: withoutContents, pruned: ids.count { gone.contains($0) })
    }

    // MARK: Hash

    /// SHA-256 over each item's representations (sorted by type, each as type, length and
    /// bytes) with a 0xFF after each item. Byte for byte mac-utils' hash, so a copy that's
    /// already in an imported history is a bump, not a second item.
    static func hash(_ contents: ClipContents) -> String {
        var h = SHA256()
        for reps in contents {
            for rep in reps.sorted(by: { $0.type < $1.type }) {
                h.update(data: Data(rep.type.utf8))
                withUnsafeBytes(of: UInt64(rep.data.count).littleEndian) { h.update(bufferPointer: $0) }
                h.update(data: rep.data)
            }
            h.update(data: Data([0xFF]))
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
