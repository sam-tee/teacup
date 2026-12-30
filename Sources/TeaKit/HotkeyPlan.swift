import Foundation

// Pure: Foundation only. What `SecureInputHotkeys` decides, apart from the Carbon calls.

extension BindingKey {
    // Carbon's modifier bits (cmdKey, shiftKey, optionKey, controlKey), written out so this
    // file needs no Carbon.
    static let carbonCommand: UInt32 = 1 << 8
    static let carbonShift: UInt32 = 1 << 9
    static let carbonOption: UInt32 = 1 << 11
    static let carbonControl: UInt32 = 1 << 12

    var carbonModifiers: UInt32 {
        var raw: UInt32 = 0
        if modifiers.contains(.command) { raw |= Self.carbonCommand }
        if modifiers.contains(.shift) { raw |= Self.carbonShift }
        if modifiers.contains(.option) { raw |= Self.carbonOption }
        if modifiers.contains(.control) { raw |= Self.carbonControl }
        return raw
    }

    /// The hotkey's ID is the key itself, so a press is looked up in the table in force when
    /// it happens and a reload can't leave an ID pointing at an old binding.
    var hotkeyID: UInt32 { UInt32(keyCode) << 8 | UInt32(modifiers.rawValue) }

    init(hotkeyID id: UInt32) {
        self.init(keyCode: UInt16(truncatingIfNeeded: id >> 8),
                  modifiers: KeyCombo.Modifiers(rawValue: UInt8(truncatingIfNeeded: id)))
    }
}

/// The registrations to change to get from one set of keys to another. Keys in both are left
/// alone, so a reload doesn't disturb a hotkey that's being held.
struct HotkeyChanges: Equatable {
    var remove: Set<BindingKey>
    var add: Set<BindingKey>

    init(from old: Set<BindingKey>, to new: Set<BindingKey>) {
        remove = old.subtracting(new)
        add = new.subtracting(old)
    }
}

/// The last key press the tap swallowed, repeats included. If Secure Input comes on while the
/// key is held (its binding may have moved the focus into a password field), macOS passes the
/// next repeat to Carbon, which reports it as a press of its own.
struct SwallowedPress: Equatable {
    var keyCode: UInt16
    /// macOS's count of key releases at the time. It counts them under Secure Input too, but up
    /// to a quarter of a second late.
    var keyUps: UInt32
    /// Seconds of uptime.
    var time: TimeInterval
    var isRepeat: Bool

    /// Whether a hotkey press is really this one, still held: the same key, and no key has been
    /// released since. The modifiers don't matter, as they don't to the tap. A first repeat
    /// takes `repeatDelay` to come, so anything well before that is a new press, whose release
    /// may not have been counted yet.
    func isStillHeld(as key: BindingKey, keyUps nowUps: UInt32, at now: TimeInterval, repeatDelay: TimeInterval) -> Bool {
        guard key.keyCode == keyCode, nowUps == keyUps else { return false }
        return isRepeat || now - time > repeatDelay - 0.05
    }
}

/// Which held hotkey repeats. Carbon reports a press and a release and nothing in between, so
/// the repeats a keyboard would send are made here.
struct HotkeyRepeat {
    private(set) var held: BindingKey?

    /// Like a keyboard, only the last key pressed repeats, even if that one doesn't want to.
    mutating func pressed(_ key: BindingKey, repeats: Bool) {
        held = repeats ? key : nil
    }

    mutating func released(_ key: BindingKey) {
        if held == key { held = nil }
    }

    /// Keys that are no longer registered never report their release.
    mutating func unregistered(_ keys: Set<BindingKey>) {
        if let key = held, keys.contains(key) { held = nil }
    }

    /// The key to fire again now, or nil once the hold is over for the hotkey:
    ///  * Secure Input went off, usually because the binding moved the focus out of the
    ///    password field. The tap sees the keyboard's own repeats again, and both would fire.
    ///  * The modifiers changed. The tap stops firing then too, and it bounds a lost release.
    mutating func next(secureInput: Bool, modifiers: KeyCombo.Modifiers) -> BindingKey? {
        if !secureInput || held?.modifiers != modifiers { held = nil }
        return held
    }
}
