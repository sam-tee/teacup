import Foundation

/// A CGWindowID. Unique for the window's lifetime, reused after a reboot (hence `WindowKey`).
public typealias WindowID = UInt32
/// A CGDirectDisplayID, from the adapter.
public typealias ScreenID = UInt32

/// A window's identity across restarts of teacup (design 3.7, 4.9): the window ID plus its
/// process ID, because window IDs are reused after a reboot.
public struct WindowKey: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public var id: WindowID
    public var pid: Int32

    public init(id: WindowID, pid: Int32) {
        self.id = id
        self.pid = pid
    }

    public static func < (a: WindowKey, b: WindowKey) -> Bool {
        (a.id, a.pid) < (b.id, b.pid)
    }

    public var description: String { "\(id)@\(pid)" }
}

/// A display, from the adapter. Both frames are in AX coordinates (top-left origin, y down).
/// The adapter lists the main display (the one with the menu bar, at the origin) first.
public struct Screen: Codable, Equatable, Sendable {
    public var id: ScreenID
    /// The whole display. Slivers and parking are measured against this, because macOS's
    /// "at least 1 pt on screen" rule is about the display, not the visible frame (spike 2).
    public var frame: Rect
    /// `NSScreen.visibleFrame`: the display minus a visible menu bar and Dock. The strip is
    /// laid out in here (design 3.1).
    public var visibleFrame: Rect
    /// `CGDisplayCreateUUIDFromDisplayID`: the same display keeps it across reconnects and
    /// reboots, where its `id` may change. Nil if macOS gave none.
    public var uuid: String?
    /// `NSScreen.localizedName`, for `status` and the CLI only.
    public var name: String
    /// `CGDisplayIsBuiltin`: the laptop's own panel.
    public var isBuiltIn: Bool

    public init(id: ScreenID, frame: Rect, visibleFrame: Rect? = nil, uuid: String? = nil, name: String = "",
                isBuiltIn: Bool = false) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.uuid = uuid
        self.name = name
        self.isBuiltIn = isBuiltIn
    }

    /// How the core remembers a display (design 4.6): its UUID, or its ID without one.
    public var key: String { uuid ?? String(id) }

    /// Same display, same place, same size. Name and UUID don't move a window, so a wake that
    /// reads them differently for a moment changes no target.
    func hasSameGeometry(as other: Screen) -> Bool {
        id == other.id && frame == other.frame && visibleFrame == other.visibleFrame
    }
}

/// A display named in `[wm.pins]` (design 4.6).
public enum DisplayRef: Equatable, Sendable, CustomStringConvertible {
    /// The main display: the one with the menu bar, at the origin.
    case main
    /// The laptop's own panel.
    case builtIn
    /// The first display that isn't built in, preferring one that isn't the main display, so
    /// it means the second monitor on a desktop Mac too.
    case external
    /// A display UUID, as `tw wm displays` prints it.
    case uuid(String)

    public static func parse(_ text: String) -> DisplayRef? {
        let t = text.trimmingCharacters(in: .whitespaces)
        switch t.lowercased() {
        case "main": return .main
        case "built-in", "builtin": return .builtIn
        case "external": return .external
        default:
            return UUID(uuidString: t) != nil ? .uuid(t.uppercased()) : nil
        }
    }

    public var description: String {
        switch self {
        case .main: "main"
        case .builtIn: "built-in"
        case .external: "external"
        case .uuid(let u): u
        }
    }

    /// The display this names among `screens`, if it's connected.
    public func resolve(in screens: [Screen]) -> Screen? {
        switch self {
        case .main: return screens.first
        case .builtIn: return screens.first(where: \.isBuiltIn)
        case .external:
            let main = screens.first?.id
            return Displays.arranged(screens.filter { !$0.isBuiltIn }).min { a, b in
                (a.id == main ? 1 : 0) < (b.id == main ? 1 : 0)
            }
        case .uuid(let u): return screens.first { $0.uuid?.uppercased() == u }
        }
    }
}

/// `mouse_follows_focus` (design 4.3).
public enum MouseFollowsFocus: String, Codable, CaseIterable, Sendable {
    /// Never move the pointer.
    case off
    /// Move it to the focused window's centre, unless it's already inside that window.
    case lazy
    /// Always move it to the centre.
    case always
}

/// `new_column_width` (design 3.2).
public enum NewColumnWidth: Equatable, Sendable {
    /// The hybrid rule: one column is full width, two are both ½, later ones open at ½.
    case auto
    /// Plain niri behaviour: every new column gets this fraction, and nothing is resized.
    case fraction(Double)
}

/// `layout = "tile" | "float"` in a rule.
public enum RuleLayout: String, Codable, CaseIterable, Sendable {
    case tile, float
}

/// `native_fullscreen = "placeholder" | "ignore"` (design 4.4).
public enum NativeFullscreenPolicy: String, Codable, CaseIterable, Sendable {
    /// The column stays in the strip as an empty slot, and focusing it brings the window back.
    case placeholder
    /// The window leaves the strip while fullscreen, like a minimised one.
    case ignore
}

/// One `[[wm.rules]]` entry (design 3.6). Every condition that is set must match. Actions
/// from later rules override earlier ones, field by field, and the built-in picture-in-picture
/// and Bitwarden passkey rules come first, so a user rule can undo them.
public struct WMRule: Equatable, Sendable {
    /// Exact bundle ID.
    public var bundleID: String?
    /// A regular expression (`NSRegularExpression` syntax) searched for anywhere in the
    /// title. Kept as text: `NSRegularExpression` isn't `Sendable`, and rules only run when a
    /// window appears, so compiling then costs nothing worth caching.
    public var titlePattern: String?
    /// An AX subrole, e.g. `AXDialog`. Unset means standard windows only. Setting it is the
    /// only way a non-standard window gets managed at all.
    public var subrole: String?

    public var layout: RuleLayout?
    public var sticky: Bool?
    /// Home workspace, 1…9 (design 3.7). Applied once per window.
    public var workspace: Int?
    public var nativeFullscreen: NativeFullscreenPolicy?

    public init(bundleID: String? = nil, titlePattern: String? = nil, subrole: String? = nil,
                layout: RuleLayout? = nil, sticky: Bool? = nil, workspace: Int? = nil,
                nativeFullscreen: NativeFullscreenPolicy? = nil) {
        self.bundleID = bundleID
        self.titlePattern = titlePattern
        self.subrole = subrole
        self.layout = layout
        self.sticky = sticky
        self.workspace = workspace
        self.nativeFullscreen = nativeFullscreen
    }

    /// The built-in rule (design 3.6): picture-in-picture windows float and are sticky. Your
    /// Paneru regex. Switched off with `WMConfig.pictureInPictureRule = false`.
    public static let pictureInPicture = WMRule(titlePattern: "Picture.*(in)?.*[Pp]icture",
                                                layout: .float, sticky: true)

    /// The built-in Bitwarden passkey rule: the browser extension's passkey prompt opens as a
    /// standard window titled "Bitwarden", so it floats instead of taking a column.
    /// Switched off with `WMConfig.bitwardenPasskeyRule = false`.
    public static let bitwardenPasskey = WMRule(titlePattern: "^Bitwarden$", layout: .float)

    /// What's wrong with the rule, one line each, keyed by field name for `config check`
    /// (the adapter prefixes the rule's position, e.g. `wm.rules[2].title: …`).
    public func problems() -> [String] {
        var out: [String] = []
        if let p = titlePattern {
            do {
                _ = try NSRegularExpression(pattern: p)
            } catch {
                out.append("title: invalid regular expression \"\(p)\"")
            }
        }
        if let n = workspace, !(1 ... WMCore.workspaceCount).contains(n) {
            out.append("workspace: expected a number from 1 to \(WMCore.workspaceCount), found \(n)")
        }
        if let b = bundleID, b.isEmpty { out.append("bundle: empty bundle ID") }
        if let s = subrole, s.isEmpty { out.append("subrole: empty subrole") }
        return out
    }

    func matches(_ facts: WindowFacts) -> Bool {
        if let b = bundleID, b != facts.bundleID { return false }
        if let s = subrole {
            if s != facts.subrole { return false }
        } else if facts.subrole != WindowFacts.standardSubrole {
            return false
        }
        if let p = titlePattern {
            // An invalid pattern never matches; `problems()` reports it at config time.
            guard let re = try? NSRegularExpression(pattern: p) else { return false }
            let t = facts.title
            if re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil { return false }
        }
        return true
    }
}

/// The window manager's settings (design 5.1), with the design's defaults. The adapter maps
/// the `[wm]` TOML section onto this; the core never sees TOML.
public struct WMConfig: Equatable, Sendable {
    public var newColumnWidth: NewColumnWidth = .auto
    /// `width_presets`, as fractions of the usable width. `cycle-width` steps through them in
    /// ascending order.
    public var widthPresets: [Double] = [1.0 / 3, 1.0 / 2, 2.0 / 3]
    /// Between columns, and between stacked windows.
    public var gaps: Double = 0
    /// Around the strip, inside the visible frame.
    public var outerPadding: Double = 0

    public var focusFollowsMouse = true
    /// How long the pointer must rest over a window before hover focuses it (design 4.3:
    /// about 100–150 ms, tuned by hand).
    public var hoverDelay: TimeInterval = 0.12
    public var mouseFollowsFocus: MouseFollowsFocus = .lazy
    /// `follow_moved_window`: `move-to-workspace` takes you along.
    public var followMovedWindow = true

    /// `[wm.swipe] skip_empty`: next and previous workspace skip empty ones.
    public var skipEmpty = true
    /// `[wm.swipe] wrap`: next after 9 is 1.
    public var wrap = false

    /// How much of a fully off-screen column or a parked window stays on screen. macOS
    /// accepts exactly 1 pt and pushes anything less back to 40 (spike 2).
    public var parkingSliver: Double = 1
    /// How soon after a window closes an app activation counts as macOS's doing (design 4.3).
    public var closeActivationWindow: TimeInterval = 0.3
    /// The close rule for activations with no key press or click since the window closed,
    /// when that left the workspace empty, and to a window that was already there (⌘Q when
    /// the app takes a while to exit). 0 turns this longer window off.
    public var quitActivationWindow: TimeInterval = 1.5

    public var rules: [WMRule] = []
    /// The built-in picture-in-picture rule (`WMRule.pictureInPicture`).
    public var pictureInPictureRule = true
    /// The built-in Bitwarden passkey rule (`WMRule.bitwardenPasskey`).
    public var bitwardenPasskeyRule = true

    /// `[wm.pins]`: workspaces that always show on one display (design 4.6). A pinned
    /// workspace whose display isn't connected lives on the main display until it returns.
    public var pins: [Int: DisplayRef] = [:]

    public init() {}

    /// Every rule in the order they're applied: the built-in ones first.
    public var effectiveRules: [WMRule] {
        (pictureInPictureRule ? [WMRule.pictureInPicture] : [])
            + (bitwardenPasskeyRule ? [WMRule.bitwardenPasskey] : []) + rules
    }

    /// What's wrong with the settings, one line each, starting with the TOML key, for
    /// `config check`. Rules are reported as `rules[i].field` (0-based).
    public func problems() -> [String] {
        var out: [String] = []
        if case .fraction(let f) = newColumnWidth, !Self.isValidFraction(f) {
            out.append("new_column_width: expected \"auto\" or a fraction above 0 and at most 1, found \(f)")
        }
        if widthPresets.isEmpty { out.append("width_presets: needs at least one width") }
        for f in widthPresets where !Self.isValidFraction(f) {
            out.append("width_presets: \(f) isn't a fraction above 0 and at most 1")
        }
        if gaps < 0 { out.append("gaps: can't be negative") }
        if outerPadding < 0 { out.append("outer_padding: can't be negative") }
        if hoverDelay < 0 { out.append("hover_delay: can't be negative") }
        if parkingSliver < 1 { out.append("parking_sliver: macOS needs at least 1 point on screen") }
        if closeActivationWindow < 0 { out.append("close_activation_window: can't be negative") }
        if quitActivationWindow < 0 { out.append("quit_activation_window: can't be negative") }
        for (i, r) in rules.enumerated() {
            out += r.problems().map { "rules[\(i)].\($0)" }
        }
        for n in pins.keys.sorted() where !(1 ... WMCore.workspaceCount).contains(n) {
            out.append("pins: \(n) isn't a workspace; expected 1 to \(WMCore.workspaceCount)")
        }
        return out
    }

    static func isValidFraction(_ f: Double) -> Bool { f > 0 && f <= 1 && f.isFinite }

    /// Parses a width as written in the config: `"1/2"`, `"2/3"` or `"0.5"`. Nil if it isn't
    /// a fraction above 0 and at most 1.
    public static func parseFraction(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        let value: Double?
        if let slash = t.firstIndex(of: "/") {
            guard let n = Double(t[..<slash].trimmingCharacters(in: .whitespaces)),
                  let d = Double(t[t.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
                  d != 0 else { return nil }
            value = n / d
        } else {
            value = Double(t)
        }
        guard let v = value, isValidFraction(v) else { return nil }
        return v
    }

    /// Parses `new_column_width`: `"auto"` or a fraction.
    public static func parseNewColumnWidth(_ text: String) -> NewColumnWidth? {
        if text.trimmingCharacters(in: .whitespaces).lowercased() == "auto" { return .auto }
        return parseFraction(text).map { .fraction($0) }
    }
}
