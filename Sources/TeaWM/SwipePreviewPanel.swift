import AppKit
import QuartzCore
import TeaKit
import TeaWMCore

/// The swipe preview (design 4.2): while three fingers are on the trackpad, a small overlay on
/// the focused display shows where the swipe will land. A horizontal swipe gets a mini-map of
/// the strip (a rounded rectangle per column, in proportion to its width, stacked windows
/// split, app icons, titles where they fit, and the view); a vertical one gets workspaces 1–9.
///
/// Swipes take their step the moment the fingers have travelled far enough, never at lift
/// (`SwipeRecogniser`), so the solid highlight is always where focus is: where lifting now
/// leaves you. Before the step, a dashed outline on the column or workspace the step would go
/// to fills in with the swipe's progress; once the step has run, the solid highlight moves
/// there and the outline goes. The preview only reads: it never changes what a swipe does.
///
/// Cheap at trackpad rate: the layers are built once per swipe from a copy of the model taken
/// when it appears (`StripMap`, `MiniMap`, `workspaceMap()`, and where each direction's step
/// goes), and each sample after that moves or fades two highlight layers at most, with
/// implicit animations off, and only when what they show has changed. Core Animation commits
/// once per run-loop pass, so samples arriving together cost one commit. No AX calls and no
/// window-server queries; app icons come from `NSRunningApplication`, once per app.
///
/// The window is teacup's own, so the WM never manages it (`WMHost.isManageable` leaves
/// teacup's process out), and `WMHost.ignoredWindows` keeps hover and clicks looking past it.
/// It never activates teacup or takes focus, ignores the mouse, and joins every Space, native
/// fullscreen ones included.
@MainActor
final class SwipePreview {
    /// How far towards its step (as a fraction) a swipe must get before the preview shows:
    /// clear of resting fingers' jitter, so a touch alone never shows it.
    static let appearAt = 0.5
    /// How often the overlay checks whether the swipe has ended. There's no lift event: a
    /// swipe is over when its samples stop for the recogniser's idle timeout (150 ms).
    static let checkInterval: TimeInterval = 1.0 / 30
    static let fadeIn: TimeInterval = 0.08
    static let fadeOut: TimeInterval = 0.15
    /// The largest the strip's mini-map may be; it keeps the display's proportions.
    static let stripLimit = Size(width: 520, height: 104)
    /// Workspace cells.
    static let cell = Size(width: 44, height: 36)
    static let cellGap = 6.0
    static let padding = 12.0
    /// Above the bottom of the visible frame, so above the Dock when it shows.
    static let margin = 56.0

    /// Whether the swipe has ended, checked every `checkInterval` while showing.
    private let isSwipeOver: () -> Bool

    private var panel: NSPanel?
    private let root = CALayer()
    private var showing = false
    /// Swipes it has shown for, for `status`.
    private(set) var shownCount = 0
    /// Bumped by every show, so the fade-out of an earlier swipe can't hide a later one.
    private var generation = 0
    private var checkTimer: Timer?

    /// This swipe's copy of the model: taken when the preview appears and again after the
    /// step, never per sample.
    private var model: WMCore?
    private var commands: [SwipeDirection: Command] = [:]
    private var time: TimeInterval = 0
    private var now: SwipeTarget?
    /// Where a step in each direction would land, worked out once per swipe and direction.
    private var targets: [SwipeDirection: SwipeTarget] = [:]
    private var screen: Screen?
    private var primaryHeight = 0.0
    private var strip: StripLayers?
    private var list: ListLayers?
    private var horizontal = true
    /// What the layers show, to skip samples that would change nothing. Each mode's container
    /// is flipped, so its layers use the map's coordinates (top left, y down).
    private var drawn: Drawn?

    private struct Drawn: Equatable {
        var horizontal: Bool
        var current: Int?
        var ahead: Int?
        var shade: Int
        var view: Double
    }

    private var icons: [Int32: (image: CGImage?, name: String)] = [:]
    private var accent = NSColor.controlAccentColor.cgColor

    init(isSwipeOver: @escaping () -> Bool) {
        self.isSwipeOver = isSwipeOver
    }

    /// The overlay's window, for `WMHost.ignoredWindows`. Empty until first shown.
    var windowIDs: Set<WindowID> {
        guard let n = panel?.windowNumber, n > 0 else { return [] }
        return [WindowID(n)]
    }

    // MARK: Following a swipe

    /// Called with every gesture sample, after the step it took (if any) has run, so `core`
    /// already shows its result. Returns at once unless a swipe is far enough along.
    func follow(_ progress: SwipeProgress?, stepped: Bool, gestures: GestureMapper, core: @autoclosure () -> WMCore,
                time: TimeInterval) {
        // Not in a swipe: other fingers, or after its end, which the check timer handles.
        guard let p = progress else { return }
        if !showing {
            guard p.steps > 0 || p.fraction >= Self.appearAt else { return }
            guard begin(core(), gestures: gestures, time: time) else { return }
        } else if stepped {
            refresh(core())
        }
        if let d = p.direction { horizontal = d.isHorizontal }
        var ahead: SwipeTarget?
        if p.steps == 0, let d = p.direction { ahead = target(d) }
        render(ahead: ahead, fraction: p.fraction)
    }

    /// Hides it: faded after a swipe, or at once (the WM stopping, a reload, wake).
    func hide(animated: Bool) {
        guard showing else { return }
        showing = false
        checkTimer?.invalidate()
        checkTimer = nil
        model = nil
        guard let panel else { return }
        guard animated else { return finishHiding(panel) }
        let g = generation
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.fadeOut
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == g, !self.showing else { return }
                self.finishHiding(panel)
            }
        })
    }

    private func finishHiding(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.alphaValue = 0
        dropLayers()
    }

    private func dropLayers() {
        strip?.container.removeFromSuperlayer()
        list?.container.removeFromSuperlayer()
        strip = nil
        list = nil
        drawn = nil
    }

    /// A swipe got far enough: take the snapshot and show the window.
    private func begin(_ core: WMCore, gestures: GestureMapper, time: TimeInterval) -> Bool {
        guard let s = core.focusedScreen else { return false }
        dropLayers()
        model = core
        commands = Dictionary(uniqueKeysWithValues: SwipeDirection.allCases.map { ($0, gestures.command(for: $0)) })
        self.time = time
        now = core.swipeTarget
        targets = [:]
        screen = s
        // AppKit's origin is the bottom left of the primary display, the core's first screen.
        primaryHeight = core.screens.first?.frame.height ?? s.frame.height
        accent = NSColor.controlAccentColor.cgColor
        let panel = self.panel ?? makePanel()
        self.panel = panel
        showing = true
        generation += 1
        shownCount += 1
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.fadeIn
            panel.animator().alphaValue = 1
        }
        let t = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isSwipeOver() { self.hide(animated: true) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        checkTimer?.invalidate()
        checkTimer = t
        return true
    }

    /// The step ran: read where focus is now. The strip or the list is rebuilt only if it
    /// changed shape (a window came or went meanwhile); otherwise only the highlights move.
    private func refresh(_ core: WMCore) {
        model = core
        now = core.swipeTarget
        targets = [:]
        if let st = strip, core.stripMap() != st.map {
            st.container.removeFromSuperlayer()
            strip = nil
        }
        if let l = list, core.workspaceMap() != l.entries {
            l.container.removeFromSuperlayer()
            list = nil
        }
        drawn = nil
    }

    private func target(_ d: SwipeDirection) -> SwipeTarget? {
        if let t = targets[d] { return t }
        guard let model, let c = commands[d] else { return nil }
        let t = model.swipeTarget(after: c, at: time)
        targets[d] = t
        return t
    }

    // MARK: Drawing

    private func render(ahead: SwipeTarget?, fraction: Double) {
        guard let panel, let now else { return }
        let shade = Int((fraction * 16).rounded())
        if horizontal {
            let current = now.column
            let next = ahead.flatMap { $0.workspace == now.workspace && $0.column != current ? $0.column : nil }
            let d = Drawn(horizontal: true, current: current, ahead: next, shade: shade, view: now.viewOffset)
            guard d != drawn else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard let st = strip ?? buildStrip() else { return }
            show(st.container, size: st.mini.size, panel)
            st.viewport.frame = st.mini.viewport(at: now.viewOffset).cg
            place(st.current, on: current.flatMap { st.mini.columns.indices.contains($0) ? st.mini.columns[$0] : nil })
            place(st.ahead, on: next.flatMap { st.mini.columns.indices.contains($0) ? st.mini.columns[$0] : nil }, opacity: fraction)
            drawn = d
        } else {
            let current = now.workspace
            let next = ahead.flatMap { $0.workspace != current ? $0.workspace : nil }
            let d = Drawn(horizontal: false, current: current, ahead: next, shade: shade, view: 0)
            guard d != drawn else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard let l = list ?? buildList() else { return }
            show(l.container, size: l.size, panel)
            place(l.current, on: l.cells[current - 1])
            place(l.ahead, on: next.map { l.cells[$0 - 1] }, opacity: fraction)
            drawn = d
        }
    }

    /// Shows one mode's layers, sizing and placing the window for them when they're new or
    /// the swipe changed axis.
    private func show(_ container: CALayer, size: Size, _ panel: NSPanel) {
        guard container.superlayer == nil || container.isHidden, let screen else { return }
        for c in [strip?.container, list?.container] where c !== container { c?.isHidden = true }
        let pad = Self.padding
        let r = MiniMap.placement(Size(width: size.width + pad * 2, height: size.height + pad * 2), on: screen, margin: Self.margin)
        // AX (top left, y down) to AppKit (bottom left of the primary display, y up).
        panel.setFrame(NSRect(x: r.x, y: primaryHeight - r.maxY, width: r.width, height: r.height), display: false)
        root.frame = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        container.frame = CGRect(x: pad, y: pad, width: size.width, height: size.height)
        if container.superlayer == nil {
            setScale(container, panel.backingScaleFactor)
            root.addSublayer(container)
        }
        container.isHidden = false
    }

    private func setScale(_ layer: CALayer, _ scale: CGFloat) {
        layer.contentsScale = scale
        for l in layer.sublayers ?? [] { setScale(l, scale) }
    }

    private func place(_ highlight: CALayer, on r: Rect?, opacity: Double = 1) {
        guard let r else {
            highlight.isHidden = true
            return
        }
        highlight.isHidden = false
        highlight.opacity = Float(opacity)
        let frame = r.cg.insetBy(dx: -2, dy: -2)
        guard highlight.frame != frame else { return }
        highlight.frame = frame
        if let shape = highlight as? CAShapeLayer {
            shape.path = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size).insetBy(dx: 1, dy: 1),
                                cornerWidth: 6, cornerHeight: 6, transform: nil)
        }
    }

    // MARK: The strip

    private struct StripLayers {
        var map: StripMap
        var mini: MiniMap
        var container: CALayer
        var viewport: CALayer
        var current: CALayer
        var ahead: CAShapeLayer
    }

    private func buildStrip() -> StripLayers? {
        guard let model, let now, let map = model.stripMap() else { return nil }
        // Wide enough for the view wherever either step would scroll it.
        let views = [now.viewOffset] + [SwipeDirection.left, .right].compactMap { target($0)?.viewOffset }
        let mini = MiniMap(map, views: views, fitting: Self.stripLimit)
        let container = CALayer()
        container.isGeometryFlipped = true
        for (c, col) in map.columns.enumerated() {
            let back = CALayer()
            back.frame = mini.columns[c].cg
            back.cornerRadius = 5
            back.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
            container.addSublayer(back)
            for (i, w) in col.windows.enumerated() {
                container.addSublayer(windowLayer(w, in: mini.windows[c][i]))
            }
        }
        let viewport = CALayer()
        viewport.borderColor = NSColor(white: 1, alpha: 0.7).cgColor
        viewport.borderWidth = 1.5
        viewport.cornerRadius = 6
        container.addSublayer(viewport)
        let (current, ahead) = highlights()
        container.addSublayer(ahead)
        container.addSublayer(current)
        let st = StripLayers(map: map, mini: mini, container: container, viewport: viewport, current: current, ahead: ahead)
        strip = st
        return st
    }

    private func windowLayer(_ w: StripMap.Window, in r: Rect) -> CALayer {
        let l = CALayer()
        l.frame = r.cg
        l.cornerRadius = 4
        if w.isFullscreen {
            // Its column is an empty slot: the window is on its own Space (4.4).
            l.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
            l.borderWidth = 1
        } else {
            l.backgroundColor = NSColor(white: 1, alpha: 0.16).cgColor
        }
        let app = icon(w.pid)
        let side = min(28, r.width - 6, r.height - 6)
        let title = w.title.isEmpty ? app.name : w.title
        let titled = !title.isEmpty && r.width >= 64 && r.height >= max(side, 0) + 24
        var textTop = (r.height - 13) / 2
        if let image = app.image, side >= 10 {
            let i = CALayer()
            i.contents = image
            i.contentsGravity = .resizeAspect
            let top = titled ? (r.height - side - 16) / 2 : (r.height - side) / 2
            i.frame = CGRect(x: (r.width - side) / 2, y: top, width: side, height: side)
            l.addSublayer(i)
            textTop = top + side + 3
        }
        if titled {
            l.addSublayer(text(title, size: 10, frame: CGRect(x: 4, y: textTop, width: r.width - 8, height: 13), centred: true))
        }
        return l
    }

    // MARK: The workspace list

    private struct ListLayers {
        var entries: [WorkspaceMapEntry]
        var cells: [Rect]
        var size: Size
        var container: CALayer
        var current: CALayer
        var ahead: CAShapeLayer
    }

    private func buildList() -> ListLayers? {
        guard let model else { return nil }
        let entries = model.workspaceMap()
        let c = Self.cell, gap = Self.cellGap
        let cells = entries.indices.map { i in Rect(x: Double(i) * (c.width + gap), y: 0, width: c.width, height: c.height) }
        let size = Size(width: Double(entries.count) * (c.width + gap) - gap, height: c.height)
        let container = CALayer()
        container.isGeometryFlipped = true
        for (e, r) in zip(entries, cells) {
            let l = CALayer()
            l.frame = r.cg
            l.cornerRadius = 6
            l.backgroundColor = NSColor(white: 1, alpha: e.isEmpty ? 0.04 : 0.12).cgColor
            // Next and previous skip these (4.6); marked with the display, or a pin.
            let elsewhere = e.isShownElsewhere || e.isPinnedElsewhere
            l.opacity = elsewhere ? 0.55 : 1
            l.addSublayer(text("\(e.number)", size: 11, frame: CGRect(x: 5, y: 3, width: 16, height: 14), bold: true,
                               alpha: e.isEmpty ? 0.45 : 0.9))
            if elsewhere, let mark = symbol(e.isShownElsewhere ? "display" : "pin.fill") {
                let m = CALayer()
                m.contents = mark
                m.contentsGravity = .resizeAspect
                m.frame = CGRect(x: r.width - 17, y: 4, width: 13, height: 11)
                l.addSublayer(m)
            }
            for (i, pid) in e.pids.prefix(3).enumerated() {
                guard let image = icon(pid).image else { continue }
                let ic = CALayer()
                ic.contents = image
                ic.contentsGravity = .resizeAspect
                ic.frame = CGRect(x: 4 + Double(i) * 13, y: r.height - 17, width: 13, height: 13)
                l.addSublayer(ic)
            }
            container.addSublayer(l)
        }
        let (current, ahead) = highlights()
        container.addSublayer(ahead)
        container.addSublayer(current)
        let l = ListLayers(entries: entries, cells: cells, size: size, container: container, current: current, ahead: ahead)
        list = l
        return l
    }

    // MARK: Pieces

    /// Solid: where focus is, which is where lifting now leaves you. Dashed: where the step
    /// would go, filling in as the swipe gets there.
    private func highlights() -> (CALayer, CAShapeLayer) {
        let current = CALayer()
        current.cornerRadius = 7
        current.borderWidth = 2
        current.borderColor = accent
        current.backgroundColor = accent.copy(alpha: 0.3)
        current.isHidden = true
        let ahead = CAShapeLayer()
        ahead.fillColor = accent.copy(alpha: 0.15)
        ahead.strokeColor = accent
        ahead.lineWidth = 2
        ahead.lineDashPattern = [5, 3]
        ahead.isHidden = true
        return (current, ahead)
    }

    private func text(_ s: String, size: CGFloat, frame: CGRect, bold: Bool = false, alpha: CGFloat = 0.85,
                      centred: Bool = false) -> CATextLayer {
        let t = CATextLayer()
        t.string = s
        t.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        t.fontSize = size
        t.foregroundColor = NSColor(white: 1, alpha: alpha).cgColor
        t.alignmentMode = centred ? .center : .left
        t.truncationMode = .end
        t.isWrapped = false
        t.frame = frame
        return t
    }

    /// An app's icon and name, looked up once per app.
    private func icon(_ pid: Int32) -> (image: CGImage?, name: String) {
        if let i = icons[pid] { return i }
        let app = NSRunningApplication(processIdentifier: pid)
        var rect = NSRect(x: 0, y: 0, width: 64, height: 64)
        let i = (image: app?.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil), name: app?.localizedName ?? "")
        // Pids of apps that quit pile up otherwise; a rebuild costs a lookup per app.
        if icons.count > 64 { icons = [:] }
        icons[pid] = i
        return i
    }

    private func symbol(_ name: String) -> CGImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular).applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    // MARK: The window

    /// Borderless and non-activating: never key or main, never in the window cycle, and
    /// clicks go through it.
    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // teacup is never the active app, so a panel that hid on deactivation would vanish.
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.ignoresMouseEvents = true
        p.hasShadow = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isReleasedWhenClosed = false
        p.isExcludedFromWindowsMenu = true
        p.animationBehavior = .none
        p.appearance = NSAppearance(named: .vibrantDark)
        p.alphaValue = 0
        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.masksToBounds = true
        let host = NSView(frame: bg.bounds)
        host.autoresizingMask = [.width, .height]
        // Layer-hosting: the view's layer is ours, and AppKit leaves its sublayers alone.
        host.layer = root
        host.wantsLayer = true
        bg.addSubview(host)
        p.contentView = bg
        return p
    }
}

private extension Rect {
    var cg: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
