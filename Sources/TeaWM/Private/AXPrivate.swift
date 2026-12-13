import ApplicationServices

// Every private API teacup uses lives in this directory (design 2.5), so there is one place
// to look when a macOS update breaks something. No SkyLight yet: the window-server lists come
// from the public CGWindowListCopyWindowInfo.

/// AX element → CGWindowID. Undocumented but used by every macOS window manager (yabai,
/// AeroSpace, Amethyst, Paneru); there is no public way to tie an AX window to the window
/// server's ID, and the ID is what the core and the saved layout know windows by.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXPrivate {
    /// The window's CGWindowID, or nil if the element isn't a window (or is already gone).
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}
