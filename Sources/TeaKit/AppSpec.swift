import Foundation

// Pure: Foundation only.

/// A feature module's identity. TeaKit knows the IDs (it has to, to stop two apps running the
/// same module) but nothing else about the modules themselves.
public struct ModuleID: RawRepresentable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let wm = ModuleID(rawValue: "wm")
    public static let utils = ModuleID(rawValue: "utils")

    public var description: String { rawValue }
    public static func < (a: ModuleID, b: ModuleID) -> Bool { a.rawValue < b.rawValue }

    /// Every module's top-level CLI commands, including modules this binary wasn't built with,
    /// so the error for a missing one can say which app to use instead. A module's own
    /// `TeaModule.commands` must stay within its entry (checked at start-up).
    public static let commands: [ModuleID: Set<String>] = [
        .wm: ["wm"],
        .utils: ["clip", "clipboard", "colour", "color", "suspend", "scroll", "clean", "cleaner", "caps-lock"],
    ]

    /// Every module's top-level config sections, for the same reason: TeaWM.app has to know
    /// that `[clipboard]` is TeaUtils' and not a typo. A module's `configSections` must stay
    /// within its entry (checked at start-up).
    public static let configSections: [ModuleID: Set<String>] = [
        .wm: ["wm"],
        .utils: ["clipboard", "caps_lock", "scroll", "colour", "suspend", "cleaner"],
    ]

    public static func owning(command: String) -> ModuleID? {
        commands.first { $0.value.contains(command) }?.key
    }

    public static func owning(section: String) -> ModuleID? {
        configSections.first { $0.value.contains(section) }?.key
    }
}

/// One of the three apps the repo builds (design 2.4).
public struct AppSpec: Hashable, Sendable {
    /// Bundle and executable name, e.g. `TeaWM`.
    public let name: String
    /// Name of the CLI symlink, e.g. `tea-wm`. Also names the state directory, so each app gets
    /// its own socket; the dev builds are kept apart by their XDG directories instead.
    public let cliName: String
    /// Bundle ID of the installed app. The dev build adds `.dev`.
    public let bundleID: String
    public let modules: Set<ModuleID>

    public static let teacup = AppSpec(name: "Teacup", cliName: "teacup", bundleID: "party.samtee.Teacup", modules: [.wm, .utils])
    public static let teaWM = AppSpec(name: "TeaWM", cliName: "tea-wm", bundleID: "party.samtee.TeaWM", modules: [.wm])
    public static let teaUtils = AppSpec(name: "TeaUtils", cliName: "tea-utils", bundleID: "party.samtee.TeaUtils", modules: [.utils])

    public static let all: [AppSpec] = [.teacup, .teaWM, .teaUtils]

    public static let devSuffix = ".dev"

    /// The bundle IDs this app can run under: installed and dev.
    public var bundleIDs: [String] { [bundleID, bundleID + Self.devSuffix] }

    /// The app a bundle ID belongs to, dev builds included.
    public static func forBundleID(_ id: String) -> AppSpec? {
        all.first { $0.bundleIDs.contains(id) }
    }
}

/// Another running teacup app that provides a module this one also provides.
public struct Conflict: Equatable, Sendable, CustomStringConvertible {
    public let bundleID: String
    public let pid: Int32
    public let app: AppSpec
    public let shared: Set<ModuleID>

    public var description: String {
        let dev = bundleID.hasSuffix(AppSpec.devSuffix) ? " Dev" : ""
        return "\(app.name)\(dev) (pid \(pid)) already provides \(shared.sorted().map(\.rawValue).joined(separator: ", "))"
    }
}

/// The no-double-running rule (design 2.4): an app refuses to start if any other running
/// teacup app, installed or dev, shares one of its modules. TeaWM and TeaUtils can run
/// together; Teacup can't run next to either, nor next to a second copy of itself.
///
/// `running` is every (bundle ID, pid) pair that is alive; unknown bundle IDs and `ownPID`
/// are ignored.
public func findConflicts(for app: AppSpec, ownPID: Int32, running: [(bundleID: String, pid: Int32)]) -> [Conflict] {
    running.compactMap { entry in
        guard entry.pid != ownPID, let other = AppSpec.forBundleID(entry.bundleID) else { return nil }
        let shared = app.modules.intersection(other.modules)
        guard !shared.isEmpty else { return nil }
        return Conflict(bundleID: entry.bundleID, pid: entry.pid, app: other, shared: shared)
    }
}

/// Another running teacup app, for messages: "TeaUtils Dev (pid 123)".
public struct RunningTeaApp: Equatable, Sendable, CustomStringConvertible {
    public let bundleID: String
    public let pid: Int32
    public let app: AppSpec

    public var description: String {
        "\(app.name)\(bundleID.hasSuffix(AppSpec.devSuffix) ? " Dev" : "") (pid \(pid))"
    }
}

/// Which app runs `[keybinds]` when the split pair shares a config (design 2.4): the running
/// app that runs them instead of `app`, or nil if `app` runs them itself.
///
/// An app with the utilities always runs them: launchers are everyday tools, not window
/// management, and `TeaUtils.app` is also used on its own next to another window manager.
/// `TeaWM.app` runs them only while no app with the utilities runs next to it, so a lone
/// `TeaWM.app` still has them, and the pair never registers them twice. Only apps of the same kind count, installed or dev: a dev app
/// reads `dev-config.toml` and an installed one `~/.config/teacup/config.toml`, so their
/// keybinds differ.
public func keybindsRunner(for app: AppSpec, ownBundleID: String, ownPID: Int32,
                           running: [(bundleID: String, pid: Int32)]) -> RunningTeaApp? {
    guard !app.modules.contains(.utils) else { return nil }
    let dev = ownBundleID.hasSuffix(AppSpec.devSuffix)
    return running.lazy.compactMap { entry -> RunningTeaApp? in
        guard entry.pid != ownPID, entry.bundleID.hasSuffix(AppSpec.devSuffix) == dev,
              let other = AppSpec.forBundleID(entry.bundleID), other.modules.contains(.utils)
        else { return nil }
        return RunningTeaApp(bundleID: entry.bundleID, pid: entry.pid, app: other)
    }.first
}
