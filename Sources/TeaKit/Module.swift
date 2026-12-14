import AppKit

/// A feature set an app is built from (the window manager, the utilities). An executable target
/// creates the modules it contains and hands them to `TeaApp.main`; that list is the only thing
/// that differs between the three apps.
///
/// Modules live on the main actor: the menubar, the socket handler and AppKit all run there,
/// and anything slow (AX calls, event taps) gets its own thread inside the module.
///
/// `init` must have no side effects: the CLI creates the modules just to read their
/// `configSections` and `commands`, for `config check` (which nix runs at build time) and
/// `help`.
@MainActor
public protocol TeaModule: AnyObject {
    var id: ModuleID { get }
    /// Shown in the menu and in `status`, e.g. "Window manager".
    var displayName: String { get }
    /// The config sections this module owns and validates. Their names must be listed for
    /// this module in `ModuleID.configSections`, so apps without it know to skip them.
    var configSections: [ConfigSection] { get }
    /// Top-level CLI commands, e.g. `wm`. Their names must be listed for this module in
    /// `ModuleID.commands`, so apps without it can point to one that has it.
    var commands: [ModuleCommand] { get }
    /// Called with every config that comes into force: once before `start`, then after each
    /// reload that passes. Register key bindings here; the registrar is turned into the input
    /// centre's new table, swapped in whole once every module has had its turn.
    func apply(_ config: TeaConfig, bindings: inout BindingRegistrar)
    /// Called once the app has passed its start-up checks.
    func start(host: TeaHost)
    /// Called on quit. Must undo anything visible outside the app (parked windows, key mappings).
    func stop()
    /// The module's section of the menubar menu, rebuilt each time the menu opens. TeaKit adds
    /// the header.
    func menuItems() -> [NSMenuItem]
    /// The module's sections of the menubar menu, in order, rebuilt each time the menu opens;
    /// TeaKit adds each header. By default one, `displayName`, holding `menuItems()`.
    func menuSections() -> [MenuSection]
    /// Extra lines for `status`, e.g. `workspaces: 1 2 [3]`.
    func statusLines() -> [String]
}

public extension TeaModule {
    var configSections: [ConfigSection] { [] }
    var commands: [ModuleCommand] { [] }
    func apply(_ config: TeaConfig, bindings: inout BindingRegistrar) {}
    func menuItems() -> [NSMenuItem] { [] }
    func menuSections() -> [MenuSection] { [MenuSection(title: displayName, items: menuItems())] }
    func statusLines() -> [String] { [] }
}

/// One section of the menubar menu: a header, then its items. A module with more than one
/// (the utilities and their clipboard history) returns them from `menuSections`.
@MainActor
public struct MenuSection {
    public let title: String
    public let items: [NSMenuItem]

    public init(title: String, items: [NSMenuItem]) {
        self.title = title
        self.items = items
    }
}

/// A top-level CLI command a module adds, e.g. `wm` for `tea-wm wm focus left`. Runs on the
/// main actor in the app; `args` excludes the command's own name.
public struct ModuleCommand: Sendable {
    public let name: String
    /// One line for `help`.
    public let summary: String
    public let run: @MainActor @Sendable (_ args: [String]) async -> IPCResponse

    public init(name: String, summary: String, run: @escaping @MainActor @Sendable ([String]) async -> IPCResponse) {
        self.name = name
        self.summary = summary
        self.run = run
    }
}

/// What TeaKit gives a module when it starts: the input centre to subscribe to gestures and
/// scrolling, the warnings registry, and the config in force.
@MainActor
public final class TeaHost {
    public let input: InputCentre
    public let warnings: WarningCentre
    /// This app's own state directory (`$XDG_STATE_HOME/<cli>`), already created, owner-only.
    /// Modules keep their files here, e.g. the WM's `wm-layout.json`.
    public let stateDirectory: URL
    /// `$XDG_DATA_HOME/teacup` (`Paths.dataDir`), shared by the three apps; not created until
    /// a module writes there. The clipboard history lives here.
    public let dataDirectory: URL
    private let store: ConfigStore
    private let rebuild: () -> Void
    private let setTitle: (String?) -> Void
    private let setSteaming: (Bool) -> Void

    init(input: InputCentre, warnings: WarningCentre, store: ConfigStore, stateDirectory: URL, dataDirectory: URL,
         rebuildBindings: @escaping () -> Void, setStatusTitle: @escaping (String?) -> Void,
         setStatusSteaming: @escaping (Bool) -> Void) {
        self.input = input
        self.warnings = warnings
        self.store = store
        self.stateDirectory = stateDirectory
        self.dataDirectory = dataDirectory
        self.rebuild = rebuildBindings
        self.setTitle = setStatusTitle
        self.setSteaming = setStatusSteaming
    }

    public var config: TeaConfig { store.config }

    /// Runs every module's `apply` again with the config in force and swaps in the new binding
    /// table. For a module whose bindings depend on runtime state (the WM switched off from the
    /// menu must stop swallowing its keys) rather than only on the config.
    public func rebuildBindings() { rebuild() }

    /// Short text next to the menubar icon (the WM's workspace number), or nil for the icon
    /// alone. Last caller wins; only one module should use it.
    public func setStatusTitle(_ text: String?) { setTitle(text) }

    /// Steam rising from the menubar cup (sleep suspend is on). Last caller wins; only one
    /// module should use it.
    public func setStatusSteaming(_ on: Bool) { setSteaming(on) }
}

/// The module checks `TeaApp.main` and the CLI both make: the executable's modules must match
/// AppSpec's table, and their sections and commands the static tables in `ModuleID`, or the
/// no-double-running check and the "use another app" messages would be wrong.
@MainActor
func checkModules(_ modules: [TeaModule], against spec: AppSpec) {
    precondition(Set(modules.map(\.id)) == spec.modules,
                 "\(spec.name): modules \(modules.map(\.id)) don't match AppSpec \(spec.modules.sorted())")
    for m in modules {
        let sections = Set(m.configSections.map(\.name))
        precondition(sections.isSubset(of: ModuleID.configSections[m.id] ?? []),
                     "\(m.id): config sections \(sections.sorted()) aren't all in ModuleID.configSections")
        precondition(m.configSections.allSatisfy { $0.module == m.id }, "\(m.id): a config section names another owner")
        let commands = Set(m.commands.map(\.name))
        precondition(commands.isSubset(of: ModuleID.commands[m.id] ?? []),
                     "\(m.id): commands \(commands.sorted()) aren't all in ModuleID.commands")
    }
}

@MainActor
func configSchema(for spec: AppSpec, modules: [TeaModule]) -> ConfigSchema {
    ConfigSchema(modules: spec.modules, sections: modules.flatMap(\.configSections))
}
