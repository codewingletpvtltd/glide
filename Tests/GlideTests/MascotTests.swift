import AppKit
import Testing
@testable import Glide

struct MascotStateTests {
    @Test func aCardShowsOverTheTaskAndGivesWayToItAgain() {
        var s = MascotState()
        s.step("Chrome: filling the form")
        #expect(s.mood == .working && s.words == "Chrome: filling the form" && s.isRunning)
        s.card(open: true)
        #expect(s.mood == .asking && s.needsUser && s.words == MascotState.answerCard && s.isRunning)
        s.card(open: false)
        #expect(s.mood == .working && s.words == "Chrome: filling the form")
        s.pause("Paused")
        #expect(s.mood == .paused && s.isRunning)
    }

    @Test func aQuestionStaysUntilTheTaskGoesOn() {
        var s = MascotState()
        s.step("Looking")
        s.end("Which address?", asks: true, choices: ["Home", "Work"])
        s.rest()
        #expect(s.mood == .asking && s.question == "Which address?" && s.choices == ["Home", "Work"] && !s.isRunning)
        s.step("Typing the address")
        #expect(s.mood == .working && s.question == nil && s.choices.isEmpty)
    }

    @Test func everyEndRestsAndOnlyAGoodOneIsDone() {
        for (failed, stopped, mood) in [(false, false, MascotMood.done), (true, false, .problem), (false, true, .resting)] {
            var s = MascotState()
            s.step("x")
            s.end("", asks: false, failed: failed, stopped: stopped)
            #expect(s.mood == mood && !s.words.isEmpty)
            s.rest()
            #expect(s.mood == .resting && s.words.isEmpty)
        }
    }

    @Test func aMessageCoversTheWordsButNotTheQuestion() {
        var s = MascotState()
        s.end("Which address?", asks: true, choices: ["Home"])
        s.message = "I didn't catch that"
        #expect(s.words == "I didn't catch that" && s.question == "Which address?" && s.choices == ["Home"] && s.mood == .asking)
        s.message = nil
        #expect(s.words == "Which address?")
    }

    @Test func stepsAreKeptOnceEachAndNotWithoutEnd() {
        var s = MascotState()
        for i in 0..<100 {
            s.step("step \(i)")
            s.step("step \(i)")
        }
        #expect(s.steps.count == MascotState.mostSteps && s.steps.last == "step 99")
        s.begin()
        #expect(s == MascotState())
    }

    /// Never by colour alone, and in words for VoiceOver.
    @Test func eachStateThatNeedsNoticingHasASignOfItsOwn() {
        let signs = MascotMood.allCases.compactMap(\.sign)
        #expect(signs.count == 4 && Set(signs).count == 4)
        for sign in signs { #expect(NSImage(systemSymbolName: sign, accessibilityDescription: nil) != nil) }
        #expect(Set(MascotMood.allCases.map(\.spoken)).count == MascotMood.allCases.count)
        var s = MascotState()
        #expect(s.spoken == "Glide, ready")
        s.step("Opening Notes")
        #expect(s.spoken == "Glide, working. Opening Notes")
    }
}

struct MascotPlaceTests {
    private let area = CGRect(x: 0, y: 70, width: 1280, height: 730)
    private let shares = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 7, y: -3)]

    @Test func itAndWhatBelongsToItAreAlwaysOnTheScreen() {
        for area in [area, CGRect(x: -1920, y: 200, width: 1920, height: 1050), CGRect(x: 0, y: 0, width: 800, height: 500)] {
            for share in shares {
                let mascot = MascotPlace.frame(share, in: area)
                #expect(area.contains(mascot))
                let bubble = MascotPlace.bubble(CGSize(width: 230, height: 46), beside: mascot, in: area)
                #expect(area.contains(bubble) && !bubble.intersects(mascot))
                let pad = MascotPlace.panel(CGSize(width: 320, height: 380), beside: mascot, in: area)
                #expect(area.contains(pad) && !pad.intersects(mascot))
            }
        }
    }

    @Test func aPlaceIsTheSameAgainOnThatDisplay() {
        let moved = CGRect(origin: CGPoint(x: 400, y: 333), size: MascotPlace.size)
        #expect(MascotPlace.frame(MascotPlace.share(of: moved, in: area), in: area) == moved)
        let outside = CGRect(origin: CGPoint(x: 1250, y: 20), size: MascotPlace.size)
        #expect(area.contains(MascotPlace.frame(MascotPlace.share(of: outside, in: area), in: area)))
    }

    @Test func eachDisplayHasItsOwn() throws {
        let name = "mascot-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(MascotPlace.saved(for: "A", in: d) == MascotPlace.standard)
        MascotPlace.save(CGPoint(x: 0.25, y: 0.5), for: "A", in: d)
        #expect(MascotPlace.saved(for: "A", in: d) == CGPoint(x: 0.25, y: 0.5) && MascotPlace.saved(for: "B", in: d) == MascotPlace.standard)
        MascotPlace.save(nil, for: "A", in: d)
        #expect(MascotPlace.saved(for: "A", in: d) == MascotPlace.standard)
        d.set(["A": [Double.nan, 1]], forKey: MascotPlace.key)
        #expect(MascotPlace.saved(for: "A", in: d) == MascotPlace.standard)
    }
}

struct FocusGuardTests {
    @Test func anAppThatKeepsComingForwardIsGivenUp() {
        var guardian = FocusGuard()
        let first = guardian.cameForward(7, inHiddenWindow: true, byHand: false)
        #expect(first && !guardian.needsUsersScreen(7))
        let second = guardian.cameForward(7, inHiddenWindow: true, byHand: false)
        #expect(second && guardian.needsUsersScreen(7))
        let third = guardian.cameForward(7, inHiddenWindow: true, byHand: false)
        #expect(!third, "nobody is locked out of an app for good")
        #expect(!guardian.needsUsersScreen(8))
    }

    /// Opened by a link in another app, say: their own window came up, so they stay.
    @Test func theUserAndTheirOwnWindowsAreLeftAlone() {
        var guardian = FocusGuard()
        for _ in 0..<5 {
            let mine = guardian.cameForward(7, inHiddenWindow: true, byHand: true), other = guardian.cameForward(8, inHiddenWindow: false, byHand: false)
            #expect(!mine && !other)
        }
        #expect(!guardian.needsUsersScreen(7) && !guardian.needsUsersScreen(8))
    }

    @Test func aLostPointerComesBackToTheNearestDisplay() throws {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080), main = CGRect(x: 0, y: 0, width: 1280, height: 832)
        let hidden = CGRect(x: 1280, y: 832, width: 1440, height: 900)
        let back = try #require(FocusGuard.wayBack(for: CGPoint(x: 1400, y: 900), hidden: hidden, displays: [left, main]))
        #expect(main.contains(back) && !hidden.contains(back))
        #expect(FocusGuard.wayBack(for: CGPoint(x: 100, y: 100), hidden: hidden, displays: [left, main]) == nil)
        #expect(FocusGuard.wayBack(for: CGPoint(x: 1400, y: 900), hidden: hidden, displays: []) == nil)
    }
}

/// The user cannot see the screen, so their request and their safety settings cover nothing that cannot be taken back.
struct GateBesideTheUserTests {
    private func asks(_ label: String, request: String, beside: Bool, ultraFree: Bool = false, unrestricted: Bool = false) async -> Bool {
        let gate = SafetyGate(probe: { _ in ActionTarget(app: "com.example.app", role: "AXButton", names: [label]) },
                              askBeforeSending: { false }, ultraFree: { ultraFree }, unrestricted: { unrestricted }, asksAlways: { beside })
        gate.begin(request: request)
        var asked = false
        _ = try? await gate.check(.click(x: 1, y: 1, button: "left", count: 1, modifiers: [])) { _ in
            asked = true
            return .no
        }
        return asked
    }

    @Test(arguments: [("Send", "send the email to Bob"), ("Post", "post this on my page"), ("Delete", "delete the draft"), ("Buy now", "buy the red shoes")])
    func whatTheRequestCoversIsAskedAboutThere(label: String, request: String) async {
        #expect(await !asks(label, request: request, beside: false, unrestricted: true), "covered on the user's own screen")
        #expect(await asks(label, request: request, beside: true))
        #expect(await asks(label, request: request, beside: true, ultraFree: true))
        #expect(await asks(label, request: request, beside: true, unrestricted: true))
    }

    @Test func harmlessStepsAreNotAskedAbout() async {
        #expect(await !asks("Show details", request: "look at the order", beside: true))
    }
}

private final class HandOffDesktop: Desktop {
    let isBesideUser = true
    private(set) var shown = 0, taken = 0
    func frame() async throws -> Data { Data() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { Data() }
    func perform(_ action: Action) async throws {}
    func settle() async {}
    func context() async -> String { "Frontmost app: Chrome" }
    func showToUser() async throws { shown += 1 }
    func takeBack() async { taken += 1 }
}

private final class HandOffPresenter: Presenter {
    var show = ConfirmAnswer.yes, end = HandOver.done
    let canHandOver = true
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer { show }
    func handOver(_ what: String, seconds: Double) async -> HandOver { end }
}

struct HandOffBesideTheUserTests {
    @Test func theWindowComesOnlyOnAYesAndGoesBackOnlyWhenTheyAreDone() async {
        for (show, end, shown, taken) in [(ConfirmAnswer.yes, HandOver.done, 1, 1), (.yes, .stopped, 1, 0), (.yes, .noAnswer, 1, 0), (.no, .done, 0, 0), (.noAnswer, .done, 0, 0)] {
            let desktop = HandOffDesktop(), presenter = HandOffPresenter()
            (presenter.show, presenter.end) = (show, end)
            _ = await Tools(desktop: desktop, presenter: presenter).call("handoff", ["what": "Sign in to Chrome"])
            #expect(desktop.shown == shown && desktop.taken == taken)
        }
    }

    @Test func nothingIsPointedAtOnAScreenNobodySees() async {
        let answer = await Tools(desktop: HandOffDesktop(), presenter: HandOffPresenter()).call("point", ["x": 1, "y": 1, "width": 5, "height": 5])
        #expect(answer["isError"] as? Bool == true)
    }
}

@MainActor
struct MascotScreenTests {
    private func ui() -> ScreenUI {
        _ = NSApplication.shared
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.usesMascot = true
        ui.asksBesideUser = { true }
        return ui
    }

    @Test func itStandsInForTheBarAndTypingKeepsTheBar() {
        let ui = ui()
        ui.beginTask()
        ui.showWorking("Opening Notes")
        #expect(ui.mascot.state.mood == .working && ui.mascot.state.words == "Opening Notes" && ui.model.mode != .working)
        ui.showPaused("Paused")
        #expect(ui.mascot.state.mood == .paused)
        ui.resumeWorking("Going on")
        #expect(ui.mascot.state.mood == .working)
        ui.showListening("Listening")
        #expect(ui.model.mode == .listening && ui.mascot.state.mood == .working)
        ui.usesMascot = false
        #expect(!ui.mascot.isShown)
        ui.showWorking("On your screen")
        #expect(ui.model.mode == .working && ui.mascot.state.mood == .resting)
    }

    /// Return, Esc, "yes" said or typed, and a press made by software: the user may mean all of them for their own app.
    @Test func onlyARealPressOnTheCardAllowsAStep() async throws {
        let ui = ui()
        ui.showWorking("Mail: writing")
        let answer = Task { await ui.confirm("Send it?") }
        defer { ui.answer(.no) }
        #expect(await TestSetup.until(3) { ui.confirming })
        #expect(ui.confirmRequiresHardware)
        #expect(ui.mascot.state.mood == .asking)
        try await Task.sleep(for: .seconds(0.6))
        #expect(!ui.answerYes(since: ProcessInfo.processInfo.systemUptime))
        ui.allowPressed(nil)
        #expect(ui.confirming)
        // An answer in the pad's box is words for Glide, never a yes.
        var said: [String] = []
        ui.onSubmit = { said.append($0) }
        ui.mascot.model.onReply("yes")
        #expect(ui.confirming && said == ["yes"])
        ui.answer(.no)
        #expect(await answer.value == .no)
        #expect(ui.mascot.state.mood == .working)
    }

    @Test func aQuestionIsAnsweredFromThePadAndTheTaskGoesOn() {
        let ui = ui()
        var chosen: [String] = []
        ui.onChoice = { chosen.append($0) }
        ui.showWorking("Looking")
        ui.finishTask("Which address?", choices: ["Home", "Work"])
        #expect(ui.mascot.isPadOpen && ui.mascot.state.question == "Which address?")
        // Without a size it would count as open and never be seen.
        #expect(ui.mascot.padPlace.map { $0.width == MascotPad.width && $0.height > 120 } == true)
        ui.mascot.model.onChoice("Elsewhere")
        ui.mascot.model.onChoice("Work")
        #expect(chosen == ["Work"])
        ui.beginTask()
        ui.showWorking("Typing the address")
        #expect(!ui.mascot.isPadOpen && ui.mascot.state.mood == .working)
    }

    /// Esc does nothing in this mode, so nothing may tell the user to press it.
    @Test func aPauseDoesNotPointToEsc() {
        let app = AppDelegate()
        app.ui = ScreenUI(desktop: MacDesktop(), headless: true)
        app.typing = Dictate(ui: app.ui)
        app.listener = Listener()
        app.pointer = GlidePointer()
        app.taskDesktop.begin(.secondScreen)
        app.ui.usesMascot = true
        app.working = true
        defer { app.working = false }
        app.yieldToUser(auto: false)
        #expect(app.ui.mascot.state.mood == .paused && !app.ui.mascot.state.words.contains("Esc"))
    }

    @Test func longWordsGoOnInASecondLineAndGiveTheirRoomBack() throws {
        let ui = ui()
        ui.showWorking("Working")
        let short = try #require(ui.mascot.wordsPlace)
        ui.showWorking("Chrome: looking for the order form on the second page")
        let long = try #require(ui.mascot.wordsPlace)
        #expect(long.height > short.height + 8 && long.width > short.width && long.width <= MascotBubble.textWidth + 24)
        ui.showWorking("Working")
        #expect(ui.mascot.wordsPlace?.size == short.size)
    }

    /// A tip, or words that were not understood, come up while the question is still open.
    @Test func anOpenQuestionSurvivesAMessage() {
        let ui = ui()
        ui.showWorking("Looking")
        ui.finishTask("Which address?", choices: ["Home", "Work"])
        ui.flash("I didn't catch that", seconds: 3)
        #expect(ui.mascot.state.question == "Which address?" && ui.mascot.state.choices.count == 2 && ui.mascot.isPadOpen)
        #expect(ui.mascot.state.message == "I didn't catch that")
    }

    @Test func aLongResultCanBeReadInFull() {
        let ui = ui(), long = String(repeating: "The order arrives on Friday. ", count: 12).trimmingCharacters(in: .whitespaces)
        ui.showWorking("Looking")
        ui.finishTask(long)
        #expect(ui.mascot.isPadOpen && ui.mascot.state.result == long && ui.mascot.state.mood == .done)
        ui.beginTask()
        ui.showWorking("Looking")
        ui.finishTask("Done with it.")
        #expect(ui.mascot.state.result == "Done with it.")
    }

    /// The app closes the cards of a task after it has shown the result.
    @Test func aResultStillGoesAwayAfterTheTasksCardsAreClosed() {
        let desk = MascotDesk(headless: true)
        desk.turn(on: true)
        desk.end("Done", asks: false)
        #expect(desk.isGoingToRest)
        desk.change { $0.card(open: false) }
        #expect(desk.isGoingToRest)
        desk.change { $0.step("Next") }
        #expect(!desk.isGoingToRest)
    }

    @Test func aResultGoesAlsoAfterACardCameUpOverIt() {
        let desk = MascotDesk(headless: true)
        desk.turn(on: true)
        desk.end("Done", asks: false)
        desk.change { $0.card(open: true) }
        #expect(!desk.isGoingToRest)
        desk.change { $0.card(open: false) }
        #expect(desk.isGoingToRest)
    }

    @Test func aQuestionNobodyAnswersStopsCallingButCanBeRead() {
        var s = MascotState()
        s.end("Which address?", asks: true, choices: ["Home"])
        s.letGoOfQuestion()
        #expect(!s.needsUser && s.question == nil && s.words == "Which address?" && s.result == "Which address?")
    }

    @Test func theMascotDoesNotStayAtWorkWhenTheWorkIsOver() {
        let ui = ui()
        ui.showWorking("A terminal agent is at work")
        ui.hide()
        #expect(ui.mascot.state.mood == .resting)
    }

    @Test func aDragMovesItAndOnlyAClickOpensThePad() throws {
        let desk = MascotDesk(headless: true)
        desk.turn(on: true)
        let window = try #require(desk.host.window), start = window.frame.origin
        desk.host.grab(at: NSPoint(x: 500, y: 500))
        desk.host.drag(to: NSPoint(x: 502, y: 501))
        desk.host.letGo()
        #expect(desk.isPadOpen && window.frame.origin == start, "a shaking hand still clicks")
        var moved = false
        desk.host.onMoved = { moved = true }
        desk.host.grab(at: NSPoint(x: 500, y: 500))
        desk.host.drag(to: NSPoint(x: 440, y: 560))
        #expect(window.frame.origin == NSPoint(x: start.x - 60, y: start.y + 60) && !desk.isPadOpen)
        desk.host.letGo()
        #expect(moved && !desk.isPadOpen)
    }

    @Test func thePadDoesNotCoverAnOpenCard() {
        let desk = MascotDesk(headless: true)
        desk.turn(on: true)
        desk.change { $0.step("Working") }
        desk.togglePad()
        desk.change { $0.card(open: true) }
        #expect(!desk.isPadOpen)
        desk.togglePad()
        #expect(!desk.isPadOpen)
    }

    @Test func aStoppedTaskIsNotCelebrated() {
        let ui = ui()
        ui.showWorking("Looking")
        ui.finishTask("Stopped.", cancelled: true)
        #expect(ui.mascot.state.mood == .resting && ui.mascot.state.words == "Stopped.")
    }

    /// Esc is the user's own while Glide works elsewhere.
    @Test func escInTheUsersAppDoesNothingToTheTask() {
        let app = AppDelegate()
        app.ui = ScreenUI(desktop: MacDesktop(), headless: true)
        app.typing = Dictate(ui: app.ui)
        app.listener = Listener()
        app.taskDesktop.begin(.secondScreen)
        app.working = true
        defer { app.working = false }
        app.escapePressed(answers: false)
        #expect(!app.hold.on && app.working)
    }
}
