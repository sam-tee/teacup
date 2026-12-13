import TeaKit
import TeaWMCore

/// The window manager's macOS layer. A stub until roadmap step 3: it has a name, owns its
/// config section and CLI command, and does nothing else, so the three apps can be wired up
/// and tested before any window is touched.
@MainActor
public final class WMModule: TeaModule {
    public let id = ModuleID.wm
    public let displayName = "Window manager"

    /// Held only to prove the TeaWM → TeaWMCore dependency builds.
    private var model = WMModel()

    public init() {}

    /// Freeform until step 3 gives the WM its settings: anything under `[wm]` is accepted, so
    /// a config written for later steps already passes `config check`.
    public var configSections: [ConfigSection] {
        [.freeform("wm", module: .wm, note: "Window manager settings arrive in roadmap step 3; anything here is accepted until then.")]
    }

    public var commands: [ModuleCommand] {
        [ModuleCommand(name: "wm", summary: "window manager commands (roadmap step 3)") { _ in
            .fail("wm: no window manager commands yet (roadmap step 3)", code: 2)
        }]
    }

    public func start(host: TeaHost) {}
    public func stop() {}
}
