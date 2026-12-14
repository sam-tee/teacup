import Foundation
@testable import TeaUtils
import TeaUtilsCore
import Testing

/// A fresh owner-only directory under the temporary directory, removed by the caller.
func scratchDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "teacup-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite struct SQLiteTests {
    /// Touches every function SQLiteDB looks up, so a wrongly declared one shows up here.
    @Test func roundTripsEveryType() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try SQLiteDB(path: dir.appending(path: "t.sqlite").path)
        try db.exec("PRAGMA journal_mode = WAL; CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT);")
        let blob = Data([0, 1, 2, 255])
        let id = try db.run("INSERT INTO t VALUES (?, ?, ?, ?, ?)",
                            [.int(-42), .real(1.5), .text("héllo ☕"), .blob(blob), .null])
        #expect(id == 1)
        try db.run("INSERT INTO t VALUES (?, ?, ?, ?, ?)", [.int(Int64.max), .real(0), .text(""), .blob(Data()), .text("x")])
        var rows: [(Int64, Double, String?, Data, String?)] = []
        try db.run("SELECT i, r, s, b, n FROM t ORDER BY rowid") { r in
            rows.append((r.int(0), r.double(1), r.text(2), r.blob(3), r.text(4)))
        }
        #expect(rows.count == 2)
        #expect(rows[0].0 == -42 && rows[0].1 == 1.5 && rows[0].2 == "héllo ☕" && rows[0].3 == blob && rows[0].4 == nil)
        #expect(rows[1].0 == Int64.max && rows[1].2 == "" && rows[1].3.isEmpty && rows[1].4 == "x")
        #expect(try db.scalar("SELECT count(*) FROM t") == 2)
        #expect(SQLiteDB.version.hasPrefix("3."))
    }

    @Test func errorsAndRollback() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try SQLiteDB(path: dir.appending(path: "t.sqlite").path)
        try db.exec("CREATE TABLE t (i INTEGER UNIQUE)")
        #expect(throws: SQLiteDB.Error.self) { try db.exec("NOT SQL") }
        #expect(throws: SQLiteDB.Error.self) { try db.run("SELECT nope FROM t") }
        #expect(throws: SQLiteDB.Error.self) {
            try db.transaction {
                try db.run("INSERT INTO t VALUES (1)")
                try db.run("INSERT INTO t VALUES (1)")
            }
        }
        #expect(try db.scalar("SELECT count(*) FROM t") == 0)
        #expect(throws: SQLiteDB.Error.self) { try SQLiteDB(path: dir.appending(path: "missing/x.sqlite").path) }
    }
}

private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

private func text(_ s: String) -> ClipContents { [[ClipRep(type: ClipType.string, data: Data(s.utf8))]] }

private func newItem(_ contents: ClipContents, title: String, at offset: TimeInterval = 0, pinned: Bool = false) -> ClipItem {
    ClipItem(id: 0, kind: .text, title: title, text: title, hash: ClipStore.hash(contents),
             firstCopied: t0.addingTimeInterval(offset), lastCopied: t0.addingTimeInterval(offset), pinned: pinned,
             app: "com.example", appName: "Example")
}

private func posixMode(_ url: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
}

/// Each file's bytes, by name, for "nothing changed" checks.
private func snapshot(_ dir: URL) throws -> [String: Data] {
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: dir.appending(path: $0))) })
}

private func importing(_ store: ClipStore, _ source: [(item: ClipItem, contents: ClipContents)], into list: ClipHistoryList,
                       keeping n: Int) throws -> (ClipStore.ImportReport, ClipHistoryList) {
    var l = list
    let report = try store.importItems(source, withoutContents: 0, into: &l, historySize: n)
    return (report, l)
}

@Suite struct ClipStoreTests {
    /// mac-utils' algorithm, byte for byte (checked against every hash in a real mac-utils
    /// history, and against this vector computed independently).
    @Test func hashIsMacUtils() {
        let contents: ClipContents = [
            [ClipRep(type: ClipType.string, data: Data("hello".utf8)), ClipRep(type: ClipType.html, data: Data("<b>hello</b>".utf8))],
            [ClipRep(type: ClipType.png, data: Data([0, 1, 2]))],
        ]
        #expect(ClipStore.hash(contents) == "365de47a6dd8309114c3c73c8665bdef761793bd99fcc8a3cb2026cf2ede4d84")
        // Representation order within an item doesn't matter; item order does.
        #expect(ClipStore.hash([contents[0].reversed(), contents[1]]) == ClipStore.hash(contents))
        #expect(ClipStore.hash([contents[1], contents[0]]) != ClipStore.hash(contents))
    }

    @Test func createsOwnerOnlyFiles() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "teacup/clipboard/history.sqlite")
        let store = try ClipStore(url: url)
        _ = try store.insert(newItem(text("a"), title: "a"), contents: text("a"))
        #expect(try posixMode(url) == 0o600)
        #expect(try posixMode(url.deletingLastPathComponent()) == 0o700)
        #expect(try posixMode(url.deletingLastPathComponent().deletingLastPathComponent()) == 0o700)
        #expect(ClipStore.fileSize(at: url) > 0)
    }

    @Test func roundTripsItemsAndContents() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "clipboard/history.sqlite")
        let files: ClipContents = [[ClipRep(type: ClipType.fileURL, data: Data("file:///a".utf8))],
                                   [ClipRep(type: ClipType.fileURL, data: Data("file:///b".utf8)),
                                    ClipRep(type: ClipType.string, data: Data("b".utf8))]]
        let id: Int
        do {
            let store = try ClipStore(url: url)
            id = try store.insert(newItem(files, title: "2 files", at: 5, pinned: true), contents: files)
            let other = try store.insert(newItem(text("x"), title: "x"), contents: text("x"))
            var touched = try #require(try store.loadItems().first { $0.id == other })
            touched.copies = 3
            touched.lastCopied = t0.addingTimeInterval(99)
            try store.touch(touched)
            try store.setPinned(id, false)
        }
        // A new connection sees everything (written through, no wholesale rewrite).
        let store = try ClipStore(url: url)
        let items = try store.loadItems()
        #expect(items.count == 2)
        let first = try #require(items.first { $0.id == id })
        #expect(first.title == "2 files" && !first.pinned && first.app == "com.example" && first.appName == "Example")
        #expect(first.firstCopied == t0.addingTimeInterval(5))
        #expect(items.first { $0.id != id }?.copies == 3)
        #expect(try store.contents(id) == files)
        #expect(try store.firstData(id, types: [ClipType.string]) == Data("b".utf8))
        #expect(try store.firstData(id, types: [ClipType.png]) == nil)
        try store.delete([id])
        #expect(try store.loadItems().count == 1)
        #expect(try store.contents(id).isEmpty) // gone with the item
    }

    /// Closing (as when mac-utils starts and the history stops) folds the log into the main
    /// file. macOS's SQLite keeps the `-wal` and `-shm` files (persistent WAL), but the log is
    /// emptied: everything is in the main file.
    @Test func closingCheckpointsIntoTheMainFile() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "clipboard/history.sqlite")
        let wal = url.path + "-wal"
        do {
            let store = try ClipStore(url: url)
            _ = try store.insert(newItem(text("a"), title: "a"), contents: text("a"))
            #expect(try #require(FileManager.default.attributesOfItem(atPath: wal)[.size] as? Int) > 0)
        }
        let walSize = (try? FileManager.default.attributesOfItem(atPath: wal)[.size] as? Int) ?? 0
        #expect(walSize == 0)
        let copy = dir.appending(path: "copy.sqlite")
        try FileManager.default.copyItem(at: url, to: copy)
        let db = try SQLiteDB(path: copy.path)
        #expect(try db.scalar("SELECT count(*) FROM items") == 1)
    }

    @Test func sameContentsTwiceIsRefused() throws {
        let store = try ClipStore(inMemory: ())
        _ = try store.insert(newItem(text("a"), title: "a"), contents: text("a"))
        #expect(throws: SQLiteDB.Error.self) { try store.insert(newItem(text("a"), title: "a"), contents: text("a")) }
        #expect(try store.loadItems().count == 1)
    }
}

/// A database as mac-utils leaves it: its schema, WAL mode, and a connection still open, so
/// the `-wal` and `-shm` files exist and hold rows not yet in the main file.
private final class FakeMacUtils {
    let dir: URL
    let url: URL
    let db: SQLiteDB

    init() throws {
        dir = try scratchDirectory()
        url = dir.appending(path: "history.sqlite")
        db = try SQLiteDB(path: url.path)
        try db.exec("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; PRAGMA foreign_keys = ON;")
        try db.exec(ClipStore.schema)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    /// Inserts with mac-utils' own ids.
    func add(_ id: Int, _ contents: ClipContents, title: String, at offset: TimeInterval, pinned: Bool = false, kind: String = "text") throws {
        try db.run("INSERT INTO items VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   [.int(Int64(id)), .text(kind), .text(title), .text(title), .text(ClipStore.hash(contents)),
                    .real(t0.timeIntervalSince1970 + offset), .real(t0.timeIntervalSince1970 + offset + 1),
                    .int(2), .bool(pinned), .text("com.example"), .text("Example")])
        for (i, reps) in contents.enumerated() {
            for (j, r) in reps.enumerated() {
                try db.run("INSERT INTO contents VALUES (?, ?, ?, ?, ?)",
                           [.int(Int64(id)), .int(Int64(i)), .int(Int64(j)), .text(r.type), .blob(r.data)])
            }
        }
    }
}

@Suite struct MacUtilsImportTests {
    @Test func readsACopyAndLeavesTheOriginalAlone() throws {
        let mu = try FakeMacUtils()
        try mu.add(10, text("old"), title: "old", at: 0)
        try mu.add(11, [[ClipRep(type: ClipType.png, data: Data([1, 2, 3]))]], title: "Image 1×1", at: 10, pinned: true, kind: "image")
        try mu.add(12, text("new"), title: "new", at: 20)
        try mu.db.run("INSERT INTO items (id, kind, title, hash, first_copied, last_copied) VALUES (13, 'text', 'empty', 'e', 0, 0)")
        #expect(FileManager.default.fileExists(atPath: mu.url.path + "-wal"))
        #expect(FileManager.default.fileExists(atPath: mu.url.path + "-shm"))
        let before = try snapshot(mu.dir)

        let read = try MacUtilsImport.read(mu.url)

        #expect(try snapshot(mu.dir) == before) // same files, same bytes
        #expect(read.withoutContents == 1)
        #expect(read.items.map(\.item.title) == ["old", "Image 1×1", "new"]) // oldest first, from the WAL too
        let image = read.items[1]
        #expect(image.item.kind == .image && image.item.pinned && image.item.copies == 2)
        #expect(image.contents == [[ClipRep(type: ClipType.png, data: Data([1, 2, 3]))]])
        #expect(image.item.lastCopied == t0.addingTimeInterval(11))
    }

    @Test func refusesWhatIsntAHistory() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: MacUtilsImport.Failure.self) { try MacUtilsImport.read(dir.appending(path: "none.sqlite")) }
        let other = dir.appending(path: "other.sqlite")
        try SQLiteDB(path: other.path).exec("CREATE TABLE t (x)")
        #expect(throws: MacUtilsImport.Failure.self) { try MacUtilsImport.read(other) }
    }

    @Test func importsSkipsDuplicatesAndPrunes() throws {
        let mu = try FakeMacUtils()
        try mu.add(1, text("a"), title: "a", at: 0)
        try mu.add(2, text("b"), title: "b", at: 10, pinned: true)
        try mu.add(3, text("c"), title: "c", at: 20)
        try mu.add(4, text("d"), title: "d", at: 30)
        let source = try MacUtilsImport.read(mu.url).items

        let store = try ClipStore(inMemory: ())
        var here = newItem(text("c"), title: "c, already here", at: 100)
        here.id = try store.insert(here, contents: text("c"))
        let list = ClipHistoryList(try store.loadItems())

        // history_size 2: "c" (here, newest) and "d" stay; "a" is pruned; pinned "b" stays.
        let (report, after) = try importing(store, source, into: list, keeping: 2)
        #expect(report == ClipStore.ImportReport(found: 4, imported: 3, pinned: 1, duplicates: 1, withoutContents: 0, pruned: 1))
        #expect(after.items.map(\.title) == ["b", "c, already here", "d"])
        let stored = try store.loadItems()
        #expect(Set(stored.map(\.title)) == ["b", "c, already here", "d"])
        let d = try #require(stored.first { $0.title == "d" })
        #expect(try store.contents(d.id) == text("d"))
        #expect(d.copies == 2 && d.firstCopied == t0.addingTimeInterval(30))

        // Again: only the pruned "a" is new, and it's pruned again.
        let (twice, again) = try importing(store, source, into: after, keeping: 2)
        #expect(twice.imported == 1 && twice.duplicates == 3 && twice.pruned == 1)
        #expect(again == after)
    }
}
