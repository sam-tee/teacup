import Foundation

// Pure: Foundation only. The keyboard cleaner's way out, as mac-utils has it: hold both ⌘ keys
// for `exitHold` seconds, wait for the timeout, or click Unlock.

/// Tracks the both-⌘ hold that unlocks the keyboard cleaner.
public struct CleanerUnlock: Equatable, Sendable {
    /// Seconds both ⌘ keys must stay down.
    public var exitHold: TimeInterval
    /// When both went down, or nil while they aren't.
    public private(set) var since: TimeInterval?

    public init(exitHold: TimeInterval) {
        self.exitHold = exitHold
    }

    /// The timeouts mac-utils allows: the keyboard always comes back within ten minutes.
    public static let timeoutRange: ClosedRange<Double> = 5 ... 600

    /// Both ⌘ keys down, from a flagsChanged event's raw CGEventFlags: the device-dependent
    /// bits NX_DEVICELCMDKEYMASK (0x08) and NX_DEVICERCMDKEYMASK (0x10).
    public static func bothCommandKeys(_ rawFlags: UInt64) -> Bool {
        rawFlags & 0x08 != 0 && rawFlags & 0x10 != 0
    }

    /// Call with every flagsChanged event the cleaner swallows.
    public mutating func flagsChanged(_ rawFlags: UInt64, at time: TimeInterval) {
        if Self.bothCommandKeys(rawFlags) {
            if since == nil { since = time }
        } else {
            since = nil
        }
    }

    /// 0 while both ⌘ keys aren't down, rising to 1 once they've been held for `exitHold`.
    public func progress(at time: TimeInterval) -> Double {
        guard let since else { return 0 }
        guard exitHold > 0 else { return 1 }
        return min(1, max(0, (time - since) / exitHold))
    }

    public func isUnlocked(at time: TimeInterval) -> Bool { progress(at: time) >= 1 }

    /// "1:05": the countdown the overlay shows, rounded up so it reads 0:00 only at the end.
    public static func countdown(_ seconds: Double) -> String {
        let t = Int(max(0, seconds).rounded(.up))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
