import AppKit
import CoreMedia
import ScreenCaptureKit
import TeaUtilsCore

/// Streams every display at native resolution in sRGB while the picker is open and
/// hands out small pixel patches around the cursor. Our own windows (loupe, overlay)
/// are excluded from capture, so the picker never samples itself.
final class ScreenSampler: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Screen Recording is granted. Only ever asks `CGPreflightScreenCaptureAccess()`, which
    /// doesn't prompt; every ScreenCaptureKit call is behind it, since those can prompt.
    static var hasAccess: Bool { CGPreflightScreenCaptureAccess() }

    struct Patch {
        let image: CGImage
        let centre: RGB
    }

    private struct Display {
        let id: CGDirectDisplayID
        let frame: CGRect // Cocoa global coordinates (points, bottom-left origin)
        let stream: SCStream
    }

    private let lock = NSLock()
    private var latest: [CGDirectDisplayID: CVPixelBuffer] = [:]
    private var displays: [Display] = []
    private let queue = DispatchQueue(label: "teacup.colour-sampler", qos: .userInteractive)

    /// Called on the main queue whenever a new frame arrives.
    var onFrame: (@MainActor () -> Void)?

    @MainActor
    func start() async throws {
        // ScreenCaptureKit only lists apps that have a window on screen. The caller puts the
        // (inert) catcher windows up first; the window server may take a moment to list them.
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var me = content.applications.filter { $0.processID == getpid() }
        for _ in 0..<20 where me.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            me = content.applications.filter { $0.processID == getpid() }
        }
        // Without our own app in the exclusion list the loupe would sample itself.
        guard !me.isEmpty else { throw PickerError.captureFailed }
        for display in content.displays {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID }) else { continue }
            let scale = screen.backingScaleFactor
            let cfg = SCStreamConfiguration()
            cfg.width = Int((CGFloat(display.width) * scale).rounded())
            cfg.height = Int((CGFloat(display.height) * scale).rounded())
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = CGColorSpace.sRGB
            cfg.showsCursor = false
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            cfg.queueDepth = 4
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            // Known before it starts: a display where nothing changes sends only one frame, which
            // may come before the other displays are running. It also lets `stop` stop them all
            // if a later one fails.
            lock.withLock { displays.append(Display(id: display.displayID, frame: screen.frame, stream: stream)) }
            try await stream.startCapture()
        }
    }

    func stop() {
        let streams = lock.withLock { () -> [SCStream] in
            let s = displays.map(\.stream)
            displays = []
            latest = [:]
            return s
        }
        for s in streams { s.stopCapture { _ in } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer
        else { return }
        let hasFrame = lock.withLock { () -> Bool in
            guard let d = displays.first(where: { $0.stream === stream }) else { return false }
            latest[d.id] = buffer
            return true
        }
        if hasFrame, let onFrame { DispatchQueue.main.async { MainActor.assumeIsolated { onFrame() } } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        utilsLog.error("colour picker: sampler stream stopped: \(error.localizedDescription, privacy: .public)")
    }

    var hasFrames: Bool { lock.withLock { !latest.isEmpty } }

    /// n×n pixels centred on the pixel under `point` (Cocoa global coordinates).
    func patch(at point: CGPoint, size n: Int) -> Patch? {
        let found: (Display, CVPixelBuffer)? = lock.withLock {
            guard let d = displays.first(where: { pointIn($0.frame, point) }), let buf = latest[d.id] else { return nil }
            return (d, buf)
        }
        guard let (display, buffer) = found else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let sx = CGFloat(w) / display.frame.width, sy = CGFloat(h) / display.frame.height
        let px = min(max(Int(((point.x - display.frame.minX) * sx).rounded(.down)), 0), w - 1)
        let py = min(max(Int(((display.frame.maxY - point.y) * sy).rounded(.down)), 0), h - 1)

        let half = n / 2
        var out = [UInt8](repeating: 0, count: n * n * 4)
        let src = base.assumingMemoryBound(to: UInt8.self)
        for row in 0..<n {
            let y = py - half + row
            for col in 0..<n {
                let x = px - half + col
                let o = (row * n + col) * 4
                if x >= 0, x < w, y >= 0, y < h {
                    let s = y * bpr + x * 4
                    out[o] = src[s]; out[o + 1] = src[s + 1]; out[o + 2] = src[s + 2]; out[o + 3] = 255
                } else {
                    // Off-screen: neutral grey.
                    out[o] = 40; out[o + 1] = 40; out[o + 2] = 40; out[o + 3] = 255
                }
            }
        }
        let c = (half * n + half) * 4
        let centre = RGB(r: out[c + 2], g: out[c + 1], b: out[c])

        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return Patch(image: image, centre: centre)
    }

    private func pointIn(_ frame: CGRect, _ p: CGPoint) -> Bool {
        p.x >= frame.minX && p.x < frame.maxX && p.y > frame.minY && p.y <= frame.maxY
    }

    /// One-shot sample without UI. `point` is in global display coordinates
    /// (points, top-left origin of the main display — same as `screencapture -R`).
    /// Reads the top-left device pixel of that point, matching what the loupe's centre shows.
    @MainActor
    static func sampleOnce(at point: CGPoint) async throws -> RGB {
        guard hasAccess else { throw PickerError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.frame.contains(point) }) else {
            throw PickerError.offScreen
        }
        let scale = Int(NSScreen.screens.first { $0.displayID == display.displayID }?.backingScaleFactor ?? 1)
        let cfg = SCStreamConfiguration()
        // Capture one point at native resolution (scale×scale pixels), keep the top-left one.
        cfg.sourceRect = CGRect(x: (point.x - display.frame.minX).rounded(.down),
                                y: (point.y - display.frame.minY).rounded(.down), width: 1, height: 1)
        cfg.width = scale
        cfg.height = scale
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = false
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { throw PickerError.captureFailed }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PickerError.captureFailed }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Bitmap memory starts at the top row, so index 0 is the top-left pixel.
        return RGB(r: px[0], g: px[1], b: px[2])
    }
}

enum PickerError: Error, CustomStringConvertible {
    case permission
    case busy
    case offScreen
    case captureFailed

    var description: String {
        switch self {
        case .permission: "the colour picker needs Screen Recording: \(Self.howToGrant)"
        case .busy: "the colour picker is already open"
        case .offScreen: "that point is not on any display"
        case .captureFailed: "screen capture failed (could not exclude \(Self.appName)'s own windows or read the image)"
        }
    }

    /// "TeaUtils Dev", as System Settings lists it.
    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ProcessInfo.processInfo.processName
    }

    /// Never prompted for, so it's yours to add, and macOS may want the app restarted after.
    static var howToGrant: String {
        "add \(appName) in System Settings › Privacy & Security › Screen & System Audio Recording (the + button if it isn't listed), switch it on, then quit and restart \(appName) if macOS asks"
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
