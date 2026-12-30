import AppKit

/// Stops the task when the user presses a key, clicks or scrolls while Glide is acting.
/// Moving the pointer does not count: Glide has its own, so the user's stays free.
/// A global monitor never sees events for Glide's own windows, so its buttons and input field are unaffected.
@MainActor
final class Takeover {
    private var monitor: Any?

    func start(hotKey: @escaping () -> (CGKeyCode, CGEventFlags), onTouch: @escaping (_ kind: String) -> Void) {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        // Started again once Accessibility is granted; one monitor only.
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            guard let e = event.cgEvent, Self.isUserTouch(e, ownPID: Int64(getpid()), hotKey: hotKey()) else { return }
            let kind = event.type == .keyDown ? (event.keyCode == 53 ? "escape" : "key") : event.type == .scrollWheel ? "scroll" : "click"
            MainActor.assumeIsolated { onTouch(kind) }
        }
    }

    nonisolated static func isUserTouch(_ event: CGEvent, ownPID: Int64, hotKey: (CGKeyCode, CGEventFlags)) -> Bool {
        guard event.getIntegerValueField(.eventSourceUnixProcessID) != ownPID else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return true
        case .scrollWheel:
            return event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
        case .keyDown:
            let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
            let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            return code != hotKey.0 || modifiers != hotKey.1
        default:
            return false
        }
    }
}

/// Glide became the front app while a task runs. macOS does that by itself when the app in front quits or closes its
/// last window, and the task's next keys would then go to a Glide window.
enum ComingForward {
    /// A click or key this recent brought Glide forward.
    static let byHand: TimeInterval = 1.5
    /// macOS may bring Glide straight back when no other app can take the keyboard.
    static let again: TimeInterval = 3
    /// What the user's hand does. A release counts: a long press on Glide in the Dock brings it forward only then.
    static let inputs: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                                        .keyDown, .flagsChanged]
    @MainActor private static var opened = Date.distantPast
    @MainActor static var sinceOwnWindow: TimeInterval { Date().timeIntervalSince(opened) }

    /// Brings Glide forward for a window of its own. The user may have asked for it by voice, or a while ago when the
    /// window was slow to build, so no click or key says that this was wanted.
    @MainActor static func forOwnWindow() {
        opened = Date()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// `userBusy`: the user types in Glide, answers a card or a dialog, or uses VoiceOver or Switch Control, whose
    /// presses are not seen as real ones.
    static func stepsBack(working: Bool, sinceUserInput: TimeInterval, sinceOwnWindow: TimeInterval, userBusy: Bool, sinceLast: TimeInterval) -> Bool {
        working && !userBusy && sinceUserInput > byHand && sinceOwnWindow > byHand && sinceLast > again
    }
}

/// When a task paused by the user's own use of the Mac goes on. The count is always seen in full, also when what kept
/// Glide waiting was a question or dictation rather than a hand on the mouse.
struct ReturnCountdown {
    enum Next: Equatable { case wait, goesOn(seconds: Int), go }

    static let quiet: TimeInterval = 2
    static let count: TimeInterval = 3
    private var freeSince: Date?

    /// `busy`: the user is not touching the Mac, but Glide must not go on yet.
    mutating func next(idle: TimeInterval, busy: Bool, now: Date) -> Next {
        guard !busy, idle >= Self.quiet else {
            freeSince = nil
            return .wait
        }
        let since = freeSince ?? now
        freeSince = since
        let left = Self.count - now.timeIntervalSince(since)
        return left > 0 ? .goesOn(seconds: Int(left.rounded(.up))) : .go
    }
}
