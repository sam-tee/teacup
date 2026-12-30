import AppKit
import Carbon.HIToolbox

// Test 6: while Secure Input is on (a focused password field), event taps get no key events.
// Do Carbon hotkeys (RegisterEventHotKey) still fire? Every line says whether Secure Input was
// on at that moment and who holds it, so each press proves its own conditions.
//
// Run beside the installed Teacup: its session tap swallows ⌃⇧V, ⌃1 and ⌃⌘H, so outside a
// password field those must NOT show up here as hotkeys (a swallowed event never reaches
// Carbon, even in another process), and ⌃⌥K, which nothing binds, must.

private struct Probe {
    let name: String
    let key: Int
    let mods: Int
}

private let probes: [Probe] = [
    .init(name: "⌃⌥K (control)", key: kVK_ANSI_K, mods: controlKey | optionKey),
    .init(name: "⌃⇧V", key: kVK_ANSI_V, mods: controlKey | shiftKey),
    .init(name: "⌃1", key: kVK_ANSI_1, mods: controlKey),
    .init(name: "⌃⌘H", key: kVK_ANSI_H, mods: controlKey | cmdKey),
    // What Teacup maps Caps Lock to; its HID tap swallows it whenever it can see it.
    .init(name: "F18 (Caps Lock)", key: kVK_F18, mods: 0),
]
/// Registered only while the F18 hotkey is down: could a held Caps Lock still act as `super`?
private let whileF18: [Probe] = [
    .init(name: "Caps+H", key: kVK_ANSI_H, mods: 0),
    .init(name: "Caps+1", key: kVK_ANSI_1, mods: 0),
]
private let f18Index = 4

nonisolated(unsafe) private var refs: [UInt32: EventHotKeyRef] = [:]
nonisolated(unsafe) private var pressedAt: [UInt32: Date] = [:]
nonisolated(unsafe) private var taps: [CFMachPort] = []
nonisolated(unsafe) private var lastSecure: String?

private func secureState() -> String {
    guard IsSecureEventInputEnabled() else { return "secure=off" }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    let pid = (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value
    let app = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
    return "secure=ON(\(pid.map(String.init) ?? "?") \(app ?? "?"))"
}

private func log(_ s: String) { say("\(secureState())  \(s)") }

private func register(_ p: Probe, id: UInt32) {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(UInt32(p.key), UInt32(p.mods), EventHotKeyID(signature: 0x5350_494B, id: id),
                                     GetEventDispatcherTarget(), 0, &ref)
    refs[id] = ref
    log("register \(p.name): status \(status)")
}

private func probe(_ id: UInt32) -> Probe? {
    let i = Int(id)
    if probes.indices.contains(i) { return probes[i] }
    return whileF18.indices.contains(i - 100) ? whileF18[i - 100] : nil
}

private let hotkeyHandler: EventHandlerUPP = { _, event, _ in
    var id = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                      MemoryLayout<EventHotKeyID>.size, nil, &id)
    let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    var held = ""
    if down {
        pressedAt[id.id] = Date()
    } else if let t = pressedAt.removeValue(forKey: id.id) {
        held = String(format: " after %.2f s", Date().timeIntervalSince(t))
    }
    log("HOTKEY \(down ? "pressed " : "released") \(probe(id.id)?.name ?? "?")\(held)")
    if id.id == UInt32(f18Index) {
        for (i, p) in whileF18.enumerated() {
            let n = UInt32(100 + i)
            if down {
                register(p, id: n)
            } else if let ref = refs.removeValue(forKey: n) {
                UnregisterEventHotKey(ref)
            }
        }
    }
    return noErr
}

/// Only chords and F18 are logged: never what's typed into the password field, even if a tap
/// turns out to see it.
private func tapCallback(_ name: String) -> CGEventTapCallBack {
    name == "hid"
        ? { _, type, event, _ in logTap("hid    ", type, event); return Unmanaged.passUnretained(event) }
        : { _, type, event, _ in logTap("session", type, event); return Unmanaged.passUnretained(event) }
}

private func logTap(_ name: String, _ type: CGEventType, _ event: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        for t in taps { CGEvent.tapEnable(tap: t, enable: true) }
        return log("tap \(name) disabled; re-enabled")
    }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let chord = !event.flags.intersection([.maskControl, .maskCommand, .maskAlternate]).isEmpty
    guard type == .flagsChanged || chord || code == Int64(kVK_F18) else { return log("tap \(name) saw a plain key") }
    let kind = type == .keyDown ? "keyDown" : type == .keyUp ? "keyUp" : "flags"
    let rep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0 ? " repeat" : ""
    log("tap \(name) \(kind) keycode=\(code) mods=\(modifierString(event.flags))\(rep)")
}

func runHotkeys(_ argv: [String]) {
    var args = argv
    exitAfter(&args)
    let swallowK = flag(&args, "--swallow")
    guard args.isEmpty else { fail("unexpected argument \(args[0])") }
    reportTrust()

    // Listen-only, and at the head, so they see what Teacup then swallows. Carbon needs no
    // permission, so carry on without them.
    let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        | (1 << CGEventType.flagsChanged.rawValue)
    for (name, place) in [("hid", CGEventTapLocation.cghidEventTap), ("session", .cgSessionEventTap)] {
        guard let tap = CGEvent.tapCreate(tap: place, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: tapCallback(name), userInfo: nil)
        else { say("no \(name) tap (needs Accessibility or Input Monitoring); going on without it"); continue }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        taps.append(tap)
    }

    // As Teacup's tap does with its own bindings. Hold ⌃⌥K while a password field takes the
    // focus: does Carbon fire for the repeats of a press it never saw? With a real key it does,
    // once. Posted autorepeats don't fire it, so only a real key is a fair test.
    if swallowK {
        let tap = installTap(mask: (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)) { _, type, event, _ in
            guard type == .keyDown || type == .keyUp,
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_K),
                  event.flags.contains([.maskControl, .maskAlternate]) else { return Unmanaged.passUnretained(event) }
            return nil
        }
        taps.append(tap)
        say("swallowing ⌃⌥K")
    }

    // A real application event loop: without one, silence could just mean undelivered events.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                 EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
    let status = InstallEventHandler(GetEventDispatcherTarget(), hotkeyHandler, types.count, &types, nil, nil)
    say("hotkey handler: status \(status)")
    for (i, p) in probes.enumerated() { register(p, id: UInt32(i)) }

    let poll = Timer(timeInterval: 0.25, repeats: true) { _ in
        let now = secureState()
        if now != lastSecure { say("--- \(now)") }
        lastSecure = now
    }
    RunLoop.main.add(poll, forMode: .common)
    say("ready")
    app.run()
}
