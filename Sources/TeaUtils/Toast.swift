import AppKit
import TeaUtilsCore

/// A small transient message near the pointer: why a paste didn't happen, or the colour
/// picker's "Copied #RRGGBB" with a swatch of it. From mac-utils' colour picker.
@MainActor
enum Toast {
    private static var window: NSWindow?

    static func show(_ message: String, swatch: RGB? = nil) {
        window?.orderOut(nil)
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        let size = label.fittingSize
        let swatchSize: CGFloat = swatch == nil ? 0 : 14
        let pad: CGFloat = 10
        let frame = NSRect(x: 0, y: 0, width: size.width + pad * 2 + (swatch == nil ? 0 : swatchSize + 8), height: size.height + pad * 1.4)

        let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = .statusBar
        w.backgroundColor = .clear
        w.isOpaque = false
        w.ignoresMouseEvents = true
        w.hasShadow = true
        let bg = NSVisualEffectView(frame: frame)
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = frame.height / 2
        bg.layer?.masksToBounds = true
        var x = pad
        if let swatch {
            let dot = NSView(frame: NSRect(x: pad, y: (frame.height - swatchSize) / 2, width: swatchSize, height: swatchSize))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = CGColor(srgbRed: CGFloat(swatch.r) / 255, green: CGFloat(swatch.g) / 255, blue: CGFloat(swatch.b) / 255, alpha: 1)
            dot.layer?.cornerRadius = swatchSize / 2
            dot.layer?.borderWidth = 1
            dot.layer?.borderColor = NSColor.separatorColor.cgColor
            bg.addSubview(dot)
            x += swatchSize + 8
        }
        label.frame = NSRect(x: x, y: (frame.height - size.height) / 2, width: size.width, height: size.height)
        bg.addSubview(label)
        w.contentView = bg

        let m = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: m.x + 16, y: m.y - frame.height - 16))
        w.alphaValue = 1
        w.orderFrontRegardless()
        window = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                w.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    w.orderOut(nil)
                    if window === w { window = nil }
                }
            })
        }
    }
}
