import Foundation
import TeaUtilsCore
import Testing

// The utilities' pure core: tap-hold, scroll, the key mapping (and putting back what it
// replaced, per keyboard), hidutil's arguments and the cleaner's unlock.

@Suite struct TapHoldTests {
    @Test func quickReleaseIsTap() {
        var m = TapHold()
        #expect(m.handle(.triggerDown) == [.swallow, .startTimer])
        #expect(m.handle(.triggerDown) == .swallow) // key repeat
        #expect(m.handle(.triggerUp) == [.swallow, .cancelTimer, .tap])
        #expect(m.state == .idle)
    }

    @Test func timeoutIsHold() {
        var m = TapHold()
        _ = m.handle(.triggerDown)
        #expect(m.handle(.timeout) == .pressHold)
        #expect(m.handle(.otherDown) == .addHold)
        #expect(m.handle(.otherUp) == .addHold)
        #expect(m.handle(.triggerUp) == [.swallow, .releaseHold])
        #expect(m.state == .idle)
    }

    @Test func otherKeyBeforeTimeoutIsHold() {
        var m = TapHold()
        _ = m.handle(.triggerDown)
        #expect(m.handle(.otherDown) == [.cancelTimer, .pressHold, .addHold])
        #expect(m.state == .held)
        #expect(m.handle(.timeout) == [])
        #expect(m.handle(.triggerUp) == [.swallow, .releaseHold])
    }

    @Test func releasesAndModifiersWhilePendingDontDecide() {
        var m = TapHold()
        _ = m.handle(.triggerDown)
        #expect(m.handle(.otherUp) == []) // a key pressed before the trigger, or a scroll
        #expect(m.handle(.modifiers) == [])
        #expect(m.state == .pending)
        #expect(m.handle(.triggerUp).contains(.tap))
    }

    @Test func idlePassesEverything() {
        var m = TapHold()
        #expect(m.handle(.otherDown) == [])
        #expect(m.handle(.modifiers) == [])
        #expect(m.handle(.timeout) == [])
        #expect(m.handle(.triggerUp) == .swallow)
        #expect(m.state == .idle)
    }

    @Test func resetUndoesState() {
        var m = TapHold()
        #expect(m.reset() == [])
        _ = m.handle(.triggerDown)
        #expect(m.reset() == .cancelTimer)
        _ = m.handle(.triggerDown)
        _ = m.handle(.timeout)
        #expect(m.reset() == .releaseHold)
        #expect(m.state == .idle)
    }
}

@Suite struct KeyMappingTests {
    typealias E = UserKeyMapping.Entry
    let caps = UserKeyMapping.capsLockToF18
    let other = E(src: 0x7_0000_0064, dst: 0x7_0000_0035)
    /// nix-darwin's `remapCapsLockToEscape`.
    let capsToEscape = E(src: 0x7_0000_0039, dst: 0x7_0000_0029)

    @Test func theEntryIsCapsLockToF18() {
        // hidutil prints these in decimal: Src 30064771129, Dst 30064771181.
        #expect(caps.src == 30_064_771_129)
        #expect(caps.dst == 30_064_771_181)
    }

    @Test func addingKeepsOthersAndReportsWhatItReplaced() {
        let (list, replaced) = UserKeyMapping.adding(caps, to: [other, capsToEscape])
        #expect(list == [other, caps])
        #expect(replaced == capsToEscape)
        let again = UserKeyMapping.adding(caps, to: [caps, other])
        #expect(again.list == [caps, other])
        #expect(again.replaced == nil)
    }

    @Test func removingTakesOnlyOurs() {
        #expect(UserKeyMapping.removing(caps, from: [other, caps]) == [other])
        #expect(UserKeyMapping.removing(caps, from: [capsToEscape]) == [capsToEscape])
    }

    @Test func removingPutsBackWhatItReplaced() {
        #expect(UserKeyMapping.removing(caps, from: [other, caps], restoring: capsToEscape) == [other, capsToEscape])
        // Someone else changed the key since: leave their mapping alone.
        #expect(UserKeyMapping.removing(caps, from: [other], restoring: capsToEscape) == [other])
        // Never "restores" an unrelated key.
        #expect(UserKeyMapping.removing(caps, from: [caps], restoring: other) == [])
    }

    @Test func planRecordsAndRestoresPerKeyboard() {
        var record = KeyMappingRecord()
        let boards: [UInt64: [E]] = [1: [capsToEscape], 2: [], 3: [caps]]
        let added = KeyMappingPlan.add(caps, to: boards, record: &record)
        #expect(added == [1: [caps], 2: [caps]])
        #expect(record.mapped)
        #expect(record.replaced == ["1": capsToEscape.dst])

        // Adding again (the health check, a new keyboard) keeps the first record.
        let after: [UInt64: [E]] = [1: [caps], 2: [caps], 3: [caps]]
        #expect(KeyMappingPlan.add(caps, to: after, record: &record).isEmpty)
        #expect(record.replaced == ["1": capsToEscape.dst])

        let removed = KeyMappingPlan.remove(caps, from: after, record: record)
        #expect(removed == [1: [capsToEscape], 2: [], 3: []])
    }

    @Test func recordSurvivesACrash() throws {
        let record = KeyMappingRecord(mapped: true, replaced: ["4294968570": 0x7_0000_0029])
        let data = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(KeyMappingRecord.self, from: data) == record)
        // A relaunch that finds our entry already on (left by the crash) learns nothing new
        // and keeps what the first launch replaced.
        var r = record
        #expect(KeyMappingPlan.add(caps, to: [4_294_968_570: [caps]], record: &r).isEmpty)
        #expect(r == record)
    }

    /// `KeyMappingPlan.add` on a fresh record, then confirmed against what took.
    func addThenConfirm(_ boards: [UInt64: [E]], before: KeyMappingRecord = KeyMappingRecord(),
                        carrying: Set<UInt64>) -> KeyMappingRecord
    {
        var planned = before
        _ = KeyMappingPlan.add(caps, to: boards, record: &planned)
        return KeyMappingPlan.confirmAdd(planned, before: before, carrying: carrying)
    }

    @Test func aWriteThatDidntTakeIsNotClaimed() {
        // macOS 27 refused the write: nothing carries the entry, so nothing is claimed, and
        // the Escape it would have replaced isn't noted.
        #expect(addThenConfirm([1: [capsToEscape]], carrying: []) == KeyMappingRecord())
        #expect(addThenConfirm([1: [capsToEscape]], carrying: [1])
            == KeyMappingRecord(mapped: true, replaced: ["1": capsToEscape.dst]))
    }

    @Test func aPartialWriteKeepsOnlyWhatTook() {
        #expect(addThenConfirm([1: [capsToEscape], 2: [capsToEscape]], carrying: [2])
            == KeyMappingRecord(mapped: true, replaced: ["2": capsToEscape.dst]))
    }

    @Test func aFailedWriteKeepsWhatAnEarlierMappingReplaced() {
        // A crash's record whose entry has since gone (another tool rewrote the property) still
        // knows what to put back; a later failed add mustn't lose it.
        let before = KeyMappingRecord(mapped: false, replaced: ["1": capsToEscape.dst])
        #expect(addThenConfirm([1: [caps]], before: before, carrying: []) == before)
        // A crash's leftover needs no write and counts as mapped.
        #expect(addThenConfirm([1: [caps]], before: before, carrying: [1])
            == KeyMappingRecord(mapped: true, replaced: ["1": capsToEscape.dst]))
    }

    @Test func aRemovalThatDidntTakeKeepsTheClaim() {
        let record = KeyMappingRecord(mapped: true, replaced: ["1": capsToEscape.dst, "2": capsToEscape.dst])
        #expect(KeyMappingPlan.confirmRemove(record, carrying: []) == KeyMappingRecord())
        #expect(KeyMappingPlan.confirmRemove(record, carrying: [2])
            == KeyMappingRecord(mapped: true, replaced: ["2": capsToEscape.dst]))
    }
}

@Suite struct HIDUtilTests {
    typealias E = UserKeyMapping.Entry
    typealias M = HIDUtil.Match
    let caps = UserKeyMapping.capsLockToF18
    let capsToEscape = E(src: 0x7_0000_0039, dst: 0x7_0000_0029)
    /// This Mac's built-in keyboard, as IOKit reports it.
    let builtIn = M(vendorID: 1452, productID: 641, locationID: 41, transport: "SPI", primaryUsagePage: 1, primaryUsage: 6)
    let usb = M(vendorID: 1133, productID: 50475, locationID: 0x0010_0000, transport: "USB", primaryUsagePage: 1, primaryUsage: 6)

    func plan(_ changes: [UInt64: [E]], _ keyboards: [UInt64: (M, [E])]) -> (writes: [HIDUtil.Write], unmatched: [UInt64]) {
        HIDUtil.plan(changes, keyboards: keyboards.mapValues { (match: $0.0, list: $0.1) })
    }

    @Test func mappingIsDecimalJSON() {
        #expect(HIDUtil.mappingJSON([caps])
            == #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingDst":30064771181,"HIDKeyboardModifierMappingSrc":30064771129}]}"#)
        // Taking the last entry off sets an empty list.
        #expect(HIDUtil.mappingJSON([]) == #"{"UserKeyMapping":[]}"#)
    }

    @Test func matchHasOnlyWhatTheServiceReports() {
        #expect(builtIn.json
            == #"{"LocationID":41,"PrimaryUsage":6,"PrimaryUsagePage":1,"ProductID":641,"Transport":"SPI","VendorID":1452}"#)
        #expect(M(vendorID: 1, primaryUsagePage: 1, primaryUsage: 6).json == #"{"PrimaryUsage":6,"PrimaryUsagePage":1,"VendorID":1}"#)
    }

    @Test func argumentsSetTheList() {
        #expect(HIDUtil.setArguments(matching: builtIn, list: [capsToEscape])
            == ["property", "--matching", builtIn.json ?? "", "--set", HIDUtil.mappingJSON([capsToEscape]) ?? ""])
        // Never a match that picks every service.
        #expect(HIDUtil.setArguments(matching: M(), list: [caps]) == nil)
        #expect(HIDUtil.setArguments(matching: M(vendorID: 1452), list: [caps]) == nil)
    }

    @Test func coversComparesOnlyWhatIsSet() {
        #expect(builtIn.covers(builtIn))
        #expect(!builtIn.covers(usb))
        #expect(M(primaryUsagePage: 1, primaryUsage: 6).covers(usb))
        #expect(!usb.covers(M(primaryUsagePage: 1, primaryUsage: 6)))
    }

    @Test func eachKeyboardGetsItsOwnWrite() {
        let p = plan([1: [caps], 2: [caps]], [1: (builtIn, [capsToEscape]), 2: (usb, [])])
        #expect(p.writes == [HIDUtil.Write(match: builtIn, list: [caps], services: [1]),
                             HIDUtil.Write(match: usb, list: [caps], services: [2])])
        #expect(p.unmatched.isEmpty)
    }

    @Test func identicalKeyboardsShareAWrite() {
        let p = plan([1: [caps], 2: [caps]], [1: (usb, [capsToEscape]), 2: (usb, [capsToEscape])])
        #expect(p.writes == [HIDUtil.Write(match: usb, list: [caps], services: [1, 2])])
        #expect(p.unmatched.isEmpty)
    }

    @Test func aKeyboardThatCantBePickedOutIsLeftAlone() {
        // Same match, different lists: one write would clobber the other's.
        let same = plan([1: [caps], 2: [caps, capsToEscape]], [1: (usb, []), 2: (usb, [capsToEscape])])
        #expect(same.writes.isEmpty)
        #expect(same.unmatched == [1, 2])
        // A vaguer match would also pick the built-in one, which wants to stay as it is.
        let vague = M(primaryUsagePage: 1, primaryUsage: 6)
        let p = plan([2: [caps]], [1: (builtIn, [capsToEscape]), 2: (vague, [])])
        #expect(p.writes.isEmpty)
        #expect(p.unmatched == [2])
        // No primary usage: unusable.
        #expect(plan([1: [caps]], [1: (M(vendorID: 1452), [])]).unmatched == [1])
    }
}

@Suite struct ScrollSourceTests {
    @Test func wheelHasNoPhases() {
        #expect(ScrollSource.classify(scrollPhase: 0, momentumPhase: 0, scrollCount: 0) == .mouse)
    }

    @Test func anyPhaseOrCountMeansTrackpad() {
        #expect(ScrollSource.classify(scrollPhase: 1, momentumPhase: 0, scrollCount: 0) == .trackpad) // began
        #expect(ScrollSource.classify(scrollPhase: 0, momentumPhase: 2, scrollCount: 0) == .trackpad) // momentum
        #expect(ScrollSource.classify(scrollPhase: 0, momentumPhase: 0, scrollCount: 3) == .trackpad)
    }

    @Test func phasedEventsFromMouseDriversAreMouse() {
        #expect(ScrollSource.classify(scrollPhase: 2, momentumPhase: 0, scrollCount: 0, postedByMouseDriver: true) == .mouse)
        #expect(ScrollSource.classify(scrollPhase: 0, momentumPhase: 0, scrollCount: 0, postedByMouseDriver: true) == .mouse)
    }

    @Test func recognisesLogitechDrivers() {
        #expect(ScrollSource.isMouseDriver(executablePath:
            "/Library/Application Support/Logitech.localized/LogiOptionsPlus/logioptionsplus_agent.app/Contents/MacOS/logioptionsplus_agent"))
        #expect(ScrollSource.isMouseDriver(executablePath:
            "/Library/Application Support/Logitech.localized/Logitech Options.localized/LogiMgrDaemon.app/Contents/MacOS/LogiMgrDaemon"))
        #expect(!ScrollSource.isMouseDriver(executablePath: "/Applications/Mos.app/Contents/MacOS/Mos"))
        #expect(!ScrollSource.isMouseDriver(executablePath: ""))
    }
}

@Suite struct CleanerUnlockTests {
    let left: UInt64 = 0x0010_0008 // ⌘ with the left device bit
    let both: UInt64 = 0x0010_0018

    @Test func needsBothCommandKeys() {
        #expect(CleanerUnlock.bothCommandKeys(both))
        #expect(!CleanerUnlock.bothCommandKeys(left))
        #expect(!CleanerUnlock.bothCommandKeys(0))
    }

    @Test func unlocksAfterHoldingFor_exitHold() {
        var u = CleanerUnlock(exitHold: 2)
        u.flagsChanged(left, at: 10)
        #expect(u.progress(at: 11) == 0)
        u.flagsChanged(both, at: 11)
        #expect(u.progress(at: 12) == 0.5)
        #expect(!u.isUnlocked(at: 12.9))
        // More modifier changes while both stay down don't restart the hold.
        u.flagsChanged(both | 0x0004_0001, at: 12.5)
        #expect(u.isUnlocked(at: 13))
    }

    @Test func lettingGoStartsAgain() {
        var u = CleanerUnlock(exitHold: 2)
        u.flagsChanged(both, at: 0)
        u.flagsChanged(left, at: 1.5)
        #expect(u.progress(at: 1.6) == 0)
        u.flagsChanged(both, at: 2)
        #expect(!u.isUnlocked(at: 3.9))
        #expect(u.isUnlocked(at: 4))
    }

    @Test func countdown() {
        #expect(CleanerUnlock.countdown(60) == "1:00")
        #expect(CleanerUnlock.countdown(59.2) == "1:00")
        #expect(CleanerUnlock.countdown(5.01) == "0:06")
        #expect(CleanerUnlock.countdown(0) == "0:00")
        #expect(CleanerUnlock.countdown(-3) == "0:00")
    }
}
