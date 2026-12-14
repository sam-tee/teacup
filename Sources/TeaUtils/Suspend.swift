import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac awake with an IOKit power assertion (like `caffeinate -d` or `-i`), from
/// mac-utils. Released when switched off, when mac-utils starts, and on quit; macOS also
/// drops it if the process dies. `pmset -g assertions` lists it under `assertionName`.
@MainActor
final class SuspendController {
    private(set) var isOn = false
    private var assertion: IOPMAssertionID = 0

    /// What `pmset -g assertions` shows, after the assertion type.
    static let assertionName = "teacup: sleep suspended"

    /// Also keep the display awake (otherwise only idle system sleep is held off).
    var preventDisplaySleep = true {
        didSet {
            // Take it again with the new type if it's held.
            if isOn && oldValue != preventDisplaySleep {
                release()
                if !acquire() { isOn = false }
            }
        }
    }

    /// Returns whether it's in the state asked for afterwards.
    @discardableResult
    func set(_ on: Bool) -> Bool {
        guard on != isOn else { return true }
        if on {
            guard acquire() else { return false }
        } else {
            release()
        }
        isOn = on
        return true
    }

    /// e.g. "PreventUserIdleDisplaySleep", for `status`.
    var assertionType: String {
        preventDisplaySleep ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
    }

    private func acquire() -> Bool {
        let rc = IOPMAssertionCreateWithName(assertionType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             Self.assertionName as CFString, &assertion)
        if rc != kIOReturnSuccess { utilsLog.error("suspend: IOPMAssertionCreateWithName failed (\(rc))") }
        return rc == kIOReturnSuccess
    }

    private func release() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }
}
