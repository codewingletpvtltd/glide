import Foundation
import Testing
@testable import Glide

/// The app with no microphone, voice, AI or window on the screen.
@MainActor
private func testApp(working: Bool = false) -> AppDelegate {
    let app = AppDelegate()
    app.ui = ScreenUI(desktop: MacDesktop(), headless: true)
    app.typing = Dictate(ui: app.ui)
    app.listener = Listener()
    app.pointer = GlidePointer()
    app.stopVoice = {}
    app.wantsHandsFree = { true }
    app.working = working
    return app
}

/// The start of a hands-free request that broke off, and requests heard while a task is ending.
@MainActor
struct HalfSaidRequestTests {
    private func app(working: Bool = false) -> AppDelegate {
        let app = testApp(working: working)
        app.unfinished = "send it to"
        return app
    }

    @Test func stoppingDropsIt() {
        let app = app()
        app.stopTask(by: "escape")
        #expect(app.unfinished == nil)
    }

    @Test func escDropsItAlsoWithNoTaskRunning() {
        let app = app()
        app.escapePressed(answers: true)
        #expect(app.unfinished == "send it to", "that Esc was a No to a card")
        let other = self.app()
        other.escapePressed(answers: false)
        #expect(other.unfinished == nil)
    }

    /// Glide's two key monitors see one Esc in either order.
    @Test(arguments: [true, false])
    func theEscThatEndsVoiceTypingLeavesTheTaskAlone(voiceTypingFirst: Bool) {
        let app = app(working: true)
        defer { app.working = false }
        #expect(app.hold.take())
        _ = app.typing.press.down(at: 0)
        if voiceTypingFirst { #expect(app.typing.takeEscape()) }
        app.escapePressed(answers: false)
        #expect(app.typing.takeEscape(), "the same press, seen by the other monitor")
        #expect(!app.typing.press.active && app.hold.on && !app.stopping)
    }

    @Test func pausingDropsItButTouchingTheMacDoesNot() {
        let app = app(working: true)
        defer { app.working = false }
        app.yieldToUser(auto: true)
        #expect(app.unfinished == "send it to")
        // `away` pauses without the sound.
        app.yieldToUser(auto: false, away: true)
        #expect(app.unfinished == nil)
    }

    @Test func givingUpOnTheRestDropsIt() async {
        let app = app(working: true)
        defer { app.working = false }
        app.calm.on = true
        app.waitForRest(of: "send it to", after: 0)
        #expect(await TestSetup.until(3) { app.unfinished == nil })
    }

    @Test func aNewChatDropsItAndStopsTheVoice() {
        let app = app()
        var stops = 0
        app.stopVoice = { stops += 1 }
        app.newConversation()
        #expect(app.unfinished == nil)
        #expect(stops == 1)
    }

    /// The queue is not run after a stop, so a request in it would wait for some later task to end.
    @Test func aRequestHeardWhileAStopIsLandingRunsRightAfterIt() async {
        let app = testApp(working: true)
        defer { app.working = false }
        app.stopping = true
        app.earlyVerdict.start(.init(text: "open the mail", working: true)) { .next }
        app.heard("open the mail")
        #expect(await TestSetup.until(3) { app.requests.count + app.afterStop.count > 0 })
        #expect(app.afterStop.map(\.item.text) == ["(heard hands-free) open the mail"])
    }
}

@MainActor
struct SavedTaskByVoiceTests {
    private func app() -> AppDelegate {
        let app = testApp(working: true)
        app.stepsRunning = SavedTask(name: "Morning setup", steps: [TaskStep(kind: .command, text: "sleep 60")])
        app.scriptTask = Task {}
        return app
    }

    @Test func askingWhatItDoesIsNotQueued() async {
        let app = app()
        defer { app.working = false }
        app.earlyVerdict.start(.init(text: "what are you doing", working: true)) { .status }
        app.heard("what are you doing")
        #expect(!(await TestSetup.until(0.5) { app.requests.count > 0 }))
    }

    @Test func stopEndsTheWaitForAnAnswerAtOnce() async throws {
        let app = app()
        defer { app.working = false }
        let wait = Task { await app.waitForReply("Which account?") }
        await Task.yield()
        #expect(await TestSetup.until(3) { app.awaitingReply })
        app.stopTask(by: "escape")
        try #require(!app.awaitingReply)
        #expect(await wait.value == .stopped)
        #expect(!app.stopping, "no agent task runs that could end the stop")
    }

    @Test func aPauseHoldsTheNextStepUntilTheUserResumes() async {
        let app = app()
        defer { app.working = false }
        #expect(app.hold.take())
        var wentOn = false
        let wait = Task {
            await app.waitUntilUsable()
            wentOn = true
        }
        #expect(!(await TestSetup.until(0.8) { wentOn }))
        app.hold.release()
        await wait.value
        #expect(wentOn)
    }

    @Test func pausingACommandSaysThatItCannotBePaused() {
        let app = app()
        defer { app.working = false }
        app.heard("pause")
        #expect(app.ui.model.text == "This step can't be paused. Esc stops the task.")
    }
}

/// What the app does around a terminal agent's session.
@MainActor
struct TerminalSessionTests {
    @MainActor private final class Session {
        let app = testApp()
        let lease = OutsideLease()
        let dir = TestSetup.workdir()
        var cards = 0

        init() {
            let defaults = TestSetup.defaults()
            OutsideApproval.grant("claude-code", in: defaults)
            app.outside = OutsideControl(
                desktop: MacDesktop(), presenter: app.ui, fileURL: dir.appendingPathComponent("outside.json"),
                log: OutsideLog(url: dir.appendingPathComponent("outside.log")), lease: lease, isEnabled: { true },
                startCard: { [unowned self] _ in
                    self.cards += 1
                    return .yes
                }, isAllowed: { true }, defaults: defaults)
            app.outside.setClient(session: "s", name: "claude-code")
        }

        deinit { try? FileManager.default.removeItem(at: dir) }

        func start() async {
            _ = await app.outside.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false)
        }
    }

    @Test func itsEndTurnsOffDontInterruptAndTheBusyMark() async {
        let s = Session(), marker = Journal.home.appendingPathComponent("busy").path
        await s.start()
        s.app.outsideLeaseStarted("claude-code")
        #expect(FileManager.default.fileExists(atPath: marker))
        s.app.calm.on = true
        _ = s.lease.end()
        s.app.outsideLeaseEnded("done")
        #expect(!s.app.calm.on)
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func dontInterruptDropsAHalfSaidRequestDuringIt() async {
        let s = Session()
        await s.start()
        s.app.calm.on = true
        s.app.unfinished = "send it to"
        s.app.waitForRest(of: "send it to", after: 0)
        #expect(await TestSetup.until(3) { s.app.unfinished == nil })
        #expect(s.app.requests.count == 0)
    }

    @Test func thePointerIsHiddenWhenIdleButNotUnderATaskOrAnAgent() async {
        let s = Session()
        var hides = 0
        s.app.hidePointer = { hides += 1 }
        await s.start()
        s.app.goIdle()
        #expect(hides == 0, "an agent has control")
        _ = s.lease.end()
        s.app.working = true
        s.app.goIdle()
        s.app.working = false
        #expect(hides == 0, "a task runs")
        s.app.goIdle()
        #expect(hides == 1)
    }

    @Test func onlyAStopByTheUserTakesItsPermissionBack() async {
        let s = Session()
        await s.start()
        _ = s.lease.end()
        s.app.stopTask(by: "stuck")
        await s.start()
        #expect(s.lease.isActive && s.cards == 0)
        _ = s.lease.end()
        s.app.stopTask(by: "escape")
        await s.start()
        #expect(s.cards == 1)
    }
}
