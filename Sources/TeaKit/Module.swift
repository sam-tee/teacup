import Foundation

/// A feature set an app is built from (the window manager, the utilities). An executable target
/// creates the modules it contains and hands them to `TeaApp.main`; that list is the only thing
/// that differs between the three apps.
///
/// Modules live on the main actor: the menubar, the socket handler and AppKit all run there,
/// and anything slow (AX calls, the event tap) gets its own thread inside the module.
@MainActor
public protocol TeaModule: AnyObject {
    var id: ModuleID { get }
    /// Shown in the menu and in `status`, e.g. "Window manager".
    var displayName: String { get }
    /// Called once the app has passed its start-up checks.
    func start()
    /// Called on quit. Must undo anything visible outside the app (parked windows, key mappings).
    func stop()
}
