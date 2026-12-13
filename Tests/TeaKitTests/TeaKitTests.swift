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
