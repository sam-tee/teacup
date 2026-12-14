import Foundation
import IOKit
import os

/// Raw trackpad contacts from the private MultitouchSupport framework, the source MiddleClick,
/// Jitouch and je-boska's aeroswipe read. teacup's swipes come from here, because the public
/// route stops working after sleep: `NSEvent(cgEvent:)` decoded every gesture with no fingers
/// once the Mac had slept, whichever tap or thread it ran on (step 4), until a restart.
///
/// The framework is opened at run time, so nothing links against it; if it or a symbol is
/// missing, `Multitouch.shared` is nil and the input centre falls back to `NSEvent`.
///
/// Devices go stale over sleep and when a trackpad is connected, so the input centre calls
/// `attach()` again then: it drops the old device list and builds a new one.
final class Multitouch: @unchecked Sendable {
    /// One contact, as delivered: an identifier stable while the finger stays down, and its
    /// position normalised to the pad (origin bottom left, up is +y).
    typealias Handler = @Sendable (_ device: UInt, _ touches: [Touch], _ time: TimeInterval) -> Void

    fileprivate typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFMutableArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer?, ContactCallback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer?) -> Int32

    /// nil if the framework or one of its functions can't be loaded.
    static let shared: Multitouch? = Multitouch()

    private let createList: CreateList
    private let register: Register
    private let unregister: Register
    private let start: Start
    private let stop: Stop

    fileprivate struct State {
        var handler: Handler?
        /// Fingers down per device at the last frame, so a frame with none is delivered
        /// once (the lift) and not again.
        var lastCount: [UInt: Int] = [:]
    }

    fileprivate static let state = OSAllocatedUnfairLock(initialState: State())
    /// The attached devices. Main thread only.
    private var devices: CFMutableArray?

    private init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let lib = dlopen(path, RTLD_NOW),
              let c = dlsym(lib, "MTDeviceCreateList"),
              let r = dlsym(lib, "MTRegisterContactFrameCallback"),
              let u = dlsym(lib, "MTUnregisterContactFrameCallback"),
              let s = dlsym(lib, "MTDeviceStart"),
              let t = dlsym(lib, "MTDeviceStop")
        else { return nil }
        createList = unsafeBitCast(c, to: CreateList.self)
        register = unsafeBitCast(r, to: Register.self)
        unregister = unsafeBitCast(u, to: Register.self)
        start = unsafeBitCast(s, to: Start.self)
        stop = unsafeBitCast(t, to: Stop.self)
    }

    /// Called on the framework's own thread for every frame with fingers down, and once
    /// for the frame where the last one lifts.
    func setHandler(_ handler: Handler?) {
        Self.state.withLock { $0.handler = handler }
    }

    /// (Re)builds the device list and starts every device. Returns how many there are.
    @MainActor
    @discardableResult
    func attach() -> Int {
        detach()
        guard let list = createList()?.takeRetainedValue() else { return 0 }
        devices = list
        let n = CFArrayGetCount(list)
        for i in 0 ..< n {
            let d = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i))
            register(d, multitouchContactFrame)
            _ = start(d, 0)
        }
        return n
    }

    @MainActor
    func detach() {
        if let list = devices {
            for i in 0 ..< CFArrayGetCount(list) {
                let d = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i))
                unregister(d, multitouchContactFrame)
                _ = stop(d)
            }
        }
        devices = nil
        Self.state.withLock { $0.lastCount = [:] }
    }

    // MARK: Frames

    /// `MTTouch` is 96 bytes; only these fields are read, by offset (aeroswipe's layout).
    private static let touchSize = 96
    private static let identifierOffset = 16
    private static let stateOffset = 20
    private static let positionOffset = 32
    /// `state` values for a finger on the pad: just made contact, and touching.
    private static let touchingStates: Set<Int32> = [3, 4]

    fileprivate static func frame(_ device: UnsafeMutableRawPointer?, _ data: UnsafeMutableRawPointer?, _ count: Int32) {
        var touches: [Touch] = []
        if let data, count > 0 {
            touches.reserveCapacity(Int(count))
            for i in 0 ..< Int(count) {
                let t = data + i * touchSize
                guard touchingStates.contains(t.load(fromByteOffset: stateOffset, as: Int32.self)) else { continue }
                let id = t.load(fromByteOffset: identifierOffset, as: Int32.self)
                let x = t.load(fromByteOffset: positionOffset, as: Float.self)
                let y = t.load(fromByteOffset: positionOffset + 4, as: Float.self)
                touches.append(Touch(id: Int(id), x: Double(x), y: Double(y)))
            }
        }
        let key = UInt(bitPattern: device)
        let found = touches
        let handler: Handler? = state.withLock { s in
            let last = s.lastCount[key] ?? 0
            s.lastCount[key] = found.count
            return found.isEmpty && last == 0 ? nil : s.handler
        }
        handler?(key, found, ProcessInfo.processInfo.systemUptime)
    }
}

private let multitouchContactFrame: Multitouch.ContactCallback = { device, touches, count, _, _ in
    Multitouch.frame(device, touches, count)
    return 0
}

/// Calls `onChange` on the main thread when a multitouch device appears (a Magic Trackpad
/// connecting, or the built-in one coming back after wake).
@MainActor
final class MultitouchDeviceWatcher {
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private let onChange: @MainActor () -> Void
    private var armed = false

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let kr = IOServiceAddMatchingNotification(port, "IOServiceFirstMatch", IOServiceMatching("AppleMultitouchDevice"),
                                                  { refcon, iterator in
                                                      guard let refcon else { return }
                                                      let watcher = Unmanaged<MultitouchDeviceWatcher>.fromOpaque(refcon).takeUnretainedValue()
                                                      MainActor.assumeIsolated { watcher.drain(iterator) }
                                                  }, refcon, &iterator)
        // Draining the first batch arms the notification; those devices are already attached.
        if kr == KERN_SUCCESS { drain(iterator) }
        armed = true
    }

    private func drain(_ iterator: io_iterator_t) {
        var any = false
        while case let o = IOIteratorNext(iterator), o != 0 {
            any = true
            IOObjectRelease(o)
        }
        if any, armed { onChange() }
    }

    func stop() {
        if iterator != 0 { IOObjectRelease(iterator) }
        iterator = 0
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }
}
