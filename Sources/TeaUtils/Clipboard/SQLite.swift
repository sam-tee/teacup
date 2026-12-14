import Foundation

/// Minimal SQLite wrapper, copied from mac-utils: prepared statements with positional binds,
/// row callbacks and transactions. One connection per instance, used from one thread.
///
/// **The system SQLite, loaded at run time.** `import SQLite3` can't compile here: the nix
/// SDK (`apple-sdk_27`) ships `SQLite3.modulemap` but neither `sqlite3.h` nor a
/// `libsqlite3.tbd` to link against. mac-utils linked nixpkgs' SQLite statically instead;
/// teacup takes the one macOS ships, `/usr/lib/libsqlite3.dylib`, through `dlopen`, so there's
/// no new dependency. The functions below are declared by hand from `sqlite3.h`; the C ABI
/// is stable, and `ClipStoreTests` calls every one of them. None is variadic (those can't be
/// called through a fixed-arity pointer on arm64): settings go through PRAGMAs.
final class SQLiteDB {
    enum Value {
        case int(Int64)
        case real(Double)
        case text(String)
        case blob(Data)
        case null
    }

    struct Error: Swift.Error, CustomStringConvertible {
        let code: Int32
        let message: String
        var description: String { "sqlite error \(code): \(message)" }
    }

    struct Row {
        fileprivate let stmt: OpaquePointer
        fileprivate let api: SQLiteAPI
        func int(_ i: Int32) -> Int64 { api.column_int64(stmt, i) }
        func double(_ i: Int32) -> Double { api.column_double(stmt, i) }
        func text(_ i: Int32) -> String? {
            guard let p = api.column_text(stmt, i) else { return nil }
            return String(cString: p)
        }
        func blob(_ i: Int32) -> Data {
            // column_bytes after column_blob, as sqlite3.h advises.
            let p = api.column_blob(stmt, i)
            let n = api.column_bytes(stmt, i)
            guard n > 0, let p else { return Data() }
            return Data(bytes: p, count: Int(n))
        }
    }

    /// `sqlite3_open_v2` flags, from sqlite3.h.
    static let openReadOnly: Int32 = 0x1
    static let openReadWrite: Int32 = 0x2
    static let openCreate: Int32 = 0x4
    static let openNoMutex: Int32 = 0x8000

    private var handle: OpaquePointer?
    private let api: SQLiteAPI

    init(path: String, flags: Int32 = SQLiteDB.openReadWrite | SQLiteDB.openCreate) throws {
        api = try SQLiteAPI.load()
        let rc = api.open_v2(path, &handle, flags | Self.openNoMutex, nil)
        guard rc == SQLiteAPI.ok else {
            let e = Error(code: rc, message: handle.map { String(cString: api.errmsg($0)) } ?? "cannot open")
            _ = api.close_v2(handle)
            handle = nil
            throw e
        }
        _ = api.busy_timeout(handle, 2000)
    }

    deinit { _ = api.close_v2(handle) }

    /// The library's version, e.g. `3.54.0`, or why it couldn't be loaded.
    static var version: String {
        switch Result(catching: { try SQLiteAPI.load() }) {
        case .success(let api): return String(cString: api.libversion())
        case .failure(let e): return "unavailable (\(e))"
        }
    }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = api.exec(handle, sql, nil, nil, &err)
        guard rc == SQLiteAPI.ok else {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            api.free(err)
            throw Error(code: rc, message: msg)
        }
    }

    /// Runs one statement, calling `each` per result row. Returns the last inserted rowid.
    @discardableResult
    func run(_ sql: String, _ args: [Value] = [], each: (Row) throws -> Void = { _ in }) throws -> Int64 {
        var stmt: OpaquePointer?
        guard api.prepare_v2(handle, sql, -1, &stmt, nil) == SQLiteAPI.ok, let stmt else { throw lastError() }
        defer { _ = api.finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32 = switch arg {
            case .int(let v): api.bind_int64(stmt, idx, v)
            case .real(let v): api.bind_double(stmt, idx, v)
            case .text(let v): api.bind_text(stmt, idx, v, -1, SQLiteAPI.transient)
            case .blob(let v):
                v.isEmpty ? api.bind_zeroblob(stmt, idx, 0)
                    : v.withUnsafeBytes { api.bind_blob(stmt, idx, $0.baseAddress, Int32($0.count), SQLiteAPI.transient) }
            case .null: api.bind_null(stmt, idx)
            }
            guard rc == SQLiteAPI.ok else { throw lastError() }
        }
        while true {
            let rc = api.step(stmt)
            if rc == SQLiteAPI.row { try each(Row(stmt: stmt, api: api)) }
            else if rc == SQLiteAPI.done { break }
            else { throw lastError() }
        }
        return api.last_insert_rowid(handle)
    }

    /// The first column of the first row, as an integer (0 if there's no row).
    func scalar(_ sql: String, _ args: [Value] = []) throws -> Int64 {
        var v: Int64 = 0
        var seen = false
        try run(sql, args) { r in
            if !seen { v = r.int(0) }
            seen = true
        }
        return v
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func lastError() -> Error {
        Error(code: api.errcode(handle), message: String(cString: api.errmsg(handle)))
    }
}

extension SQLiteDB.Value {
    static func optText(_ s: String?) -> Self { s.map { .text($0) } ?? .null }
    static func date(_ d: Date) -> Self { .real(d.timeIntervalSince1970) }
    static func bool(_ b: Bool) -> Self { .int(b ? 1 : 0) }
}

/// The SQLite functions SQLiteDB uses, looked up once in the system library. Every symbol is
/// checked before any is used: a missing one makes `load()` throw, and the clipboard runs
/// without history rather than crashing.
struct SQLiteAPI {
    // Result codes and the SQLITE_TRANSIENT destructor, from sqlite3.h.
    static let ok: Int32 = 0
    static let row: Int32 = 100
    static let done: Int32 = 101
    /// `SQLITE_TRANSIENT`, `((sqlite3_destructor_type)-1)`: SQLite copies the bound value
    /// before the call returns. Declared as an integer so no function pointer is forged.
    static let transient: Int = -1

    typealias DB = OpaquePointer
    typealias Stmt = OpaquePointer

    let open_v2: @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<DB?>, Int32, UnsafePointer<CChar>?) -> Int32
    let close_v2: @convention(c) (DB?) -> Int32
    let errmsg: @convention(c) (DB?) -> UnsafePointer<CChar>
    let errcode: @convention(c) (DB?) -> Int32
    let busy_timeout: @convention(c) (DB?, Int32) -> Int32
    /// The callback and its argument are always nil here.
    let exec: @convention(c) (DB?, UnsafePointer<CChar>, UnsafeRawPointer?, UnsafeMutableRawPointer?,
                              UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
    let free: @convention(c) (UnsafeMutableRawPointer?) -> Void
    let prepare_v2: @convention(c) (DB?, UnsafePointer<CChar>, Int32, UnsafeMutablePointer<Stmt?>,
                                    UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32
    let finalize: @convention(c) (Stmt?) -> Int32
    let bind_int64: @convention(c) (Stmt, Int32, Int64) -> Int32
    let bind_double: @convention(c) (Stmt, Int32, Double) -> Int32
    let bind_text: @convention(c) (Stmt, Int32, UnsafePointer<CChar>, Int32, Int) -> Int32
    let bind_blob: @convention(c) (Stmt, Int32, UnsafeRawPointer?, Int32, Int) -> Int32
    let bind_zeroblob: @convention(c) (Stmt, Int32, Int32) -> Int32
    let bind_null: @convention(c) (Stmt, Int32) -> Int32
    let step: @convention(c) (Stmt) -> Int32
    let column_int64: @convention(c) (Stmt, Int32) -> Int64
    let column_double: @convention(c) (Stmt, Int32) -> Double
    let column_text: @convention(c) (Stmt, Int32) -> UnsafePointer<CChar>?
    let column_blob: @convention(c) (Stmt, Int32) -> UnsafeRawPointer?
    let column_bytes: @convention(c) (Stmt, Int32) -> Int32
    let last_insert_rowid: @convention(c) (DB?) -> Int64
    let libversion: @convention(c) () -> UnsafePointer<CChar>

    struct LoadError: Swift.Error, CustomStringConvertible {
        let description: String
    }

    static let path = "/usr/lib/libsqlite3.dylib"

    private static let loaded: Result<SQLiteAPI, LoadError> = Result(catching: {
        guard let lib = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            throw LoadError(description: "dlopen \(path): \(dlerror().map { String(cString: $0) } ?? "failed")")
        }
        // Each function's type comes from the field it's assigned to.
        func sym<T>(_ name: String) throws -> T {
            guard let p = dlsym(lib, name) else { throw LoadError(description: "\(path) lacks \(name)") }
            return unsafeBitCast(p, to: T.self)
        }
        return try SQLiteAPI(
            open_v2: sym("sqlite3_open_v2"), close_v2: sym("sqlite3_close_v2"), errmsg: sym("sqlite3_errmsg"),
            errcode: sym("sqlite3_errcode"), busy_timeout: sym("sqlite3_busy_timeout"), exec: sym("sqlite3_exec"),
            free: sym("sqlite3_free"), prepare_v2: sym("sqlite3_prepare_v2"), finalize: sym("sqlite3_finalize"),
            bind_int64: sym("sqlite3_bind_int64"), bind_double: sym("sqlite3_bind_double"),
            bind_text: sym("sqlite3_bind_text"), bind_blob: sym("sqlite3_bind_blob"),
            bind_zeroblob: sym("sqlite3_bind_zeroblob"), bind_null: sym("sqlite3_bind_null"), step: sym("sqlite3_step"),
            column_int64: sym("sqlite3_column_int64"), column_double: sym("sqlite3_column_double"),
            column_text: sym("sqlite3_column_text"), column_blob: sym("sqlite3_column_blob"),
            column_bytes: sym("sqlite3_column_bytes"), last_insert_rowid: sym("sqlite3_last_insert_rowid"),
            libversion: sym("sqlite3_libversion")
        )
    }).mapError { $0 as? LoadError ?? LoadError(description: "\($0)") }

    static func load() throws -> SQLiteAPI { try loaded.get() }
}
