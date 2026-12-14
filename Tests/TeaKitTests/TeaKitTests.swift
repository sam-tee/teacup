import Foundation
import TeaKit
import Testing

@Suite struct ConflictTests {
    private func conflicts(_ app: AppSpec, _ running: [String]) -> [Conflict] {
        findConflicts(for: app, ownPID: 1, running: running.enumerated().map { (bundleID: $1, pid: Int32($0 + 100)) })
    }

    @Test func splitAppsRunSideBySide() {
        #expect(conflicts(.teaWM, ["party.samtee.TeaUtils"]).isEmpty)
        #expect(conflicts(.teaUtils, ["party.samtee.TeaWM"]).isEmpty)
    }

    @Test func combinedAppConflictsWithEitherSplitApp() {
        #expect(conflicts(.teacup, ["party.samtee.TeaWM"]).map(\.shared) == [[.wm]])
        #expect(conflicts(.teacup, ["party.samtee.TeaUtils"]).map(\.shared) == [[.utils]])
        #expect(conflicts(.teaWM, ["party.samtee.Teacup"]).map(\.shared) == [[.wm]])
        #expect(conflicts(.teaUtils, ["party.samtee.Teacup"]).map(\.shared) == [[.utils]])
    }

    @Test func devBuildsCountAsTheSameApp() {
        #expect(conflicts(.teaWM, ["party.samtee.TeaWM.dev"]).count == 1)
        #expect(conflicts(.teacup, ["party.samtee.TeaWM.dev", "party.samtee.TeaUtils"]).count == 2)
        #expect(conflicts(.teaUtils, ["party.samtee.TeaWM.dev"]).isEmpty)
    }

    @Test func ignoresItselfAndUnknownApps() {
        let running = [(bundleID: "party.samtee.TeaWM", pid: Int32(42)), (bundleID: "party.samtee.MacUtils", pid: 43)]
        #expect(findConflicts(for: .teaWM, ownPID: 42, running: running).isEmpty)
    }

    @Test func describesTheConflict() {
        let c = conflicts(.teacup, ["party.samtee.TeaWM.dev"])
        #expect(c.first?.description == "TeaWM Dev (pid 100) already provides wm")
    }

    @Test func everyBundleIDMapsBack() {
        for app in AppSpec.all {
            for id in app.bundleIDs { #expect(AppSpec.forBundleID(id) == app) }
        }
        #expect(AppSpec.forBundleID("party.samtee.Teacup.devx") == nil)
    }
}

/// Which app runs `[keybinds]` when the split pair shares a config (design 2.4).
@Suite struct KeybindsRunnerTests {
    private func runner(_ app: AppSpec, own: String, _ running: [String]) -> RunningTeaApp? {
        keybindsRunner(for: app, ownBundleID: own, ownPID: 1,
                       running: running.enumerated().map { (bundleID: $1, pid: Int32($0 + 100)) })
    }

    @Test func utilsAppsRunThemAlways() {
        #expect(runner(.teaUtils, own: "party.samtee.TeaUtils", ["party.samtee.TeaWM"]) == nil)
        #expect(runner(.teacup, own: "party.samtee.Teacup", []) == nil)
    }

    @Test func teaWMDefersToTeaUtils() {
        let r = runner(.teaWM, own: "party.samtee.TeaWM", ["party.samtee.MacUtils", "party.samtee.TeaUtils"])
        #expect(r?.app == .teaUtils)
        #expect(r?.description == "TeaUtils (pid 101)")
        #expect(runner(.teaWM, own: "party.samtee.TeaWM.dev", ["party.samtee.TeaUtils.dev"])?.description == "TeaUtils Dev (pid 100)")
    }

    @Test func aLoneTeaWMRunsThem() {
        #expect(runner(.teaWM, own: "party.samtee.TeaWM", []) == nil)
        #expect(runner(.teaWM, own: "party.samtee.TeaWM", ["party.samtee.MacUtils"]) == nil)
    }

    /// A dev app reads dev-config.toml, an installed one ~/.config/teacup/config.toml.
    @Test func onlyTheSameKindCounts() {
        #expect(runner(.teaWM, own: "party.samtee.TeaWM.dev", ["party.samtee.TeaUtils"]) == nil)
        #expect(runner(.teaWM, own: "party.samtee.TeaWM", ["party.samtee.TeaUtils.dev"]) == nil)
    }

    @Test func ignoresItself() {
        let running = [(bundleID: "party.samtee.TeaUtils", pid: Int32(1))]
        #expect(keybindsRunner(for: .teaWM, ownBundleID: "party.samtee.TeaWM", ownPID: 1, running: running) == nil)
    }
}

@Suite struct PathTests {
    let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)

    @Test func eachAppHasItsOwnSocket() {
        let env = ["XDG_STATE_HOME": "/tmp/state"]
        #expect(Paths.socket(for: .teacup, env: env, home: home).path == "/tmp/state/teacup/ctl.sock")
        #expect(Paths.socket(for: .teaWM, env: env, home: home).path == "/tmp/state/tea-wm/ctl.sock")
        #expect(Paths.socket(for: .teaUtils, env: env, home: home).path == "/tmp/state/tea-utils/ctl.sock")
    }

    @Test func relativeXDGPathsAreIgnored() {
        #expect(Paths.socket(for: .teaWM, env: ["XDG_STATE_HOME": ".cache"], home: home).path
            == "/Users/test/.local/state/tea-wm/ctl.sock")
        #expect(Paths.socket(for: .teaWM, env: [:], home: home).path
            == "/Users/test/.local/state/tea-wm/ctl.sock")
    }

    /// One data directory for all three apps, so the clipboard history survives a switch
    /// between them; the dev run points it at the checkout's .cache/.
    @Test func dataIsShared() {
        #expect(Paths.dataDir(env: [:], home: home).path == "/Users/test/.local/share/teacup")
        #expect(Paths.dataDir(env: ["XDG_DATA_HOME": "/repo/.cache"], home: home).path == "/repo/.cache/teacup")
        #expect(Paths.dataDir(env: ["XDG_DATA_HOME": "rel"], home: home).path == "/Users/test/.local/share/teacup")
    }
}

/// Ported from mac-utils' ArgsTests: the scanner module commands (`clip`) use.
@Suite struct ArgsScannerTests {
    @Test func scans() throws {
        var a = try Args(["--format", "rgb", "-n", "5", "--no-copy", "x", "--at=1,2"],
                         valued: ["--format", "--count"], aliases: ["-n": "--count"])
        let format = a.value("--format"), at = a.value("--at"), count = a.value("--count")
        let noCopy = a.flag("--no-copy")
        #expect(format == "rgb")
        #expect(at == "1,2")
        #expect(count == "5")
        #expect(noCopy)
        #expect(a.positionals == ["x"])
        try a.finish()
    }

    @Test func aliasesAndUnknown() throws {
        var a = try Args(["-f", "hsl", "--bogus"], valued: ["--format"], aliases: ["-f": "--format"])
        let format = a.value("--format")
        #expect(format == "hsl")
        #expect(throws: ArgsError.self) { try a.finish() }
    }

    @Test func trailingFlagAfterPositionals() throws {
        var a = try Args(["select", "12", "--paste"], valued: ["--count"], aliases: ["-n": "--count"])
        let paste = a.flag("--paste")
        #expect(paste)
        #expect(a.positionals == ["select", "12"])
        try a.finish()
    }

    @Test func doubleDashEndsOptionsAndValuesAreRequired() throws {
        let b = try Args(["--", "-n", "x"], valued: ["--count"], aliases: ["-n": "--count"])
        #expect(b.positionals == ["-n", "x"])
        #expect(throws: ArgsError.self) { try Args(["--count"], valued: ["--count"]) }
    }
}

@Suite struct ArgsTests {
    @Test func takesConfigOffTheFront() throws {
        let (url, rest) = try splitConfigOption(["--config", "dev-config.toml", "status"], cwd: "/repo")
        #expect(url?.path == "/repo/dev-config.toml")
        #expect(rest == ["status"])
        let (url2, rest2) = try splitConfigOption(["--config=/abs.toml"], cwd: "/repo")
        #expect(url2?.path == "/abs.toml")
        #expect(rest2.isEmpty)
    }

    @Test func configNeedsAFile() {
        #expect(throws: ArgsError.self) { try splitConfigOption(["--config"]) }
        #expect(throws: ArgsError.self) { try splitConfigOption(["--config="]) }
    }

    @Test func dropsLaunchServicesArguments() {
        #expect(dropSystemArguments(["-psn_0_12345", "status"]) == ["status"])
    }
}
