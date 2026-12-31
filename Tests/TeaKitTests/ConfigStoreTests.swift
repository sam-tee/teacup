import Foundation
@testable import TeaKit
import Testing

private func scratchDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "teacup-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Waits for `condition` for up to 10 seconds: long enough for a loaded machine.
@MainActor
private func eventually(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0 ..< 200 {
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}

@MainActor
@Suite struct ConfigStoreTests {
    private let schema = ConfigSchema(modules: [], sections: [])
    private let keybind = "[keybinds]\nctrl-alt-t = \"true\"\n"

    /// A first launch: no config, and no directory to watch for one.
    @Test func aConfigSavedInADirectoryThatDidNotExistIsPickedUp() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "config/teacup/config.toml")
        let store = ConfigStore(schema: schema, url: url)
        store.start()
        #expect(store.fileMissing)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Later than the reload the new directory causes, as when you make it and then edit.
        try await Task.sleep(for: .milliseconds(600))
        try Data(keybind.utf8).write(to: url)
        #expect(try await eventually { store.config.keybinds.count == 1 })
        #expect(!store.fileMissing)
    }

    @Test func aReadProblemGoesOnceTheFileReadsAgain() throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "config.toml")
        try Data(keybind.utf8).write(to: url)
        let store = ConfigStore(schema: schema, url: url)
        store.reload(force: true)
        #expect(store.problems.isEmpty)
        try Data([0xFF, 0xFE, 0x00]).write(to: url) // not UTF-8
        store.reload(force: false)
        #expect(store.problems.count == 1)
        #expect(store.config.keybinds.count == 1)
        try Data(keybind.utf8).write(to: url)
        store.reload(force: false)
        #expect(store.problems.isEmpty)
        #expect(store.config.keybinds.count == 1)
    }
}

@MainActor
@Suite struct KeybindRunnerTests {
    /// `daemon &`: the shell goes at once, and what it left running still has the pipe.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory())))
    func whatACommandLeavesRunningCanStillPrint() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let done = dir.appending(path: "done").path
        let combo = try KeyCombo.parse("ctrl-alt-t").get()
        KeybindRunner.run(Keybind(name: "ctrl-alt-t", combo: combo,
                                  command: "(sleep 0.5; echo one; sleep 0.2; echo two; echo > '\(done)') &"))
        #expect(try await eventually { FileManager.default.fileExists(atPath: done) })
    }
}
