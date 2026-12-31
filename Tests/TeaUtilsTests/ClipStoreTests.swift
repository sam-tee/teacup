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

@Suite struct ClipStoreTests {
    /// The stored hashes depend on it, so it must never change: pinned to a vector computed
    /// independently.
    @Test func hashIsStable() {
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

    /// Closing (as when the history is switched off) folds the log into the main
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

    @Test func deletedContentsAreGoneFromEveryFile() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "clipboard/history.sqlite")
        let store = try ClipStore(url: url)
        let secret = "correct horse battery staple"
        func isOnDisk() throws -> Bool {
            try [url.path, url.path + "-wal"].contains { path in
                try Data(contentsOf: URL(fileURLWithPath: path)).range(of: Data(secret.utf8)) != nil
            }
        }
        _ = try store.insert(newItem(text("kept"), title: "kept"), contents: text("kept"))
        let id = try store.insert(newItem(text(secret), title: secret), contents: text(secret))
        #expect(try isOnDisk())
        try store.delete([id])
        #expect(try !isOnDisk())
        #expect(try store.loadItems().map(\.title) == ["kept"])
    }

    @Test func textOfEveryItemInOrder() throws {
        let store = try ClipStore(inMemory: ())
        let several: ClipContents = [text("one")[0], [ClipRep(type: ClipType.png, data: Data([1]))], text("two")[0]]
        let id = try store.insert(newItem(several, title: "one"), contents: several)
        #expect(try store.text(id) == "one\ntwo")
        let image: ClipContents = [[ClipRep(type: ClipType.png, data: Data([1]))]]
        #expect(try store.text(store.insert(newItem(image, title: "Image"), contents: image)) == nil)
    }

    @Test func sameContentsTwiceIsRefused() throws {
        let store = try ClipStore(inMemory: ())
        _ = try store.insert(newItem(text("a"), title: "a"), contents: text("a"))
        #expect(throws: SQLiteDB.Error.self) { try store.insert(newItem(text("a"), title: "a"), contents: text("a")) }
        #expect(try store.loadItems().count == 1)
    }
}
