import Foundation
import TeaKit
import TeaUtilsCore

/// Reads mac-utils' clipboard history for `clip import-mac-utils`, opt-in and never automatic.
///
/// **mac-utils' database is never opened.** It's in WAL mode, and even a read-only connection
/// writes the `-shm` file and takes locks. So the database and its `-wal` and `-shm` files are
/// copied (read, nothing more) into a fresh owner-only temporary directory, and the copy is
/// opened; SQLite folds the copied log into the copy, and the directory is deleted afterwards.
/// The module refuses to import while mac-utils runs, so the three files are a consistent set.
enum MacUtilsImport {
    /// mac-utils' default location. Deliberately not `$XDG_DATA_HOME`-based: the dev app sets
    /// that to the checkout's `.cache/`, and mac-utils itself runs without it.
    static var defaultURL: URL {
        Paths.home.appending(path: ".local/share/mac-utils/clipboard/history.sqlite")
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Every item in the database at `url`, oldest first, with its contents, and how many
    /// items had no contents (and so can't be brought over; mac-utils never leaves one).
    static func read(_ url: URL) throws -> (items: [(item: ClipItem, contents: ClipContents)], withoutContents: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw Failure(description: "no database at \(url.path)") }
        let tmp = fm.temporaryDirectory.appending(path: "teacup-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try Paths.ensurePrivateDir(tmp)
        defer { try? fm.removeItem(at: tmp) }

        let copy = tmp.appending(path: "history.sqlite")
        for suffix in ["", "-wal", "-shm"] {
            let from = URL(fileURLWithPath: url.path + suffix)
            guard suffix.isEmpty || fm.fileExists(atPath: from.path) else { continue }
            let to = URL(fileURLWithPath: copy.path + suffix)
            try fm.copyItem(at: from, to: to)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
        }

        let db: SQLiteDB
        do {
            // Read-write on the copy, so SQLite can fold the copied -wal in and rebuild -shm.
            db = try SQLiteDB(path: copy.path, flags: SQLiteDB.openReadWrite)
        } catch {
            throw Failure(description: "can't open a copy of \(url.path): \(error)")
        }
        let tables = try db.scalar("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name IN ('items', 'contents')")
        guard tables == 2 else { throw Failure(description: "\(url.path) isn't a mac-utils clipboard history (no items and contents tables)") }

        var items: [ClipItem] = []
        try db.run("SELECT \(ClipStore.itemColumns) FROM items ORDER BY first_copied, id") { r in items.append(ClipStore.item(r)) }
        var contents: [Int: [Int: [ClipRep]]] = [:]
        try db.run("SELECT item_id, pb_index, type, data FROM contents ORDER BY item_id, pb_index, rep_index") { r in
            contents[Int(r.int(0)), default: [:]][Int(r.int(1)), default: []].append(ClipRep(type: r.text(2) ?? "", data: r.blob(3)))
        }
        let found: [(item: ClipItem, contents: ClipContents)] = items.compactMap { item in
            guard let rows = contents[item.id], !rows.isEmpty else { return nil }
            return (item, rows.sorted { $0.key < $1.key }.map(\.value))
        }
        return (found, items.count - found.count)
    }
}
