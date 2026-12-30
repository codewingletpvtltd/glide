import AppKit
import SwiftUI
import Testing
@testable import Glide

@MainActor
struct AccessibilityTests {
    private func press(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [], window: Int = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    /// The shortcut is held only while the card is open, starts on the button that says no, and Tab moves on from it.
    @Test func theCardShortcutReachesTheButtons() async {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        var held: [Bool] = []
        ui.onCardKey = { held.append($0); return $0 }
        let task = Task { await ui.confirm("Start?", canChange: false, requireHardwareEvent: true, disableShortcuts: true) }
        defer { ui.beginTask() }
        #expect(await TestSetup.until(3) { ui.confirming })
        #expect(held.last == true)
        ui.focusCard()
        let panel = NSApp.windows.first { $0.isVisible && $0.firstResponder is GlideButton }
        #expect((panel?.firstResponder as? GlideButton)?.title == "Not now")
        (panel?.firstResponder as? GlideButton)?.keyDown(with: press(48, "\t"))
        #expect((panel?.firstResponder as? GlideButton)?.title == "Do it")
        ui.answer(.no)
        #expect(await task.value == .no)
        #expect(held.last == false)
    }

    @Test func yourTurnCardsTakeTheKeyboardOnlyWhenAsked() async {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        let task = Task { await ui.handOver("Sign in", seconds: 60) }
        defer { ui.beginTask() }
        #expect(await TestSetup.until(3) { ui.handingOver })
        let cards = { NSApp.windows.filter { $0.isVisible && $0.firstResponder is GlideButton } }
        #expect(cards().isEmpty)
        ui.focusCard()
        #expect((cards().first?.firstResponder as? GlideButton)?.title == "Stop")
        ui.cancelConfirm()
        #expect(await task.value == .noAnswer)
    }

    @Test func tabLeavesTheMessageBox() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        let field = MessageField.Field(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let next = NSTextView(frame: NSRect(x: 0, y: 50, width: 300, height: 40))
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(next)
        field.nextKeyView = next
        next.nextKeyView = field
        window.makeFirstResponder(field)
        field.insertTab(nil)
        #expect(field.string.isEmpty && window.firstResponder === next)
    }

    @Test func tabIsNotTypedIntoAMultiLineBox() async {
        final class Box { var text = "" }
        let box = Box()
        let host = NSHostingView(rootView: GlideTextBox("Note", text: Binding(get: { box.text }, set: { box.text = $0 }), height: 80))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: .titled, backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func editor(in view: NSView) -> NSTextView? { view as? NSTextView ?? view.subviews.lazy.compactMap(editor).first }
        #expect(await TestSetup.until(3) { editor(in: host) != nil })
        guard let text = editor(in: host) else { return }
        window.makeFirstResponder(text)
        window.sendEvent(press(48, "\t", window: window.windowNumber))
        window.sendEvent(press(0, "a", window: window.windowNumber))
        #expect(await TestSetup.until(3) { !text.string.isEmpty })
        #expect(text.string == "a")
    }

    @Test func voiceOverGetsLonger() {
        #expect(ScreenUI.cardSeconds(90, voiceOver: false) == 10)
        #expect(ScreenUI.cardSeconds(90, voiceOver: true) == 60)
        #expect(ScreenUI.cardSeconds(3000, voiceOver: true) == 600)
        #expect(ConfirmCountdown.duration(voiceOver: true) > ConfirmCountdown.duration(voiceOver: false))
    }

    @Test func aShortcutButtonNamesWhatItChanges() {
        #expect(Shortcuts.buttonName("Open the chat", "⌃⌥C") == "Open the chat: Control + Option + C")
        #expect(Shortcuts.buttonName("Open the chat", nil) == "Set key for Open the chat")
    }
}
