/// The pure layout model (design 2.3): workspaces, columns and windows as value types, driven
/// as `(state, event or command) → (new state, [effect])`. Empty until roadmap step 3.
///
/// This target must not import AppKit, ApplicationServices, Cocoa, Carbon or another teacup
/// module: scripts/check-imports.sh fails the build otherwise. Foundation (and with it the
/// CoreGraphics geometry types) is fine.
public struct WMModel: Equatable, Sendable {
    /// Fixed numbered workspaces 1–9 (design 3.5).
    public static let workspaceCount = 9

    public init() {}
}
