import Carbon.HIToolbox
import Testing
@testable import TeaKit

@Suite struct HotkeyPlanTests {
    private func key(_ combo: String) throws -> BindingKey {
        try KeyCombo.parse(combo, superModifiers: [.control, .command]).get().bindingKey
    }

    @Test func modifiersMatchCarbons() throws {
        #expect(try key("cmd-a").carbonModifiers == UInt32(cmdKey))
        #expect(try key("shift-a").carbonModifiers == UInt32(shiftKey))
        #expect(try key("alt-a").carbonModifiers == UInt32(optionKey))
        #expect(try key("ctrl-a").carbonModifiers == UInt32(controlKey))
        #expect(try key("super-shift-1").carbonModifiers == UInt32(controlKey | cmdKey | shiftKey))
        #expect(try key("f12").carbonModifiers == 0)
    }

    /// Every key and modifier set gets an ID of its own that leads back to it.
    @Test func idsRoundTrip() {
        var seen: Set<UInt32> = []
        for code in Set(KeyCombo.keyCodes.values) {
            for raw in UInt8(0)..<16 {
                let k = BindingKey(keyCode: code, modifiers: .init(rawValue: raw))
                #expect(BindingKey(hotkeyID: k.hotkeyID) == k)
                #expect(seen.insert(k.hotkeyID).inserted)
            }
        }
    }

    @Test func aReloadOnlyTouchesWhatChanged() throws {
        let (h, j, v) = try (key("super-h"), key("super-j"), key("ctrl-shift-v"))
        let changes = HotkeyChanges(from: [h, v], to: [v, j])
        #expect(changes.remove == [h])
        #expect(changes.add == [j])
        let same = HotkeyChanges(from: [h, v], to: [v, h])
        #expect(same.remove.isEmpty && same.add.isEmpty)
    }

    /// Secure Input came on mid-hold: Carbon reports the next repeat as a press.
    @Test func aHoldTheTapStartedIsNotANewPress() throws {
        let one = try key("ctrl-1")
        let tap = SwallowedPress(keyCode: one.keyCode, keyUps: 7, time: 100, isRepeat: false)
        func held(_ key: BindingKey, ups: UInt32, after t: TimeInterval) -> Bool {
            tap.isStillHeld(as: key, keyUps: ups, at: 100 + t, repeatDelay: 0.25)
        }
        #expect(held(one, ups: 7, after: 0.25))
        #expect(held(one, ups: 7, after: 0.6)) // the main thread was busy
        #expect(held(try key("ctrl-shift-1"), ups: 7, after: 0.25)) // ⇧ added while holding
        #expect(!held(one, ups: 8, after: 0.25)) // let go and pressed again
        #expect(!held(try key("ctrl-2"), ups: 7, after: 0.25)) // another key
        #expect(!held(one, ups: 7, after: 0.15)) // too soon for a repeat: the count is late
    }

    @Test func betweenRepeatsThereIsNoDelay() throws {
        let one = try key("ctrl-1")
        let tap = SwallowedPress(keyCode: one.keyCode, keyUps: 7, time: 100, isRepeat: true)
        #expect(tap.isStillHeld(as: one, keyUps: 7, at: 100.03, repeatDelay: 0.25))
    }

    @Test func repeatsWhileHeld() throws {
        let h = try key("super-h")
        var r = HotkeyRepeat()
        r.pressed(h, repeats: true)
        #expect(r.next(secureInput: true, modifiers: h.modifiers) == h)
        #expect(r.next(secureInput: true, modifiers: h.modifiers) == h)
        r.released(h)
        #expect(r.next(secureInput: true, modifiers: h.modifiers) == nil)
    }

    @Test func bindingsThatDontRepeatFireOnce() throws {
        let v = try key("ctrl-shift-v")
        var r = HotkeyRepeat()
        r.pressed(v, repeats: false)
        #expect(r.next(secureInput: true, modifiers: v.modifiers) == nil)
    }

    /// The binding moved the focus out of the password field: the tap has the key now, and
    /// going back into one mid-hold doesn't start this again.
    @Test func handsOverToTheTapWhenSecureInputEnds() throws {
        let h = try key("super-h")
        var r = HotkeyRepeat()
        r.pressed(h, repeats: true)
        #expect(r.next(secureInput: false, modifiers: h.modifiers) == nil)
        #expect(r.next(secureInput: true, modifiers: h.modifiers) == nil)
    }

    @Test func stopsWhenTheModifiersChange() throws {
        let h = try key("super-h")
        for held: KeyCombo.Modifiers in [[], [.control], [.control, .command, .shift]] {
            var r = HotkeyRepeat()
            r.pressed(h, repeats: true)
            #expect(r.next(secureInput: true, modifiers: held) == nil)
        }
    }

    @Test func onlyTheLastKeyPressedRepeats() throws {
        let (h, j, v) = try (key("super-h"), key("super-j"), key("super-v"))
        var r = HotkeyRepeat()
        r.pressed(h, repeats: true)
        r.pressed(j, repeats: true)
        r.released(h)
        #expect(r.held == j)
        r.pressed(v, repeats: false)
        #expect(r.held == nil)
    }

    @Test func aBindingRemovedWhileHeldStops() throws {
        let (h, j) = try (key("super-h"), key("super-j"))
        var r = HotkeyRepeat()
        r.pressed(h, repeats: true)
        r.unregistered([j])
        #expect(r.held == h)
        r.unregistered([h])
        #expect(r.held == nil)
    }
}
