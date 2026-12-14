import Foundation
import IOKit
import IOKit.hidsystem
import TeaUtilsCore

/// Caps Lock → F18 in each keyboard's HID `UserKeyMapping`, the same entry mac-utils makes.
/// Other mappings on the keyboard are kept, and a mapping of Caps Lock that ours replaces
/// (nix-darwin's `remapCapsLockToEscape`) is put back when ours comes off (`KeyMappingPlan`).
///
/// The lists are read through IOKit, but written by `/usr/bin/hidutil property --set`: from
/// macOS 27 an app can't set the property itself (`IOHIDServiceClientSetProperty` needs a
/// private entitlement that hidutil has, and without it does nothing but log). Each keyboard
/// is picked out for hidutil by its vendor, product, location, transport and primary usage
/// (`HIDUtil.Match`). A write is never taken on trust: the lists are read again after it, and
/// only the keyboards that carry the entry then count.
///
/// Every write goes through here, and only `CapsLockController` calls it, only while the
/// utilities may run (never while mac-utils does: its entry is identical, so the property
/// can't say whose it is).
enum CapsLockMapping {
    static let entry = UserKeyMapping.capsLockToF18
    private static let key = "UserKeyMapping" as CFString
    private static let srcKey = "HIDKeyboardModifierMappingSrc"
    private static let dstKey = "HIDKeyboardModifierMappingDst"
    /// hidutil takes a few milliseconds; this only bounds how long a hung one could hold up the
    /// main thread.
    private static let timeout: TimeInterval = 2

    private struct Keyboard {
        let id: UInt64
        let name: String
        let match: HIDUtil.Match
        let list: [UserKeyMapping.Entry]
    }

    /// What an `add` or `remove` did, from a fresh read after the writes.
    struct Outcome {
        /// Keyboards that carry the entry now.
        var carrying: Set<UInt64> = []
        var keyboards = 0
        /// Keyboards changed as planned.
        var changed = 0
        /// Keyboards that needed a change and didn't get it, by name.
        var failed: [String] = []
        /// Why, for `status` and the log: what hidutil said, or that the write didn't take.
        var reason = "the keyboard mapping didn't take"
    }

    private static func keyboards() -> [Keyboard] {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return [] }
        return services.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0,
                  let id = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value
            else { return nil }
            func property(_ name: String) -> Any? { IOHIDServiceClientCopyProperty(service, name as CFString) }
            func int(_ name: String) -> Int? { (property(name) as? NSNumber)?.intValue }
            let list = (property(key as String) as? [[String: Any]] ?? []).compactMap { d in
                (d[srcKey] as? NSNumber).flatMap { s in
                    (d[dstKey] as? NSNumber).map { UserKeyMapping.Entry(src: s.uint64Value, dst: $0.uint64Value) }
                }
            }
            let match = HIDUtil.Match(vendorID: int("VendorID"), productID: int("ProductID"), locationID: int("LocationID"),
                                      transport: property("Transport") as? String,
                                      primaryUsagePage: int("PrimaryUsagePage"), primaryUsage: int("PrimaryUsage"))
            let name = (property("Product") as? String).map { "\($0) (\(String(id, radix: 16)))" } ?? "keyboard \(String(id, radix: 16))"
            return Keyboard(id: id, name: name, match: match, list: list)
        }
    }

    private static func lists(_ boards: [Keyboard]) -> [UInt64: [UserKeyMapping.Entry]] {
        Dictionary(boards.map { ($0.id, $0.list) }, uniquingKeysWith: { a, _ in a })
    }

    /// Writes `changes` through hidutil, then reads the keyboards again. `took` says whether
    /// a keyboard's fresh list is what was wanted.
    private static func apply(_ changes: [UInt64: [UserKeyMapping.Entry]], to boards: [Keyboard],
                              took: (Keyboard) -> Bool) -> Outcome
    {
        var out = Outcome()
        guard !changes.isEmpty else {
            out.carrying = Set(boards.filter { $0.list.contains(entry) }.map(\.id))
            out.keyboards = boards.count
            return out
        }
        let known = Dictionary(boards.map { ($0.id, (match: $0.match, list: $0.list)) }, uniquingKeysWith: { a, _ in a })
        let (writes, unmatched) = HIDUtil.plan(changes, keyboards: known)
        var said: [UInt64: String] = [:]
        for w in writes {
            guard let args = HIDUtil.setArguments(matching: w.match, list: w.list) else { continue }
            if let s = run(args) { for id in w.services { said[id] = s } }
        }
        let after = writes.isEmpty ? boards : keyboards()
        out.carrying = Set(after.filter { $0.list.contains(entry) }.map(\.id))
        out.keyboards = after.count
        var firstFailed: UInt64?
        for board in after where changes[board.id] != nil {
            if took(board) {
                out.changed += 1
            } else {
                out.failed.append(board.name)
                firstFailed = firstFailed ?? board.id
            }
        }
        if let id = firstFailed {
            if unmatched.contains(id) {
                out.reason = "hidutil can't pick out \(after.first { $0.id == id }?.name ?? "the keyboard") on its own"
            } else if let s = said[id] {
                out.reason = "hidutil: \(s)"
            }
        }
        return out
    }

    /// Puts our entry on every keyboard that lacks it. `record` learns what it replaced, and
    /// whether any keyboard carries the entry afterwards (`KeyMappingPlan.confirmAdd`).
    static func add(record: inout KeyMappingRecord) -> Outcome {
        let boards = keyboards()
        var planned = record
        let changes = KeyMappingPlan.add(entry, to: lists(boards), record: &planned)
        let out = apply(changes, to: boards) { $0.list.contains(entry) }
        record = KeyMappingPlan.confirmAdd(planned, before: record, carrying: out.carrying)
        return out
    }

    /// Takes our entry off every keyboard that has it, putting back what it replaced. The
    /// caller confirms with `KeyMappingPlan.confirmRemove` and `carrying`.
    static func remove(record: KeyMappingRecord) -> Outcome {
        let boards = keyboards()
        let changes = KeyMappingPlan.remove(entry, from: lists(boards), record: record)
        return apply(changes, to: boards) { !$0.list.contains(entry) }
    }

    /// For `status`: how many keyboards carry the entry, of how many. Read only.
    static func coverage() -> (mapped: Int, keyboards: Int) {
        let boards = keyboards()
        return (boards.filter { $0.list.contains(entry) }.count, boards.count)
    }

    /// Runs hidutil and returns what it said that could explain a failure, if anything: the
    /// first line on stderr, or else on stdout (it reports bad input there and exits 0), but
    /// not stdout that only shows the property, as a `--set` may echo. Neither the streams nor
    /// the status say whether a write took (the read afterwards does), so this is only shown
    /// when it didn't. Waits at most `timeout`, without spinning the run loop.
    private static func run(_ arguments: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: HIDUtil.path)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do {
            try p.run()
        } catch {
            return "could not run \(HIDUtil.path): \(error.localizedDescription)"
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            p.terminate()
            return "\(HIDUtil.path) didn't finish within \(Int(timeout)) s"
        }
        func firstLine(_ pipe: Pipe) -> String? {
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if ["UserKeyMapping", "HIDKeyboardModifierMapping", "RegistryID"].contains(where: text.contains) { return nil }
            return text.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
                .map { String($0.prefix(200)) }
        }
        let stderr = firstLine(err), stdout = firstLine(out)
        return stderr ?? stdout ?? (p.terminationStatus == 0 ? nil : "exited with status \(p.terminationStatus)")
    }
}
