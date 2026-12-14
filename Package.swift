// swift-tools-version:6.0
import PackageDescription

// Module boundaries (design 2.1). The compiler enforces them: build with
// `--explicit-target-dependency-import-check error` (nix/package.nix does) and an import of a
// target that isn't listed below fails. scripts/check-imports.sh covers what SwiftPM can't
// see, such as TeaWMCore importing AppKit.
let package = Package(
    name: "Teacup",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Teacup", targets: ["Teacup"]),
        .executable(name: "TeaWMApp", targets: ["TeaWMApp"]),
        .executable(name: "TeaUtilsApp", targets: ["TeaUtilsApp"]),
    ],
    targets: [
        // Shared foundation: app shell, menubar, control socket, CLI. No features of its own.
        .target(name: "TeaKit"),
        // Pure layout model: value types only, no AppKit or AX, so it can be tested exhaustively.
        .target(name: "TeaWMCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // The window manager's macOS layer. Must never depend on TeaUtils.
        .target(name: "TeaWM", dependencies: ["TeaKit", "TeaWMCore"]),
        // The utilities' pure logic: Caps Lock tap-hold, key mapping edits, scroll sources, the
        // cleaner's unlock, the clipboard history's search and rules. Foundation only, so it is
        // tested without permissions.
        .target(name: "TeaUtilsCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        // The utilities. Must never depend on TeaWM.
        .target(name: "TeaUtils", dependencies: ["TeaKit", "TeaUtilsCore"]),

        // Three thin executables, one per app (design 2.4). Each only lists its modules.
        .executableTarget(name: "Teacup", dependencies: ["TeaKit", "TeaWM", "TeaUtils"]),
        .executableTarget(name: "TeaWMApp", dependencies: ["TeaKit", "TeaWM"]),
        .executableTarget(name: "TeaUtilsApp", dependencies: ["TeaKit", "TeaUtils"]),

        .testTarget(name: "TeaKitTests", dependencies: ["TeaKit"]),
        .testTarget(name: "TeaWMCoreTests", dependencies: ["TeaWMCore"], swiftSettings: [.swiftLanguageMode(.v6)]),
        // The adapter's pure parts: the [wm] config section, bindings, gesture directions.
        // Nothing here touches AX or the window server, so it runs in the nix sandbox.
        .testTarget(name: "TeaWMTests", dependencies: ["TeaWM", "TeaKit", "TeaWMCore"]),
        // The utilities' pure core and config sections, and the clipboard's database (in
        // temporary directories). No event taps, HID writes or pasteboard.
        .testTarget(name: "TeaUtilsTests", dependencies: ["TeaUtils", "TeaKit", "TeaUtilsCore"]),
        // The config as Teacup.app reads it, both modules at once: clashes between their keys.
        .testTarget(name: "TeacupTests", dependencies: ["TeaKit", "TeaWM", "TeaUtils"]),
    ],
    // Swift 5 mode outside the pure core: event tap and AX callbacks run on their own threads
    // and C callbacks, which strict concurrency checking can't follow.
    swiftLanguageModes: [.v5]
)
