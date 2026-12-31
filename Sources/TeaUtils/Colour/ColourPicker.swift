import AppKit
import TeaUtilsCore

/// Full-screen colour picker. A magnifying loupe follows the cursor with a
/// halo in the colour under it and the hex value below. Scroll / +/- zoom, arrows nudge one
/// point (⇧ for ten), click / return / space picks, esc / right-click cancels.
///
/// Needs Screen Recording, which is never asked for (design 2.2): without it `pick()` throws
/// `PickerError.permission` before touching ScreenCaptureKit, which would itself prompt.
@MainActor
final class ColourPicker {
    private(set) var isActive = false
    /// Counts `pick` calls, so one that was cancelled while its capture was starting can tell
    /// that a later one has taken over.
    private var generation = 0
    private var sampler: ScreenSampler?
    private var catchers: [NSWindow] = []
    private var loupeWindow: NSWindow?
    private var loupe: LoupeView?
    private var timer: Timer?
    private var continuation: CheckedContinuation<RGB?, Never>?
    private var current: RGB?
    private var scrollAccumulator: CGFloat = 0
    private var cursorHidden = false
    private var previousApp: NSRunningApplication?
    private var loggedFirstSample = false

    /// Pixels across the loupe, from most to least magnified.
    static let zoomLevels = [5, 7, 9, 11, 15, 19, 25, 31, 41, 55]
    private var zoomIndex = 4

    /// Opens the picker and waits for a pick (nil if cancelled).
    func pick() async throws -> RGB? {
        guard !isActive else { throw PickerError.busy }
        guard ScreenSampler.hasAccess else { throw PickerError.permission }
        isActive = true
        generation += 1
        let mine = generation
        // Catchers go up first, inert (click-through), so ScreenCaptureKit lists our app
        // and can exclude it; they only start swallowing input once capture is running.
        showCatchers()
        let sampler = ScreenSampler()
        sampler.onFrame = { [weak self] in self?.tick() }
        do {
            try await sampler.start()
        } catch {
            sampler.stop()
            // Cancelled meanwhile: `finish` has run, and running it now would close a newer picker.
            guard isActive, mine == generation else { return nil }
            finish(nil)
            if error is CancellationError { return nil }
            utilsLog.error("colour picker: capture failed: \(String(describing: error), privacy: .public)")
            throw (error as? PickerError) ?? PickerError.captureFailed
        }
        // Cancelled (second hotkey press, Ctrl-C) while the capture was starting, and perhaps
        // opened again since.
        guard isActive, mine == generation else {
            sampler.stop()
            return nil
        }
        self.sampler = sampler
        activate()
        return await withCheckedContinuation { continuation = $0 }
    }

    func cancel() { finish(nil) }

    /// Idempotent teardown: always removes whatever UI exists, whatever state we're in.
    private func finish(_ rgb: RGB?) {
        isActive = false
        timer?.invalidate()
        timer = nil
        for w in catchers { w.orderOut(nil) }
        catchers = []
        loupeWindow?.orderOut(nil)
        loupeWindow = nil
        loupe = nil
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
        sampler?.stop()
        sampler = nil
        current = nil
        if let previousApp, NSApp.isActive { previousApp.activate() }
        previousApp = nil
        let c = continuation
        continuation = nil
        c?.resume(returning: rgb)
    }

    // MARK: Windows

    private func showCatchers() {
        for screen in NSScreen.screens {
            let w = CatcherWindow(screen: screen, picker: self)
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            catchers.append(w)
        }
    }

    private func activate() {
        // Remember who had focus so it gets it back afterwards (e.g. for ⇧-paste).
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        loggedFirstSample = false
        NSApp.activate()
        for w in catchers { w.ignoresMouseEvents = false }
        // Key window under the cursor so esc/arrows reach us; a non-activating panel takes the
        // keys whether or not the activation above was allowed.
        let mouse = NSEvent.mouseLocation
        (catchers.first { NSMouseInRect(mouse, $0.frame, false) } ?? catchers.first)?.makeKeyAndOrderFront(nil)

        let size = LoupeView.windowSize
        let lw = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        lw.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        lw.backgroundColor = .clear
        lw.isOpaque = false
        lw.hasShadow = false
        lw.ignoresMouseEvents = true
        lw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = LoupeView(frame: NSRect(origin: .zero, size: size))
        lw.contentView = view
        loupeWindow = lw
        loupe = view

        NSCursor.hide()
        cursorHidden = true

        // Track the cursor every frame (cheaper and more reliable than mouse-moved events
        // across several full-screen windows).
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
        lw.orderFrontRegardless()
    }

    private func tick() {
        guard isActive, let sampler, let loupe, let loupeWindow else { return }
        let mouse = NSEvent.mouseLocation
        let size = LoupeView.windowSize
        loupeWindow.setFrameOrigin(NSPoint(x: (mouse.x - size.width / 2).rounded(), y: (mouse.y - size.height / 2).rounded()))
        let n = Self.zoomLevels[zoomIndex]
        if let patch = sampler.patch(at: mouse, size: n) {
            current = patch.centre
            if !loggedFirstSample {
                loggedFirstSample = true
                utilsLog.info("colour picker: first sample \(patch.centre.hex, privacy: .public) at \(Int(mouse.x), privacy: .public),\(Int(mouse.y), privacy: .public)")
            }
            loupe.update(image: patch.image, colour: patch.centre, pixels: n)
        } else {
            // Nothing from this display yet: a click mustn't pick the last one's colour.
            current = nil
        }
    }

    // MARK: Input (from CatcherView)

    fileprivate func click() {
        guard let current else { return }
        finish(current)
    }

    fileprivate func scroll(_ e: NSEvent) {
        let step: CGFloat = e.hasPreciseScrollingDeltas ? 12 : 1
        scrollAccumulator += e.scrollingDeltaY
        while scrollAccumulator >= step { zoom(-1); scrollAccumulator -= step }
        while scrollAccumulator <= -step { zoom(1); scrollAccumulator += step }
    }

    /// Negative = zoom in (fewer, bigger pixels).
    private func zoom(_ delta: Int) {
        zoomIndex = min(max(zoomIndex + delta, 0), Self.zoomLevels.count - 1)
        tick()
    }

    fileprivate func key(_ e: NSEvent) -> Bool {
        let fast = e.modifierFlags.contains(.shift) ? 10.0 : 1.0
        switch Int(e.keyCode) {
        case 53: cancel()
        case 36, 76, 49: click()
        case 123: nudge(dx: -fast, dy: 0)
        case 124: nudge(dx: fast, dy: 0)
        case 125: nudge(dx: 0, dy: fast)
        case 126: nudge(dx: 0, dy: -fast)
        default:
            switch e.charactersIgnoringModifiers {
            case "+", "=": zoom(-1)
            case "-", "_": zoom(1)
            default: return false
            }
        }
        return true
    }

    /// Moves the cursor in points; dy is in screen-down direction.
    private func nudge(dx: CGFloat, dy: CGFloat) {
        guard let primary = NSScreen.screens.first else { return }
        let m = NSEvent.mouseLocation
        let cg = CGPoint(x: m.x + dx, y: primary.frame.maxY - m.y + dy)
        CGWarpMouseCursorPosition(cg)
        CGAssociateMouseAndMouseCursorPosition(1)
        tick()
    }
}

/// Nearly transparent full-screen window that swallows clicks, scrolls and keys while picking.
///
/// A non-activating panel, like the clipboard popup, so it gets the keys (esc, arrows) even when
/// macOS doesn't let the app activate. A plain window would rely on `NSApp.activate()`, which
/// works from a Carbon hotkey, but teacup's hotkeys come from an event tap, and then macOS can
/// refuse the activation, leaving esc with the app below.
private final class CatcherWindow: NSPanel {
    init(screen: NSScreen, picker: ColourPicker) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        setFrame(screen.frame, display: false)
        level = .screenSaver
        // Must not be fully transparent or clicks fall through to the app below.
        // Excluded from capture, so it never tints sampled colours.
        backgroundColor = NSColor(white: 0, alpha: 0.004)
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = CatcherView(picker: picker)
    }

    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class CatcherView: NSView {
    weak var picker: ColourPicker?

    init(picker: ColourPicker) {
        self.picker = picker
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { MainActor.assumeIsolated { picker?.click() } }
    override func rightMouseDown(with event: NSEvent) { MainActor.assumeIsolated { picker?.cancel() } }
    override func scrollWheel(with event: NSEvent) { MainActor.assumeIsolated { picker?.scroll(event) } }
    override func keyDown(with event: NSEvent) {
        let handled = MainActor.assumeIsolated { picker?.key(event) ?? false }
        if !handled { super.keyDown(with: event) }
    }
}

/// The loupe: magnified pixels in a circle, a halo ring in the current colour,
/// the centre pixel outlined, and a hex label underneath.
final class LoupeView: NSView {
    static let windowSize = NSSize(width: 220, height: 220)
    private let diameter: CGFloat = 132
    private let ring: CGFloat = 9

    private var image: CGImage?
    private var colour = RGB(r: 0, g: 0, b: 0)
    private var pixels = 15

    func update(image: CGImage, colour: RGB, pixels: Int) {
        self.image = image
        self.colour = colour
        self.pixels = pixels
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = diameter / 2
        let circle = CGRect(x: c.x - r, y: c.y - r, width: diameter, height: diameter)
        let nsColour = NSColor(srgbRed: CGFloat(colour.r) / 255, green: CGFloat(colour.g) / 255, blue: CGFloat(colour.b) / 255, alpha: 1)

        // Drop shadow under the whole loupe.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setFillColor(nsColour.cgColor)
        ctx.fillEllipse(in: circle.insetBy(dx: -ring, dy: -ring))
        ctx.restoreGState()

        // Magnified pixels.
        ctx.saveGState()
        ctx.addEllipse(in: circle)
        ctx.clip()
        ctx.interpolationQuality = .none
        if let image { ctx.draw(image, in: circle) }
        // Faint pixel grid when zoomed in far enough to see it.
        let cell = diameter / CGFloat(pixels)
        if cell >= 8 {
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.12).cgColor)
            ctx.setLineWidth(0.5)
            for i in 1..<pixels {
                let o = circle.minX + CGFloat(i) * cell
                ctx.move(to: CGPoint(x: o, y: circle.minY)); ctx.addLine(to: CGPoint(x: o, y: circle.maxY))
                let p = circle.minY + CGFloat(i) * cell
                ctx.move(to: CGPoint(x: circle.minX, y: p)); ctx.addLine(to: CGPoint(x: circle.maxX, y: p))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Centre pixel marker: dark + light outline so it shows on any colour.
        let box = CGRect(x: c.x - cell / 2, y: c.y - cell / 2, width: cell, height: cell)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.8).cgColor)
        ctx.stroke(box.insetBy(dx: -1, dy: -1))
        ctx.setLineWidth(1)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.stroke(box)

        // Halo ring in the sampled colour with hairline borders for contrast.
        ctx.setStrokeColor(nsColour.cgColor)
        ctx.setLineWidth(ring)
        ctx.strokeEllipse(in: circle.insetBy(dx: -ring / 2, dy: -ring / 2))
        ctx.setLineWidth(1)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.strokeEllipse(in: circle.insetBy(dx: -ring, dy: -ring))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        ctx.strokeEllipse(in: circle)

        // Hex label pill below the loupe.
        let text = colour.hex as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: colour.prefersDarkText ? NSColor.black : NSColor.white,
        ]
        let ts = text.size(withAttributes: attrs)
        let pill = CGRect(x: c.x - ts.width / 2 - 9, y: circle.minY - ring - 8 - ts.height - 6,
                          width: ts.width + 18, height: ts.height + 6)
        let pillPath = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
        nsColour.setFill()
        pillPath.fill()
        NSColor.black.withAlphaComponent(0.35).setStroke()
        pillPath.lineWidth = 1
        pillPath.stroke()
        text.draw(at: CGPoint(x: pill.midX - ts.width / 2, y: pill.minY + 3), withAttributes: attrs)
    }
}
