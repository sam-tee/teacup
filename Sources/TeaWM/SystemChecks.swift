import AppKit
import Darwin

/// The macOS settings and neighbours the WM depends on (design 4.10), checked at start, on
/// wake, after a config reload, when the menu's switch is used, and every 5 s (about 0.6 ms each: a process scan and three cached preference reads). Each
/// finding becomes a warning (`status`, the menu, and a one-off notification) and clears
/// when the next check finds it fixed. A check costs a few preference reads and one pass over
/// the process list.
@MainActor
enum SystemChecks {
    struct Finding {
        let id: String
        let message: String?
    }

    static func settings() -> [Finding] {
        [
            Finding(id: "separate-spaces", message: NSScreen.screensHaveSeparateSpaces ? nil :
                "“Displays have separate Spaces” is off; the window manager needs it on (System Settings › Desktop & Dock, then log out and back in)"),
            Finding(id: "edge-tiling", message: edgeTilingOn ?
                "macOS edge-drag tiling is on and will fight the window manager (System Settings › Desktop & Dock › “Drag windows to screen edges to tile”)" : nil),
            Finding(id: "system-swipes", message: systemSwipesOn ?
                "macOS three-finger swipes are on, so they and teacup's swipes both fire (System Settings › Trackpad › More Gestures)" : nil),
        ]
    }

    /// Another app's setting. Synchronised first so a setting fixed since the last check is
    /// read afresh rather than from this process's cache (not yet seen to matter live).
    static func preference(_ key: String, _ domain: String) -> Any? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    /// On unless switched off: macOS 15 and later default to on.
    static var edgeTilingOn: Bool {
        (preference("EnableTilingByEdgeDrag", "com.apple.WindowManager") as? NSNumber)?.boolValue ?? true
    }

    /// Either trackpad domain (built-in and Bluetooth) with a three-finger swipe set to
    /// anything but 0. A missing key is macOS's default, which is on.
    static var systemSwipesOn: Bool {
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        let keys = ["TrackpadThreeFingerHorizSwipeGesture", "TrackpadThreeFingerVertSwipeGesture"]
        for d in domains {
            for k in keys {
                let v = (preference(k, d) as? NSNumber)?.intValue ?? 2
                if v != 0 { return true }
            }
        }
        return false
    }

    /// Window managers that would fight teacup over every window. Matched by process name,
    /// which covers both apps (AeroSpace, Amethyst) and command-line daemons (yabai, Paneru).
    static let otherWMNames = ["paneru", "aerospace", "yabai", "amethyst"]

    /// Display names of the other window managers running now.
    static func otherWMs() -> [String] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard n > 0 else { return [] }
        var found: Set<String> = []
        var buf = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(n)) where pid > 0 && pid != getpid() {
            guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { continue }
            let name = String(cString: buf)
            if otherWMNames.contains(name.lowercased()) { found.insert(name) }
        }
        return found.sorted()
    }
}
