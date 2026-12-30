import Carbon.HIToolbox
import Foundation
import Testing
@testable import Glide

struct ShortcutsTests {
    @Test func aTakenKeyIsRefusedWhileAnotherCanStillBePressed() {
        let ask = Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧Space")
        let free = Shortcut(code: UInt32(kVK_F5), modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧F5")
        #expect(Shortcuts.conflict(ask, for: .openChat, askKey: ask, isFree: { _ in true })?.contains("Ask Glide") == true)
        #expect(Shortcuts.conflict(free, for: .openChat, askKey: ask, isFree: { _ in false })?.contains("Another app") == true)
        #expect(Shortcuts.conflict(free, for: .openChat, askKey: ask, isFree: { _ in true }) == nil)
    }

    @Test func standardKeysApplyUntilChanged() {
        let d = TestSetup.defaults()
        #expect(Shortcuts.shortcut(for: .toggleGlide, d)?.label == "⌃⌥G")
        #expect(Shortcuts.shortcut(for: .openChat, d)?.code == 8)
        #expect(Shortcuts.shortcut(for: .newChat, d) == nil)
    }

    @Test func whatIsOffIsNamedWithTheKeyThatBringsItBack() {
        let now = Date(), later = now.addingTimeInterval(60)
        let assistantOff = Shortcuts.whyOff(Power(assistant: false, dictation: true), at: now)
        #expect(assistantOff.hasPrefix("The assistant is off. "))
        #expect(!assistantOff.contains(Shortcuts.turnOnHint) || Shortcuts.label(.toggleGlide) == nil, "the main key would turn voice typing off")
        #expect(Shortcuts.whyOff(Power(assistant: false, dictation: false), at: now) == "Glide is off. \(Shortcuts.turnOnHint)")
        #expect(Shortcuts.whyOff(Power(assistant: true, dictation: true, main: false), at: now) == "Glide is off. \(Shortcuts.turnOnHint)")
        #expect(Shortcuts.whyOff(Power(assistant: true, dictation: true, pausedUntil: later), at: now) == "Glide is paused. \(Shortcuts.turnOnHint)")
        #expect(Shortcuts.offState(Power(assistant: true, dictation: true, main: false, pausedUntil: later), at: now) == "Glide is off")
    }

    @Test func keySymbolsAreSpelledOut() {
        #expect(Shortcuts.spelled("⌃⌥G") == "Control + Option + G")
        #expect(Shortcuts.spelled("right ⌥") == "right Option")
        #expect(Shortcuts.spelled("⌥Space", withSymbols: true) == "Option (⌥) + Space")
        #expect(Shortcuts.spelled("fn") == "fn")
        #expect(Shortcuts.caps("⌃⌥G") == ["⌃", "⌥", "G"])
        #expect(Shortcuts.caps("⌥Space") == ["⌥", "Space"])
        #expect(Shortcuts.caps("F5") == ["F5"])
    }

    @Test func aChosenKeyIsKeptAndClearingSticks() {
        let d = TestSetup.defaults()
        Shortcuts.set(Shortcut(code: 8, modifiers: 256, label: "⌘C"), for: .openChat, d)
        #expect(Shortcuts.shortcut(for: .openChat, d)?.label == "⌘C")
        Shortcuts.set(nil, for: .toggleGlide, d)
        #expect(Shortcuts.shortcut(for: .toggleGlide, d) == nil)
    }

    @Test func theStandardKeyCanBeBroughtBack() {
        let d = TestSetup.defaults()
        #expect(!Shortcuts.isCustom(.openChat, d))
        Shortcuts.set(nil, for: .openChat, d)
        #expect(Shortcuts.isCustom(.openChat, d))
        Shortcuts.reset(.openChat, d)
        #expect(!Shortcuts.isCustom(.openChat, d))
        #expect(Shortcuts.shortcut(for: .openChat, d)?.label == GlideAction.openChat.standard?.label)
        Shortcuts.set(Shortcut(code: 45, modifiers: 6144, label: "⌃⌥N"), for: .newChat, d)
        #expect(!Shortcuts.isCustom(.newChat, d), "there is no standard key to go back to")
    }

    @Test(arguments: [
        (kVK_ANSI_C, cmdKey, "⌘C"), (kVK_ANSI_K, cmdKey, "⌘K"), (kVK_ANSI_Z, cmdKey | shiftKey, "⇧⌘Z"), (kVK_ANSI_4, cmdKey | shiftKey, "⇧⌘4"),
        (kVK_Tab, cmdKey, "⌘Tab"), (kVK_ANSI_A, controlKey, "⌃A"), (kVK_LeftArrow, optionKey, "⌥←"), (kVK_ANSI_E, optionKey, "⌥E"),
        (kVK_Space, controlKey, "⌃Space"),
    ])
    func keysEveryAppNeedsAreRefused(code: Int, modifiers: Int, label: String) throws {
        let system = [(code: UInt32(kVK_Space), modifiers: UInt32(controlKey))]
        let why = try #require(Shortcuts.refusal(Shortcut(code: UInt32(code), modifiers: UInt32(modifiers), label: label), system: system))
        #expect(why.hasPrefix(label))
    }

    @Test func glidesOwnKeysAndFreeOnesAreAllowed() {
        let free = [Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥Space"),
                    Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥Space"),
                    Shortcut(code: UInt32(kVK_F5), modifiers: 0, label: "F5")]
        for s in GlideAction.allCases.compactMap(\.standard) + free { #expect(Shortcuts.refusal(s, system: []) == nil, "\(s.label)") }
    }

    @Test func hotKeyIDsRoundTrip() {
        for action in GlideAction.allCases { #expect(GlideAction.from(hotKeyID: action.hotKeyID) == action) }
        #expect(GlideAction.from(hotKeyID: 1) == nil)
        #expect(GlideAction.from(hotKeyID: AppDelegate.escapeKeyID) == nil)
    }

    @Test func removingComplexModeMovedNoOtherKey() {
        #expect(GlideAction.newChat.hotKeyID == 15)
        #expect(GlideAction.from(hotKeyID: 16) == nil)
        #expect(GlideAction.toggleHandsFree.hotKeyID == 17)
        #expect(GlideAction.skipSpeech.hotKeyID == 22)
        #expect([GlideAction.attachWindow, .pasteLast, .editSelection].map(\.hotKeyID) == [25, 26, 27])
    }
}
