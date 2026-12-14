import Foundation

// Pure: Foundation only.

/// Tap-hold decision for one trigger key ("hold on other press").
///
/// Once the trigger goes down the decision is pending:
/// - releasing it before the timeout is a **tap**;
/// - pressing any other key or mouse button first resolves to **hold** at once, so fast
///   chords work without waiting for the timeout;
/// - the timeout expiring resolves to **hold**.
///
/// While held, every other key and mouse event gets the hold modifiers added. Pure logic:
/// the caller turns `Effects` into real events and timers.
public struct TapHold: Equatable, Sendable {
    public enum State: Equatable, Sendable { case idle, pending, held }

    public enum Input: Sendable {
        case triggerDown, triggerUp
        /// Any other key down or mouse button down.
        case otherDown
        /// Any other key up or key repeat, mouse button up, drag or scroll. Never decides a
        /// pending tap-hold: a repeat comes from a key that was already down before the trigger.
        case otherUp
        /// A real modifier key changed.
        case modifiers
        case timeout
    }

    public struct Effects: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// Drop the input event.
        public static let swallow = Effects(rawValue: 1 << 0)
        public static let startTimer = Effects(rawValue: 1 << 1)
        public static let cancelTimer = Effects(rawValue: 1 << 2)
        /// Send the tap key (down and up).
        public static let tap = Effects(rawValue: 1 << 3)
        /// Press the hold modifiers.
        public static let pressHold = Effects(rawValue: 1 << 4)
        /// Release the hold modifiers.
        public static let releaseHold = Effects(rawValue: 1 << 5)
        /// Add the hold modifiers to the input event and pass it on.
        public static let addHold = Effects(rawValue: 1 << 6)
    }

    public private(set) var state = State.idle

    public init() {}

    public mutating func handle(_ input: Input) -> Effects {
        switch (state, input) {
        case (.idle, .triggerDown):
            state = .pending
            return [.swallow, .startTimer]
        case (.idle, .triggerUp):
            return .swallow // stray release, e.g. enabled while the key was down
        case (.idle, _):
            return []

        case (.pending, .triggerDown), (.held, .triggerDown):
            return .swallow // key repeat
        case (.pending, .triggerUp):
            state = .idle
            return [.swallow, .cancelTimer, .tap]
        case (.pending, .otherDown):
            state = .held
            return [.cancelTimer, .pressHold, .addHold]
        case (.pending, .timeout):
            state = .held
            return .pressHold
        case (.pending, .otherUp), (.pending, .modifiers):
            return []

        case (.held, .triggerUp):
            state = .idle
            return [.swallow, .releaseHold]
        case (.held, .otherDown), (.held, .otherUp), (.held, .modifiers):
            return .addHold
        case (.held, .timeout):
            return []
        }
    }

    /// Returns to idle (the event stream was interrupted, or settings changed), with
    /// whatever is needed to undo the current state.
    public mutating func reset() -> Effects {
        defer { state = .idle }
        switch state {
        case .idle: return []
        case .pending: return .cancelTimer
        case .held: return .releaseHold
        }
    }
}

/// Edits a HID `UserKeyMapping` list (what `hidutil property --set` writes), keeping
/// mappings that other tools made.
public enum UserKeyMapping {
    public struct Entry: Equatable, Hashable, Sendable {
        public var src: UInt64
        public var dst: UInt64
        public init(src: UInt64, dst: UInt64) {
            self.src = src
            self.dst = dst
        }
    }

    /// HID usages (page 7, keyboard) as `UserKeyMapping` writes them.
    public static let capsLock: UInt64 = 0x7_0000_0039
    public static let f18: UInt64 = 0x7_0000_006D
    /// Caps Lock → F18. The property doesn't record who made an entry, so another tool making
    /// this same one can't be told apart from it.
    public static let capsLockToF18 = Entry(src: capsLock, dst: f18)

    /// Maps `src` to `dst`, replacing any other mapping of `src`. Also returns the mapping it
    /// replaced (nix-darwin's `remapCapsLockToEscape` puts Caps Lock → Escape on every
    /// keyboard), so it can be put back.
    public static func adding(_ entry: Entry, to list: [Entry]) -> (list: [Entry], replaced: Entry?) {
        if list.contains(entry) { return (list, nil) }
        let replaced = list.first { $0.src == entry.src }
        return (list.filter { $0.src != entry.src } + [entry], replaced)
    }

    /// Removes exactly `entry`, and puts `previous` (what it replaced) back in its place. A
    /// list without `entry` is left alone: someone else has changed the key since.
    public static func removing(_ entry: Entry, from list: [Entry], restoring previous: Entry? = nil) -> [Entry] {
        guard list.contains(entry) else { return list }
        var out = list.filter { $0 != entry }
        if let previous, previous.src == entry.src, previous != entry, !out.contains(where: { $0.src == entry.src }) {
            out.append(previous)
        }
        return out
    }
}

/// What teacup did to the keyboards' mappings. Kept in the app's state directory, because the
/// mapping outlives a crash: the next launch takes it back off (or keeps it, if it's wanted).
public struct KeyMappingRecord: Codable, Equatable, Sendable {
    /// Our entry may be on the keyboards.
    public var mapped = false
    /// The mapping of the same key that our entry replaced, by HID service registry ID: its
    /// destination usage. Put back when ours comes off.
    public var replaced: [String: UInt64] = [:]

    public init(mapped: Bool = false, replaced: [String: UInt64] = [:]) {
        self.mapped = mapped
        self.replaced = replaced
    }
}

/// Applies an entry to, or takes it off, every keyboard's mapping list. Pure: the caller reads
/// the lists from IOKit, writes back the ones returned (through `HIDUtil`), reads them again
/// and confirms what took.
public enum KeyMappingPlan {
    /// The new list for each keyboard that doesn't carry `entry` yet. Records, once per
    /// keyboard, what it replaced, so a later `remove` can put that back.
    public static func add(_ entry: UserKeyMapping.Entry, to services: [UInt64: [UserKeyMapping.Entry]],
                           record: inout KeyMappingRecord) -> [UInt64: [UserKeyMapping.Entry]]
    {
        var changes: [UInt64: [UserKeyMapping.Entry]] = [:]
        for (id, list) in services {
            let (next, replaced) = UserKeyMapping.adding(entry, to: list)
            if let replaced, record.replaced[String(id)] == nil { record.replaced[String(id)] = replaced.dst }
            if next != list { changes[id] = next }
        }
        record.mapped = true
        return changes
    }

    /// The new list for each keyboard that carries `entry`, with what it replaced put back.
    public static func remove(_ entry: UserKeyMapping.Entry, from services: [UInt64: [UserKeyMapping.Entry]],
                              record: KeyMappingRecord) -> [UInt64: [UserKeyMapping.Entry]]
    {
        var changes: [UInt64: [UserKeyMapping.Entry]] = [:]
        for (id, list) in services {
            let previous = record.replaced[String(id)].map { UserKeyMapping.Entry(src: entry.src, dst: $0) }
            let next = UserKeyMapping.removing(entry, from: list, restoring: previous)
            if next != list { changes[id] = next }
        }
        return changes
    }

    /// The record after `add`'s writes, from a fresh read: `carrying` are the keyboards that
    /// now carry the entry. A write can fail (or quietly not take), so it only claims the
    /// mapping if some keyboard carries it, and forgets a replacement it noted on a keyboard
    /// the write didn't reach. What an earlier mapping replaced stays (`before`), so it can
    /// still be put back later.
    public static func confirmAdd(_ planned: KeyMappingRecord, before: KeyMappingRecord,
                                  carrying: Set<UInt64>) -> KeyMappingRecord
    {
        let replaced = planned.replaced.filter { id, _ in
            before.replaced[id] != nil || UInt64(id).map(carrying.contains) == true
        }
        return KeyMappingRecord(mapped: !carrying.isEmpty, replaced: replaced)
    }

    /// The record after `remove`'s writes, from a fresh read: `carrying` are the keyboards
    /// that still carry the entry. Clean once none does; otherwise it keeps claiming those,
    /// with what to put back, so the next start (or quit) tries again.
    public static func confirmRemove(_ record: KeyMappingRecord, carrying: Set<UInt64>) -> KeyMappingRecord {
        guard !carrying.isEmpty else { return KeyMappingRecord() }
        return KeyMappingRecord(mapped: true, replaced: record.replaced.filter { id, _ in
            UInt64(id).map(carrying.contains) == true
        })
    }
}
