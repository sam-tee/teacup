import TeaKit
import TeaWMCore

/// The window manager's macOS layer. A stub until roadmap step 3: it has a name and nothing
/// else, so the three apps can be wired up and tested before any window is touched.
@MainActor
public final class WMModule: TeaModule {
    public let id = ModuleID.wm
    public let displayName = "Window manager"

    /// Held only to prove the TeaWM → TeaWMCore dependency builds.
    private var model = WMModel()

    public init() {}

    public func start() {}
    public func stop() {}
}
