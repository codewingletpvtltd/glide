import AppKit
import Testing
@testable import Glide

/// What a pause, a stop and a lock leave behind for the requests that wait and for the bar.
@MainActor
struct PauseAndQueueTests {
    /// The app with an AI that never starts: its answers are given to `handle` here.
    private func app() -> AppDelegate {
        _ = NSApplication.shared
        let app = AppDelegate()
        app.ui = ScreenUI(desktop: MacDesktop(), headless: true)
        app.typing = Dictate(ui: app.ui)
        app.listener = Listener()
        app.pointer = GlidePointer()
        app.stopVoice = {}
        app.wantsHandsFree = { true }
        app.safety = SafetyGate(askBeforeSending: { false }, ultraFree: { false }, unrestricted: { false })
        let desktop = MacDesktop()
        app.agent = Agent(desktop: desktop, server: MCPServer(tools: Tools(desktop: desktop, presenter: app.ui)), model: "test", provider: .claude,
                          resolve: { _ in throw GlideError("no AI in tests") }, workdir: TestSetup.workdir())
        return app
    }

    private func clean(_ app: AppDelegate) {
        app.working = false
        app.stopTask(by: "stuck")
        ChatLog.shared.later = nil
        ContinueStore.shared.remove()
        app.agent.shutdown()
    }

    /// A terminal agent's session on `app`, allowed without a card.
    private func terminalSession(on app: AppDelegate) async -> OutsideLease {
        let lease = OutsideLease(), dir = TestSetup.workdir(), defaults = TestSetup.defaults()
        OutsideApproval.grant("claude-code", in: defaults)
        app.outside = OutsideControl(
            desktop: MacDesktop(), presenter: app.ui, fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")), lease: lease, isEnabled: { true },
            startCard: { _ in .yes }, isAllowed: { true }, defaults: defaults)
        app.outside.setClient(session: "s", name: "claude-code")
        _ = await app.outside.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false)
        app.outsideLeaseStarted("claude-code")
        return lease
    }

    @Test func aTaskThatEndsWhilePausedByHandHoldsWhatWaits() async throws {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.doNext("sort my photos by the year on them")
        app.doNext("then rename them", partlyDone: true)
        app.yieldToUser(auto: false)
        app.handle(.finished("Done."))
        #expect(app.queueHeld && ChatLog.shared.waitingHeld)
        #expect(ChatLog.shared.waiting.map(\.text) == ["then rename them", "sort my photos by the year on them"], "in the order they will run")
        try await Task.sleep(for: .seconds(1.6))
        #expect(app.requests.count == 1 && app.afterStop.count == 1 && !app.working)
    }

    @Test func aTerminalSessionThatEndsWhilePausedByHandHoldsWhatWaits() async throws {
        let app = app()
        defer { clean(app) }
        let lease = await terminalSession(on: app)
        app.doNext("sort my photos by the year on them")
        app.doNext("then rename them", partlyDone: true)
        app.yieldToUser(auto: false)
        _ = lease.end()
        app.outsideLeaseEnded("end_control")
        #expect(app.queueHeld && ChatLog.shared.waitingHeld)
        try await Task.sleep(for: .seconds(1.6))
        #expect(app.requests.count == 1 && app.afterStop.count == 1 && !app.working)
    }

    @Test func aHoldLeftByAnOldFailureDoesNotKeepWhatIsAskedDuringATerminalSession() async {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.handle(.failed(FriendlyError.offline))
        #expect(app.queueHeld)
        let lease = await terminalSession(on: app)
        app.doNext("sort my photos by the year on them")
        _ = lease.end()
        app.outsideLeaseEnded("end_control")
        #expect(!app.queueHeld)
        #expect(await TestSetup.until(4) { app.requests.count == 0 && app.working })
    }

    @Test func droppingWhatWaitsEndsItsHold() {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.doNext("sort my photos by the year on them")
        app.handle(.failed(FriendlyError.offline))
        #expect(app.queueHeld)
        app.stopTask(by: "menu")
        #expect(app.requests.count == 0 && !app.queueHeld && !ChatLog.shared.waitingHeld)
    }

    @Test func removingTheLastOneThatWaitsEndsItsHold() throws {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.doNext("sort my photos by the year on them")
        app.doNext("then rename them", partlyDone: true)
        app.handle(.failed(FriendlyError.offline))
        #expect(app.queueHeld && app.afterStop.count == 1, "it would only fail the same way")
        app.removeWaiting(try #require(app.afterStop.first).item.id)
        #expect(app.queueHeld && app.afterStop.isEmpty, "one still waits")
        app.removeWaiting(try #require(app.requests.waiting.first).id)
        #expect(app.requests.count == 0 && !app.queueHeld && !ChatLog.shared.waitingHeld)
    }

    @Test func stoppingAPausedTaskLeavesTheWordsBeingSaidOnTheBar() {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.yieldToUser(auto: false)
        app.ui.showDictating("Listening")
        app.stopTask(by: "menu")
        #expect(app.ui.model.mode == .dictating)
        app.handle(.stopped(byAgent: false))
    }

    @Test func stoppingAPausedTaskTakesPausedAndResumeOffTheBar() {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.yieldToUser(auto: false)
        #expect(app.ui.model.mode == .paused)
        app.stopTask(by: "menu")
        #expect(app.ui.model.mode == .working && app.ui.model.text == "Stopping")
        app.handle(.stopped(byAgent: false))
    }

    @Test func aLockDuringAPauseByHandDoesNotSayItWillGoOnByItself() {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.yieldToUser(auto: false)
        app.yieldToUser(auto: false, away: true)
        #expect(app.ui.model.text == "Paused. Esc again to stop")
    }

    /// Glide can be reopened behind the lock screen, where no lock notice comes.
    @Test func nothingStartsBehindALockScreenThatWasNeverAnnounced() {
        let app = app()
        defer { clean(app) }
        app.startAgent(app.agent, "tidy my inbox")
        app.doNext("sort my photos by the year on them")
        app.handle(.failed(FriendlyError.offline))
        app.desktop.sessionUsable = { false }
        app.resumeQueue()
        #expect(app.queueHeld && app.requests.count == 1)
    }

    @Test func wordsHeardHandsFreeStartNothingWhileTheAskKeyIsHeld() async {
        let app = app()
        defer { clean(app) }
        let words = "send the report to"
        app.opened = .success(())
        app.earlyVerdict.start(.init(text: words, working: false)) { .wait }
        app.heard(words)
        #expect(!(await TestSetup.until(1) { app.unfinished != nil }))
        app.opened = nil
        app.earlyVerdict.start(.init(text: words, working: false)) { .wait }
        app.heard(words)
        #expect(await TestSetup.until(3) { app.unfinished == words }, "the same words are taken once the key is up")
        app.unfinished = nil
    }

    @Test func voiceTypingIsOnlyCopiedBehindTheLockScreen() {
        func plan(sessionUsable: Bool) -> TextInsert.Plan {
            Dictate.plan(copyOnly: false, samePlace: true, microphoneFree: true, sessionUsable: sessionUsable, ownField: true, working: false, focus: { nil })
        }
        #expect(plan(sessionUsable: true) == .paste)
        #expect(plan(sessionUsable: false) == .copy)
    }
}
