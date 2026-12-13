import AppKit

// Test 1: does a session-level event tap see ⌃⌘+key while mac-utils' Caps Lock hold is
// adding ⌃⌘ at the HID level? And can it swallow the key, so no RegisterEventHotKey is needed?

nonisolated(unsafe) private var swallow = false

private let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if handleTapDisabled(type) { return Unmanaged.passUnretained(event) }
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    let flags = event.flags
    let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
    let state = event.getIntegerValueField(.eventSourceStateID)
    let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let name: String
    switch type {
    case .keyDown: name = "keyDown"
    case .keyUp: name = "keyUp"
    case .flagsChanged: name = "flags"
    default: name = "type\(type.rawValue)"
    }
    let chord = flags.contains(.maskControl) && flags.contains(.maskCommand)
    let swallowed = swallow && chord && (type == .keyDown || type == .keyUp)
    say("\(name.padding(toLength: 7, withPad: " ", startingAt: 0)) keycode=\(String(code).padding(toLength: 3, withPad: " ", startingAt: 0)) "
        + "mods=\(modifierString(flags).padding(toLength: 6, withPad: " ", startingAt: 0)) flags=0x\(String(flags.rawValue, radix: 16)) "
        + "source-pid=\(pid) source-state=\(state)\(repeatKey ? " repeat" : "")\(chord ? "  ⌃⌘ CHORD" : "")\(swallowed ? "  [swallowed]" : "")")
    return swallowed ? nil : Unmanaged.passUnretained(event)
}

func runTaps(_ argv: [String]) {
    var args = argv
    swallow = flag(&args, "--swallow")
    exitAfter(&args)
    guard args.isEmpty else { fail("unexpected argument \(args[0])") }
    reportTrust()
    let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        | (1 << CGEventType.flagsChanged.rawValue)
    activeTap = installTap(mask: mask, callback: tapCallback)
    say("session tap installed (active, pass-through\(swallow ? "; swallowing ⌃⌘+key" : "")). Type; Ctrl-C to stop.")
    CFRunLoopRun()
}
