import AppKit
import Carbon.HIToolbox

/// The bindings once more, as Carbon hotkeys, for when the session tap can't see keys. While
/// Secure Input is on (a focused password field, in browsers among others) macOS gives event
/// taps no key presses, only modifier changes, but still matches hotkeys (spike 6).
///
/// They stay registered all the time. Nothing announces Secure Input, so registering on demand
/// would mean polling and losing the first press. It's also harmless: the tap swallows every
/// press that matches a binding, and a swallowed press never reaches Carbon, so elsewhere these
/// don't fire. If the tap is briefly disabled, they cover for it.
///
/// Holding a key whose binding moves the focus mustn't run it twice: into a password field, see
/// `SwallowedPress`; out of one, see `HotkeyRepeat.next`.
@MainActor
final class SecureInputHotkeys {
    private static let signature: OSType = 0x5443_5550 // 'TCUP'

    private let lastSwallowed: () -> SwallowedPress?
    private var table: BindingTable = .empty
    private var refs: [BindingKey: EventHotKeyRef] = [:]
    /// Bindings macOS wouldn't register; tried again at the next change of bindings.
    private var failed: Set<BindingKey> = []
    private var handler: EventHandlerRef?
    private var repeating = HotkeyRepeat()
    private var repeatTimer: Timer?
    private var presses = 0

    /// `lastSwallowed`: the last press the session tap took.
    init(lastSwallowed: @escaping () -> SwallowedPress?) { self.lastSwallowed = lastSwallowed }

    /// macOS's running count of key releases.
    nonisolated static var keyUps: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .keyUp) }

    /// Registers exactly the bindings in `table`; the empty one unregisters them all.
    func update(_ table: BindingTable) {
        self.table = table
        let wanted = Set(table.bindings.keys)
        if !wanted.isEmpty, !installHandler() {
            failed = wanted
            return
        }
        let changes = HotkeyChanges(from: Set(refs.keys), to: wanted)
        for key in changes.remove {
            if let ref = refs.removeValue(forKey: key) { UnregisterEventHotKey(ref) }
        }
        repeating.unregistered(changes.remove)
        if repeating.held == nil { stopRepeating() }

        failed = []
        for key in changes.add {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key.keyCode), key.carbonModifiers,
                                             EventHotKeyID(signature: Self.signature, id: key.hotkeyID),
                                             GetEventDispatcherTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[key] = ref
            } else {
                failed.insert(key)
                inputLog.warning("could not register \(table.bindings[key]?.combo.display ?? "?", privacy: .public) as a hotkey (\(status)); it won't work in password fields")
            }
        }
    }

    /// For `status`.
    var summary: String {
        guard !table.bindings.isEmpty else { return "none" }
        var s = "\(refs.count) of \(table.count) registered, for password fields; pressed \(presses) time\(presses == 1 ? "" : "s")"
        if !failed.isEmpty {
            s += "; not registered: " + failed.compactMap { table.bindings[$0]?.combo.display }.sorted().joined(separator: " ")
        }
        return s
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetEventDispatcherTarget(), hotkeyCallback, types.count, types,
                                         Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr { inputLog.error("could not install the hotkey handler (\(status)); no bindings in password fields") }
        return status == noErr
    }

    /// Main thread, from the app's event loop. False for a hotkey that isn't ours.
    fileprivate func handle(_ id: EventHotKeyID, pressed: Bool) -> Bool {
        guard id.signature == Self.signature else { return false }
        let key = BindingKey(hotkeyID: id.id)
        if pressed {
            guard let binding = table.bindings[key] else { return true }
            let ups = Self.keyUps
            let swallowed = lastSwallowed()
            let held = swallowed?.isStillHeld(as: key, keyUps: ups, at: ProcessInfo.processInfo.systemUptime,
                                              repeatDelay: NSEvent.keyRepeatDelay) == true
            inputLog.debug("hotkey \(binding.id, privacy: .public): \(held ? "still held from the tap" : "pressed", privacy: .public) (key-ups \(ups), at the tap's last press \(swallowed?.keyUps ?? 0))")
            stopRepeating()
            repeating.pressed(key, repeats: binding.repeats)
            if repeating.held != nil { startRepeating(after: held ? NSEvent.keyRepeatInterval : NSEvent.keyRepeatDelay) }
            // The tap ran the press; this is only a repeat of it.
            if held, !binding.repeats { return true }
            presses += 1
            // After this event, as the tap's bindings run after theirs.
            DispatchQueue.main.async { MainActor.assumeIsolated { binding.action() } }
        } else {
            repeating.released(key)
            if repeating.held == nil { stopRepeating() }
        }
        return true
    }

    /// At the user's own key repeat settings.
    private func startRepeating(after delay: TimeInterval) {
        let t = Timer(fire: Date(timeIntervalSinceNow: delay), interval: NSEvent.keyRepeatInterval,
                      repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.repeatHeld() }
        }
        RunLoop.main.add(t, forMode: .common)
        repeatTimer = t
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func repeatHeld() {
        let modifiers = KeyCombo.Modifiers(eventFlags: CGEventSource.flagsState(.combinedSessionState).rawValue)
        guard let key = repeating.next(secureInput: IsSecureEventInputEnabled(), modifiers: modifiers),
              let binding = table.bindings[key]
        else { return stopRepeating() }
        binding.action()
    }
}

private func hotkeyCallback(_: EventHandlerCallRef?, _ event: EventRef?, _ refcon: UnsafeMutableRawPointer?) -> OSStatus {
    var id = EventHotKeyID()
    guard let event, let refcon,
          GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr
    else { return OSStatus(eventNotHandledErr) }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let hotkeys = Unmanaged<SecureInputHotkeys>.fromOpaque(refcon).takeUnretainedValue()
    let handled = MainActor.assumeIsolated { hotkeys.handle(id, pressed: pressed) }
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
