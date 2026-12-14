import Darwin
import os
import TeaKit
import TeaUtilsCore

/// Reverse mouse scroll (mac-utils' ScrollReverser): mouse wheels scroll the other way to
/// macOS's Natural scrolling setting, and trackpads stay as they are.
///
/// It doesn't have a tap of its own: it hands the input centre a rewriter that runs in the
/// session tap, after every HID tap. So the window manager's `super` + scroll and swipe
/// scrolling (HID tap) are swallowed before anything is reversed, and the WM always sees
/// deltas as macOS made them, in either app layout (design 2.2).
final class ScrollReverser: Sendable {
    private let reversed = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// Events flipped since the app started, for `status`.
    var count: UInt64 { reversed.withLock { $0 } }

    /// Runs on the session tap's thread for every scroll event.
    var rewriter: ScrollRewriter {
        { [self] info in
            var source = ScrollSource.classify(scrollPhase: info.scrollPhase, momentumPhase: info.momentumPhase,
                                               scrollCount: info.scrollCount)
            // Only phased events posted by a process (hardware events have pid 0) need the
            // driver check, so the path lookup stays off the common path.
            if source == .trackpad, Self.isPostedByMouseDriver(info.sourcePID) {
                source = ScrollSource.classify(scrollPhase: info.scrollPhase, momentumPhase: info.momentumPhase,
                                               scrollCount: info.scrollCount, postedByMouseDriver: true)
            }
            guard source == .mouse else { return [] }
            reversed.withLock { $0 &+= 1 }
            return .both
        }
    }

    /// Whether a process like Logi Options+ posted the event (see `ScrollSource.isMouseDriver`).
    /// One syscall; there's no cache, so a restarted driver or a reused pid can't go stale.
    private static func isPostedByMouseDriver(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        // A temporary (stack) buffer rather than a fresh heap array on every event.
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in // PROC_PIDPATHINFO_MAXSIZE
            guard let base = buffer.baseAddress, proc_pidpath(pid, base, UInt32(buffer.count)) > 0 else { return false }
            return ScrollSource.isMouseDriver(executablePath: String(cString: base))
        }
    }
}
