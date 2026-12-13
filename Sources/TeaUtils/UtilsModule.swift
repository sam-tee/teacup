import TeaKit

/// The utilities from mac-utils. A stub until roadmap step 6: it has a name, owns its config
/// sections and CLI command, and does nothing else.
@MainActor
public final class UtilsModule: TeaModule {
    public let id = ModuleID.utils
    public let displayName = "Utilities"

    public init() {}

    /// Freeform until each utility is rebuilt in step 6: anything in these sections is
    /// accepted, so a config written for later steps already passes `config check`.
    public var configSections: [ConfigSection] {
        ["caps_lock", "clipboard", "cleaner", "colour", "scroll", "suspend"].map {
            .freeform($0, module: .utils, note: "Arrives with the utilities in roadmap step 6; anything here is accepted until then.")
        }
    }

    public var commands: [ModuleCommand] {
        [ModuleCommand(name: "clip", summary: "clipboard history (roadmap step 6)") { _ in
            .fail("clip: no clipboard history yet (roadmap step 6)", code: 2)
        }]
    }

    public func start(host: TeaHost) {}
    public func stop() {}
}
