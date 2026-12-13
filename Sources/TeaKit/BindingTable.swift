import Foundation

// Pure: Foundation only. The input centre's tap reads a BindingTable on every key event, so
// matching is one dictionary lookup on an immutable value.

/// One key binding: what fires when its combo is pressed.
public struct Binding: Sendable {
    /// Names the binding in problems and `status`, e.g. `keybinds.super-enter`.
    public let id: String
    public let combo: KeyCombo
    /// Whether autorepeat fires the action again. Off for shell commands, so holding a key
    /// doesn't start a stream of processes; the repeats are still swallowed either way.
    public let repeats: Bool
    /// Runs on the main actor, never in the tap callback.
    public let action: @MainActor @Sendable () -> Void

    public init(id: String, combo: KeyCombo, repeats: Bool = false, action: @escaping @MainActor @Sendable () -> Void) {
        self.id = id
        self.combo = combo
        self.repeats = repeats
        self.action = action
    }
}

/// The bindings in force, keyed by what the keyboard sends. Immutable: a config reload builds a
/// new table and swaps it in whole, so the tap never sees half a reload.
public final class BindingTable: Sendable {
    public let bindings: [BindingKey: Binding]

    public init(_ bindings: [BindingKey: Binding] = [:]) { self.bindings = bindings }

    public static let empty = BindingTable()

    public var count: Int { bindings.count }

    /// The binding for a key event, from its keycode and raw CGEventFlags. Caps lock, fn,
    /// numeric pad and left/right bits are ignored (see `KeyCombo.Modifiers(eventFlags:)`).
    @inline(__always)
    public func match(keyCode: UInt16, eventFlags: UInt64) -> Binding? {
        guard !bindings.isEmpty else { return nil }
        return bindings[BindingKey(keyCode: keyCode, eventFlags: eventFlags)]
    }

    /// Sorted by id, for `status` and the menu.
    public var sorted: [Binding] { bindings.values.sorted { $0.id < $1.id } }
}

/// What modules register their bindings with while a config is applied. TeaKit fills in
/// `[keybinds]`, then each module adds its own; the first to claim a combo keeps it and
/// later claims become problems.
public struct BindingRegistrar {
    private var entries: [BindingKey: Binding] = [:]
    public private(set) var problems: [String] = []

    public init() {}

    /// Registers `binding` under `id`. Returns false, and records a problem, if another
    /// binding already has the same keys.
    @discardableResult
    public mutating func register(binding combo: KeyCombo, id: String, repeats: Bool = false,
                                  action: @escaping @MainActor @Sendable () -> Void) -> Bool {
        if let other = entries[combo.bindingKey] {
            problems.append("\(id): \(combo.display) is already bound by \(other.id)")
            return false
        }
        entries[combo.bindingKey] = Binding(id: id, combo: combo, repeats: repeats, action: action)
        return true
    }

    public func build() -> BindingTable { BindingTable(entries) }
}
