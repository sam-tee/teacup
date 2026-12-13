// swift-tools-version:6.0
import PackageDescription

// Throwaway test programs for roadmap step 1 (see docs/spikes.md). A separate package so the
// apps never depend on them; delete this directory once the answers are in.
let package = Package(
    name: "TeacupSpikes",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "spike"),
    ],
    swiftLanguageModes: [.v5]
)
