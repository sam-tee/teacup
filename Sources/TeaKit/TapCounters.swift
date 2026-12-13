import Foundation
import os

/// Health counters for the input tap, for `status`. Adapted from mac-utils.
///
/// Written from the tap's callback (a few stores under an unfair lock: no allocation, no
/// logging), read from the main thread.
///
/// The latency `CGGetEventTapList` reports is no use here: it works out as the time since the
/// tap last saw an event of a type in its mask. "last event … ago" shows that figure instead.
final class TapCounters: @unchecked Sendable {
    struct Snapshot {
        var events: UInt64 = 0
        var swallowed: UInt64 = 0
        var timeouts: UInt64 = 0
        var userInputDisables: UInt64 = 0
        /// Re-enabled or rebuilt by the periodic health check, not the callback.
        var healthReenables: UInt64 = 0
        var maxCallbackNs: UInt64 = 0
        /// `now()` at the end of the last callback, or 0 if none yet.
        var lastEventNs: UInt64 = 0
        var lastDisableNs: UInt64 = 0

        var disables: UInt64 { timeouts + userInputDisables }
        var reenables: UInt64 { disables + healthReenables }
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    /// Monotonic nanoseconds, counting time asleep too so "ago" stays right across sleep.
    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

    /// Call at the end of a callback that handled an event, with `now()` from its start.
    func handled(since start: UInt64, swallowed: Bool) {
        let end = Self.now()
        state.withLock { s in
            s.events &+= 1
            if swallowed { s.swallowed &+= 1 }
            s.lastEventNs = end
            s.maxCallbackNs = max(s.maxCallbackNs, end &- start)
        }
    }

    /// Call when the tap receives `tapDisabledByTimeout` or `tapDisabledByUserInput`.
    func disabled(byTimeout: Bool) {
        let now = Self.now()
        state.withLock { s in
            if byTimeout { s.timeouts &+= 1 } else { s.userInputDisables &+= 1 }
            s.lastDisableNs = now
        }
    }

    func reenabledByHealthCheck() {
        state.withLock { $0.healthReenables &+= 1 }
    }

    var snapshot: Snapshot { state.withLock { $0 } }

    static func ago(_ ns: UInt64) -> String {
        let s = ns / 1_000_000_000
        switch s {
        case ..<120: return "\(s) s"
        case ..<7200: return "\(s / 60) min"
        default: return "\(s / 3600) h"
        }
    }

    /// Logs disables since the last call (from the periodic check, never the callback).
    /// `reported` is the caller's running total.
    func logNewDisables(reported: inout UInt64) {
        let s = snapshot
        guard s.disables > reported else { return }
        let new = s.disables - reported
        inputLog.warning("input tap was disabled \(new) time(s) since the last check (total: \(s.timeouts) by timeout, \(s.userInputDisables) by user input); it re-enables itself")
        reported = s.disables
    }
}
