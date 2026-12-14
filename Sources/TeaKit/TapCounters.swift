import Foundation
import os

/// Health counters for an event tap, for `status`. Adapted from mac-utils. Public so a module
/// with its own tap (Caps Lock, the keyboard cleaner) reports it the same way.
///
/// Written from the tap's callback (a few stores under an unfair lock: no allocation, no
/// logging), read from the main thread.
///
/// The latency `CGGetEventTapList` reports is no use here: it works out as the time since the
/// tap last saw an event of a type in its mask. "last event … ago" shows that figure instead.
public final class TapCounters: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var events: UInt64 = 0
        public var swallowed: UInt64 = 0
        public var timeouts: UInt64 = 0
        public var userInputDisables: UInt64 = 0
        /// Re-enabled or rebuilt by the periodic health check, not the callback.
        public var healthReenables: UInt64 = 0
        public var maxCallbackNs: UInt64 = 0
        /// `now()` at the end of the last callback, or 0 if none yet.
        public var lastEventNs: UInt64 = 0
        public var lastDisableNs: UInt64 = 0

        public var disables: UInt64 { timeouts + userInputDisables }
        public var reenables: UInt64 { disables + healthReenables }
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    public init() {}

    /// Monotonic nanoseconds, counting time asleep too so "ago" stays right across sleep.
    public static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

    /// Call at the end of a callback that handled an event, with `now()` from its start.
    public func handled(since start: UInt64, swallowed: Bool) {
        let end = Self.now()
        state.withLock { s in
            s.events &+= 1
            if swallowed { s.swallowed &+= 1 }
            s.lastEventNs = end
            s.maxCallbackNs = max(s.maxCallbackNs, end &- start)
        }
    }

    /// Call when the tap receives `tapDisabledByTimeout` or `tapDisabledByUserInput`.
    public func disabled(byTimeout: Bool) {
        let now = Self.now()
        state.withLock { s in
            if byTimeout { s.timeouts &+= 1 } else { s.userInputDisables &+= 1 }
            s.lastDisableNs = now
        }
    }

    public func reenabledByHealthCheck() {
        state.withLock { $0.healthReenables &+= 1 }
    }

    public var snapshot: Snapshot { state.withLock { $0 } }

    static func ago(_ ns: UInt64) -> String {
        let s = ns / 1_000_000_000
        switch s {
        case ..<120: return "\(s) s"
        case ..<7200: return "\(s / 60) min"
        default: return "\(s / 3600) h"
        }
    }

    /// Logs disables since the last call (from the periodic check, never the callback).
    /// `reported` is the caller's running total; `name` says which tap, e.g. "caps lock".
    public func logNewDisables(_ name: String = "input", reported: inout UInt64) {
        let s = snapshot
        guard s.disables > reported else { return }
        let new = s.disables - reported
        inputLog.warning("\(name, privacy: .public) tap was disabled \(new) time(s) since the last check (total: \(s.timeouts) by timeout, \(s.userInputDisables) by user input); it re-enables itself")
        reported = s.disables
    }

    /// One `status` line: "enabled, 812 events, 3 swallowed, 0 re-enables, slowest 41 µs,
    /// last event 2 s ago".
    public func describe(_ state: String) -> String {
        let s = snapshot
        var out = "\(state), \(s.events) events, \(s.swallowed) swallowed, \(s.reenables) re-enable\(s.reenables == 1 ? "" : "s")"
        if s.reenables > 0 { out += " (\(s.timeouts) after timeouts, \(s.userInputDisables) after user input)" }
        if s.events > 0 {
            let us = s.maxCallbackNs / 1000
            out += ", slowest " + (us < 1000 ? "\(us) µs" : String(format: "%.1f ms", Double(us) / 1000))
            out += ", last event \(Self.ago(Self.now() &- s.lastEventNs)) ago"
        }
        return out
    }
}
