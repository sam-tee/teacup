import Foundation

// Pure: Foundation only. Ported from mac-utils' MacUtilsCore/Scroll.swift.

/// Where a scroll event came from, guessed from its phase fields.
public enum ScrollSource: Equatable, Sendable {
    case mouse, trackpad

    /// Trackpads (and the Magic Mouse) send gesture phases, momentum phases and a
    /// scroll count; a wheel sends none of them. The same heuristic as Mos and
    /// UnnaturalScrollWheels' alternate mode. Unlike the "continuous" flag, it isn't
    /// fooled by mice with high-resolution wheels.
    ///
    /// Logitech's drivers smooth the wheel by posting phased events of their own, which
    /// look like a trackpad's. Like Mos, anything posted by one of them counts as a mouse:
    /// `postedByMouseDriver` says whether the posting process is one (see `isMouseDriver`).
    public static func classify(scrollPhase: Int64, momentumPhase: Int64, scrollCount: Int64,
                                postedByMouseDriver: Bool = false) -> ScrollSource
    {
        let phased = scrollPhase != 0 || momentumPhase != 0 || scrollCount != 0
        return phased && !postedByMouseDriver ? .trackpad : .mouse
    }

    /// Executables that post smoothed scroll events for a mouse: Logitech Options
    /// (`com.logitech.manager.daemon`, the one Mos checks) and Logi Options+.
    public static let mouseDriverExecutables: Set<String> = ["LogiMgrDaemon", "logioptionsplus_agent"]

    /// Whether the executable at `path` is one of `mouseDriverExecutables`.
    public static func isMouseDriver(executablePath path: String) -> Bool {
        guard let name = path.split(separator: "/").last else { return false }
        return mouseDriverExecutables.contains(String(name))
    }
}
