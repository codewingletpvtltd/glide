import AppKit
import Testing
@testable import Glide

struct TakeoverTests {
    private func takes(_ type: CGEventType, key: CGKeyCode = 0, flags: CGEventFlags = [], pid: Int64 = 0,
                       momentum: Int64 = 0) -> Bool {
        let e = CGEvent(source: nil)!
        e.type = type
        e.flags = flags
        e.setIntegerValueField(.keyboardEventKeycode, value: Int64(key))
        e.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return Takeover.isUserTouch(e, ownPID: 4242, hotKey: (49, .maskAlternate))
    }

    @Test(arguments: [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    func pressingClickingOrScrollingTakesOver(type: CGEventType) {
        #expect(takes(type))
    }

    @Test(arguments: [CGEventType.mouseMoved, .keyUp, .flagsChanged, .leftMouseUp])
    func movingThePointerOrLettingGoDoesNot(type: CGEventType) {
        #expect(!takes(type))
    }

    @Test func glidesOwnEventsDoNot() {
        #expect(!takes(.keyDown, pid: 4242))
        #expect(!takes(.leftMouseDown, pid: 4242))
    }

    @Test func theTalkShortcutSteersInsteadOfStopping() {
        #expect(!takes(.keyDown, key: 49, flags: .maskAlternate))
        #expect(takes(.keyDown, key: 49))
    }

    @Test func scrollMomentumFromBeforeDoesNot() {
        #expect(!takes(.scrollWheel, momentum: 2))
    }

    @Test func glideBroughtForwardDuringATaskStepsBackUnlessTheUserDidIt() {
        func stepsBack(working: Bool = true, sinceUserInput: TimeInterval = 30, sinceOwnWindow: TimeInterval = 600, userBusy: Bool = false,
                       sinceLast: TimeInterval = 60) -> Bool {
            ComingForward.stepsBack(working: working, sinceUserInput: sinceUserInput, sinceOwnWindow: sinceOwnWindow, userBusy: userBusy, sinceLast: sinceLast)
        }
        #expect(stepsBack())
        #expect(!stepsBack(working: false))
        #expect(!stepsBack(sinceUserInput: 0.2), "a click into Glide keeps it in front")
        #expect(!stepsBack(sinceOwnWindow: 0.2), "Glide opened a window the user asked for by voice")
        let counted = Set(ComingForward.inputs.map(\.rawValue))
        for released in [CGEventType.leftMouseUp, .rightMouseUp, .otherMouseDown, .otherMouseUp] {
            #expect(counted.contains(released.rawValue), "a long press on Glide in the Dock ends more than a moment after it began")
        }
        #expect(!stepsBack(userBusy: true))
        #expect(!stepsBack(sinceLast: 1), "macOS brought it straight back, so no other app can take the keyboard")
    }

    @Test func theCountStartsOnlyWhenNothingHoldsItAndRunsInFull() {
        var count = ReturnCountdown()
        let start = Date(timeIntervalSince1970: 0)
        func next(_ at: TimeInterval, idle: TimeInterval, busy: Bool = false) -> ReturnCountdown.Next {
            count.next(idle: idle, busy: busy, now: start.addingTimeInterval(at))
        }
        #expect(next(0, idle: 1.9) == .wait)
        #expect(next(1, idle: 60, busy: true) == .wait)
        #expect(next(2, idle: 61) == .goesOn(seconds: 3), "a question just closed: the user still sees the count")
        #expect(next(3.5, idle: 62.5) == .goesOn(seconds: 2))
        #expect(next(4, idle: 0.2) == .wait)
        #expect(next(6, idle: 2.2) == .goesOn(seconds: 3))
        #expect(next(9, idle: 5.2) == .go)
    }
}

@MainActor
struct GoingOnAfterTakeoverTests {
    private func pausedByUse(afterANo: Bool = false) -> AppDelegate {
        let app = AppDelegate()
        if afterANo { app.answered("Send it?", yes: false) }
        app.ui = ScreenUI(desktop: MacDesktop(), headless: true)
        app.typing = Dictate(ui: app.ui)
        app.listener = Listener()
        app.pointer = GlidePointer()
        app.stopVoice = {}
        app.working = true
        app.idleTime = { 60 }
        app.yieldToUser(auto: true)
        return app
    }

    @Test func theBarCountsDownAndTheTaskGoesOn() async {
        let app = pausedByUse()
        defer { app.working = false }
        #expect(app.hold.on)
        #expect(await TestSetup.until(3) { app.ui.model.text.hasPrefix("Paused. Going on in ") })
        #expect(app.ui.model.mode == .paused && app.hold.on, "Resume and Stop are there while it counts")
        #expect(await TestSetup.until(6) { !app.hold.on })
        #expect(app.ui.model.mode == .working)
    }

    @Test func itWaitsWhileTheUserTypesToGlide() async throws {
        let app = pausedByUse()
        defer { app.working = false }
        // Opened again all along: the user changing app, or another test's change of Space, closes every box there is.
        for _ in 0..<9 {
            app.ui.showInput()
            try await Task.sleep(for: .seconds(0.5))
        }
        #expect(app.hold.on)
        app.ui.closeInput()
        #expect(await TestSetup.until(6) { !app.hold.on })
    }

    @Test(arguments: [false, true])
    func afterANoItWaitsForTheUser(noCameFirst: Bool) async throws {
        let app = pausedByUse(afterANo: noCameFirst)
        defer { app.working = false }
        if !noCameFirst { app.answered("Send it?", yes: false) }
        try await Task.sleep(for: .seconds(4.5))
        #expect(app.hold.on)
        #expect(app.ui.model.text == "Paused. Esc again to stop")
    }

    @Test func aPauseByHandAndALockEndTheCount() async throws {
        for away in [false, true] {
            let app = pausedByUse()
            defer { app.working = false }
            app.yieldToUser(auto: false, away: away)
            try await Task.sleep(for: .seconds(4.5))
            #expect(app.hold.on)
        }
    }
}
