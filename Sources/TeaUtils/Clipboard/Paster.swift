import AppKit
import ApplicationServices

/// Synthesises ⌘V into the frontmost app (shift-select in the history popup,
/// `clip select ID --paste`). Posting keyboard events needs Accessibility. Copied from
/// mac-utils, except that it doesn't prompt for Accessibility: teacup never does (the
/// menu's *Grant Accessibility…* opens the settings).
@MainActor
enum Paster {
    static var allowed: Bool { AXIsProcessTrusted() }

    /// "TeaUtils Dev" for the dev build, for messages.
    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "TeaUtils"
    }

    /// Returns false if pasting isn't allowed. The paste waits until ⇧ is released, so the
    /// target sees ⌘V rather than ⇧⌘V.
    @discardableResult
    static func paste() -> Bool {
        guard allowed else { return false }
        // Give our panel a moment to close and focus to settle in the target app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { postWhenModifiersReleased(attempt: 0) }
        return true
    }

    private static func postWhenModifiersReleased(attempt: Int) {
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskShift, .maskAlternate, .maskControl, .maskCommand])
        if !held.isEmpty, attempt < 60 { // up to ~1.5 s
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { postWhenModifiersReleased(attempt: attempt + 1) }
            return
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keep the user's own key presses out of the synthetic chord.
        source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents],
                                                           state: .eventSuppressionStateSuppressionInterval)
        // 0x08 = left-⌘ device bit; some apps check it (see Flycut/Maccy).
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)
        let v: CGKeyCode = 9 // kVK_ANSI_V
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cgSessionEventTap)
        }
    }
}
