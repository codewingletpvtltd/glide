import AppKit
import Testing
@testable import Glide

/// The bar runs headless here: nothing shows on the screen or takes the keyboard.
@MainActor
struct InputBoxTests {
    private func open(_ text: String = "book a table") -> ScreenUI {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showInput()
        ui.field.stringValue = text
        return ui
    }

    /// What the box holds the next time it opens.
    private func draft(_ ui: ScreenUI) -> String {
        ui.showInput()
        return ui.field.stringValue
    }

    @Test func theShortcutClosesTheBoxItOpenedAndKeepsTheDraft() {
        let ui = open()
        #expect(ui.typingInField)
        ui.toggleInput(working: false)
        #expect(!ui.typingInField)
        ui.closeInput()
        #expect(draft(ui) == "book a table")
    }

    @Test func tryAgainFillsTheBoxButNeverReplacesWordsBeingTyped() {
        let ui = open()
        ui.showInput(with: "open the mail")
        #expect(ui.field.stringValue == "book a table")
        ui.closeInput()
        ui.showInput(with: "open the mail")
        #expect(ui.field.stringValue == "open the mail")
    }

    @Test func theShortcutClosesTheBoxDuringATaskAndTheTaskBarComesBack() {
        let ui = open()
        ui.showWorking("Opening Mail")
        #expect(ui.typingInField, "a step never takes the field")
        ui.toggleInput(working: true)
        #expect(!ui.typingInField)
        #expect(ui.model.mode == .working)
        #expect(ui.model.text == "Opening Mail")
        #expect(draft(ui) == "book a table")
    }

    @Test func onlyWindowsThatStayClickThroughAreLogged() async {
        func logged() -> Int { (VoiceLog.saved ?? "").components(separatedBy: "clicks:").count - 1 }
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.stuckAfter = 0.1
        let before = logged()
        ui.setPassThrough(true)
        ui.setPassThrough(false)
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(logged() == before)
        ui.setPassThrough(true)
        #expect(await TestSetup.until(3) { logged() == before + 1 })
    }

    @Test func closingTheBoxDuringAPauseShowsThePausedBarAgain() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        ui.showPaused("Paused")
        ui.showInput()
        ui.closeInput()
        #expect(ui.model.mode == .paused)
        #expect(ui.model.text == "Paused")
    }

    @Test func aBoxThatLostTheKeyboardCloses() {
        let ui = open()
        ui.inputLostKey()
        #expect(ui.typingInField, "the menu that opened it may still be closing")
        ui.inputLostKey(now: Date().addingTimeInterval(ScreenUI.openingGrace + 0.1))
        #expect(!ui.typingInField)
        #expect(draft(ui) == "book a table")
    }

    @Test func aSpaceChangeClosesTheBox() async {
        let ui = open()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for _ in 0..<100 where ui.typingInField { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!ui.typingInField)
    }

    @Test func escClosesTheBoxAndReturnSendsIt() {
        let ui = open()
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(!ui.typingInField)
        #expect(draft(ui) == "book a table")
        var sent: [String] = []
        ui.onSubmit = { sent.append($0) }
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent == ["book a table"])
        #expect(!ui.typingInField)
        #expect(draft(ui) == "", "what was sent is not a draft")
    }

    @Test func askingForTheBoxAgainKeepsWhatIsTyped() {
        let ui = open()
        ui.showInput()
        #expect(ui.field.stringValue == "book a table")
    }

    @Test func holdingTheKeyToTalkAndSwitchingGlideOffBothCloseTheBox() {
        let talking = open()
        talking.showListening("Listening")
        #expect(talking.model.mode == .listening)
        #expect(draft(talking) == "book a table")
        let off = open()
        off.dropOffCapsule()
        #expect(!off.typingInField)
    }
}

@MainActor
struct SavedListTests {
    private let tasks = ["Send the invoice", "Start my day", "Invite the team"].map { SavedTask(name: $0, steps: []) }

    private func open(_ typed: String) -> ScreenUI {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.savedTasks = { tasks }
        ui.showInput()
        type(typed, in: ui)
        return ui
    }

    private func type(_ text: String, in ui: ScreenUI) {
        ui.field.stringValue = text
        ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    @discardableResult
    private func press(_ selector: Selector, in ui: ScreenUI) -> Bool { ui.control(ui.field, textView: NSTextView(), doCommandBy: selector) }

    private let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
    private let enter = #selector(NSResponder.insertNewline(_:)), esc = #selector(NSResponder.cancelOperation(_:))

    @Test func aSlashOffersTheSavedTasksThatMatch() {
        let ui = open("/")
        #expect(ui.savedList.tasks == tasks)
        #expect(ui.savedPanelShown)
        type("/inv", in: ui)
        #expect(ui.savedList.tasks.map(\.name) == ["Send the invoice", "Invite the team"])
        type("/nothing like it", in: ui)
        #expect(!ui.savedPanelShown)
        type("invoice", in: ui)
        #expect(!ui.savedPanelShown)
    }

    @Test func compactTypedInFullIsSentAndRunsNoTask() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.savedTasks = { [SavedTask(name: "Compact my photos", steps: [])] }
        var ran = 0, sent: [String] = []
        ui.onRunSaved = { _ in ran += 1 }
        ui.onSubmit = { sent.append($0) }
        ui.showInput()
        type("/compac", in: ui)
        #expect(ui.savedPanelShown)
        type("/compact", in: ui)
        press(enter, in: ui)
        #expect(ran == 0 && sent == ["/compact"])
    }

    @Test func theArrowsMoveInTheListAndReturnRunsTheTaskOnce() {
        let ui = open("/")
        ui.earlierRequests = { ["an earlier request"] }
        var ran: [String] = [], sent: [String] = []
        ui.onRunSaved = { ran.append($0.name) }
        ui.onSubmit = { sent.append($0) }
        press(up, in: ui)
        #expect(ui.savedList.chosen == 0)
        for _ in 0..<5 { press(down, in: ui) }
        #expect(ui.savedList.chosen == 2)
        press(up, in: ui)
        #expect(ui.field.stringValue == "/", "earlier requests wait while the list is open")
        press(enter, in: ui)
        ui.runSaved(tasks[0])
        #expect(ran == ["Start my day"])
        #expect(sent.isEmpty)
        #expect(!ui.typingInField && !ui.savedPanelShown)
        ui.showInput()
        #expect(ui.field.stringValue == "", "what ran is not a draft")
    }

    @Test func escClosesOnlyTheListUntilTheNextSlash() {
        let ui = open("/inv")
        press(esc, in: ui)
        #expect(!ui.savedPanelShown)
        #expect(ui.typingInField && ui.field.stringValue == "/inv")
        type("/invo", in: ui)
        #expect(!ui.savedPanelShown)
        type("", in: ui)
        type("/", in: ui)
        #expect(ui.savedPanelShown)
        press(esc, in: ui)
        press(esc, in: ui)
        #expect(!ui.typingInField)
    }

    @Test func theListGoesWithTheBox() {
        let closings: [(ScreenUI) -> Void] = [
            { $0.closeInput() }, { $0.toggleInput(working: false) }, { $0.showListening("") }, { $0.dropOffCapsule() },
            { $0.inputLostKey(now: Date().addingTimeInterval(ScreenUI.openingGrace + 0.1)) },
        ]
        for close in closings {
            let ui = open("/")
            close(ui)
            #expect(!ui.typingInField && !ui.savedPanelShown)
        }
    }

    @Test func theChangeBoxNeverOffersSavedTasks() async {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.savedTasks = { tasks }
        async let answer = ui.confirm("Send this?")
        #expect(await TestSetup.until(3) { ui.confirming })
        ui.changePressed()
        #expect(ui.changing)
        type("/", in: ui)
        #expect(!ui.savedPanelShown)
        ui.cancelConfirm()
        _ = await answer
    }

    @Test func theListStaysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 700), height = SavedListView.height(rows: 6)
        func y(_ barY: CGFloat, atBottom: Bool = false) -> CGFloat {
            ScreenUI.savedListFrame(rows: 6, bar: NSRect(x: 250, y: barY, width: 500, height: 52), atBottom: atBottom, in: screen).minY
        }
        #expect(y(640) == 640 - DS.Space.xs - height)
        #expect(y(14, atBottom: true) == 14 + 52 + DS.Space.xs)
        #expect(y(20) == 20 + 52 + DS.Space.xs, "the bar was dragged down")
        #expect(y(640, atBottom: true) == 640 - DS.Space.xs - height, "the bar was dragged up")
    }
}

/// The confirm card, headless: no key is watched and nothing shows.
@MainActor
struct ConfirmCardTests {
    private static let long = String(repeating: "git status && ls -la ~/Downloads | head -20; ", count: 40)

    private func asking(_ summary: String = "Send this?", canChange: Bool = true) async -> (ui: ScreenUI, answer: Task<ConfirmAnswer, Never>) {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        ui.needsHardwareAnswer = { false }
        let answer = Task { await AskReason.$current.withValue(AskReason.pay) { await ui.confirm(summary, canChange: canChange) } }
        for _ in 0..<200 where !ui.confirming { try? await Task.sleep(nanoseconds: 5_000_000) }
        return (ui, answer)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: UInt64((ConfirmKey.settleTime + 0.1) * 1_000_000_000)) }

    @Test func aClickAlreadyOnItsWayDoesNotApprove() {
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 99.9, fullyShown: true))
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.1, fullyShown: true))
        #expect(!ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.5, fullyShown: false))
        #expect(ScreenUI.mayApprove(shownAt: 100, pressedAt: 100.5, fullyShown: true))
    }

    /// Esc answers the open question, so the bar must not say that it pauses or stops.
    @Test func theBarDoesNotClaimEscWhileAQuestionIsOpen() async {
        let (ui, answer) = await asking("Send this?")
        for mode in [PillMode.working, .paused] {
            ui.model.mode = mode
            #expect(ui.model.pauseKey.isEmpty && ui.model.stopKey.isEmpty)
            #expect(!ui.model.stopHelp.contains("Esc"))
        }
        ui.answer(.no)
        _ = await answer.value
        ui.model.mode = .working
        #expect(ui.model.pauseKey == "esc" && ui.model.stopKey == "esc esc")
        #expect(ui.model.stopHelp.contains("Esc twice"))
    }

    /// It names what would be undone, which may stand at the end.
    @Test func aSkippedStepIsShownToItsEnd() {
        func height(_ words: Int) -> CGFloat {
            let log = ChatLog()
            log.asked("tidy up")
            log.skipped(SkippedStep(question: String(repeating: "word ", count: words), why: "No answer"))
            log.ended(.replied("Done."), unseen: .finished)
            return AwaySummary(log.unseen).map { ScreenUI.awayContent($0, actions: .init()).1.height } ?? 0
        }
        #expect(height(40) > height(28))
        #expect(height(60) > height(40))
    }

    @Test func theWholeQuestionIsSaid() async {
        let (ui, answer) = await asking(String(repeating: "word ", count: 45) + "to Priya")
        #expect(ui.reading.seenEnd, "short enough to fit the card")
        #expect(ui.announcer.last?.contains("to Priya Why: \(AskReason.pay)") == true)
        ui.answer(.no)
        _ = await answer.value
    }

    @Test func aQuestionInUnrestrictedWaitsOnlyAsLongAsItWasGiven() async {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        var missed: [String] = []
        ui.onUnanswered = { missed += [$0, $1] }
        let began = Date()
        let answer = Task { await ConfirmWait.$seconds.withValue(0.3) { await AskReason.$current.withValue(AskReason.pay) { await ui.confirm("Pay this?") } } }
        #expect(await answer.value == .noAnswer)
        #expect(Date().timeIntervalSince(began) < 30, "the ordinary wait is minutes")
        #expect(!ui.confirming)
        #expect(missed == ["Pay this?", "\(AskReason.pay) No answer in 1 minute."])
    }

    @Test func onlyAQuestionNobodyCouldAnswerCountsAsMissed() async {
        for (end, reported) in [({ $0.answer(.no) }, false), ({ $0.cancelConfirm() }, false), ({ $0.giveUpWhileAway() }, true)] as [((ScreenUI) -> Void, Bool)] {
            let (ui, answer) = await asking()
            var missed = 0, decided = 0
            ui.onUnanswered = { _, _ in missed += 1 }
            ui.onAnswered = { _, _ in decided += 1 }
            end(ui)
            let value = await answer.value
            ui.giveUpWhileAway()
            #expect(missed == (reported ? 1 : 0) && decided == (value == .no ? 1 : 0))
        }
    }

    @Test func theReasonMakesRoomForItself() {
        final class Target: NSObject { @objc func press() {} }
        let press = #selector(Target.press)
        let heights = [nil, AskReason.pay, String(repeating: AskReason.pay + " ", count: 5)].map {
            ScreenUI.confirmContent("Pay this?", target: Target(), allow: press, deny: press, why: $0).1.height
        }
        #expect(heights[0] < heights[1] && heights[1] < heights[2])
    }

    @Test func theSummaryStaysOnlyUntilAnotherCardOrTask() throws {
        let log = ChatLog()
        log.asked("open mail")
        log.ended(.replied("Opened."), unseen: .finished)
        let summary = try #require(AwaySummary(log.unseen))
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showAway(summary, actions: .init())
        #expect(ui.awayShown)
        ui.showCard("Something else")
        #expect(!ui.awayShown)
        ui.showAway(summary, actions: .init())
        ui.beginTask()
        #expect(!ui.awayShown)
    }

    @Test func aYesBegunBeforeTheCardDoesNotApproveIt() async {
        let before = ProcessInfo.processInfo.systemUptime
        let (ui, answer) = await asking()
        await settle()
        #expect(!ui.answerYes(since: before))
        #expect(ui.confirming)
        #expect(ui.answerYes(since: ProcessInfo.processInfo.systemUptime))
        #expect(await answer.value == .yes)
    }

    @Test func theButtonApprovesOnlyOnceTheCardHasSettled() async {
        let began = ProcessInfo.processInfo.systemUptime
        let (ui, answer) = await asking()
        // On a busy machine the card has already been up long enough by now, and a press would rightly count.
        if ProcessInfo.processInfo.systemUptime - began < ConfirmKey.settleTime {
            ui.allowPressed(nil)
            #expect(ui.confirming, "pressed as the card appeared")
        }
        await settle()
        ui.allowPressed(nil)
        #expect(!ui.confirming)
        #expect(await answer.value == .yes)
    }

    @Test func theRingAroundWhatIsAskedGoesWithTheAnswer() async throws {
        let screen = try #require(NSScreen.screens.first).frame
        for ending in [ConfirmAnswer.yes, .no, .noAnswer, .replaced] {
            let ui = ScreenUI(desktop: MacDesktop(), headless: true)
            let answer = Task {
                await SafetyGate.$askingAbout.withValue(CGRect(x: 100, y: 100, width: 80, height: 24)) { await ui.confirm("Send this?") }
            }
            #expect(await TestSetup.until(3) { ui.confirming })
            #expect(ui.askRing != nil)
            if ending == .replaced { ui.cancelConfirm() } else { ui.answer(ending) }
            #expect(ui.askRing == nil)
            #expect(await answer.value == ending)
        }
        #expect(ScreenUI.askedBox(CGRect(origin: .zero, size: screen.size), screens: [screen]) == nil, "a ring around everything points at nothing")
        #expect(ScreenUI.askedBox(CGRect(x: -9000, y: 0, width: 10, height: 10), screens: [screen]) == nil)
    }

    @Test func theCardMovesOffWhatItAsksAbout() {
        let area = NSRect(x: 0, y: 0, width: 1000, height: 800), card = NSRect(x: 300, y: 300, width: 400, height: 150)
        let button = NSRect(x: 450, y: 350, width: 80, height: 24)
        let moved = ScreenUI.clear(of: button, frame: card, in: area)
        #expect(!moved.intersects(button) && area.contains(moved))
        #expect(ScreenUI.clear(of: NSRect(x: 10, y: 10, width: 20, height: 20), frame: card, in: area) == card)
        #expect(ScreenUI.clear(of: nil, frame: card, in: area) == card)
    }

    @Test func onlyTheHandOverCardsOwnButtonsSayItIsDone() async {
        func waiting(_ seconds: Double = 60) async -> (ScreenUI, Task<HandOver, Never>) {
            let ui = ScreenUI(desktop: MacDesktop(), headless: true)
            let answer = Task { await ui.handOver("Type your password", seconds: seconds) }
            _ = await TestSetup.until(3) { ui.handingOver }
            return (ui, answer)
        }
        let (ui, done) = await waiting()
        ui.answer(.yes)
        #expect(ui.handingOver && !ui.confirming, "a yes is for questions")
        #expect(!ui.confirmKeys.decide(code: 36))
        ui.handOverDone(nil)
        #expect(await done.value == .done)

        let (stopping, stopped) = await waiting()
        var stops = 0
        stopping.onStop = { stops += 1 }
        stopping.handOverStopped()
        #expect(await stopped.value == .stopped)
        #expect(stops == 1)

        let (next, dropped) = await waiting()
        next.beginTask()
        #expect(await dropped.value == .noAnswer)
        let (gone, cancelled) = await waiting()
        cancelled.cancel()
        #expect(await cancelled.value == .noAnswer)
        #expect(!gone.handingOver)
        #expect(await waiting(0.2).1.value == .noAnswer)
    }

    @Test func aPressWithoutItsOwnHardwareEventLeavesCardsOpen() async throws {
        _ = NSApplication.shared
        let hwCG = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
        hwCG.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let hardwareEvent = try #require(NSEvent(cgEvent: hwCG))
        let synthCG = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
        synthCG.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        let syntheticEvent = try #require(NSEvent(cgEvent: synthCG))

        let confirmUI = ScreenUI(desktop: MacDesktop(), headless: true)
        let confirmTask = Task {
            await confirmUI.confirm("Allow agent?", canChange: false, allowTitle: "Allow", denyTitle: "Don't allow",
                                    requireHardwareEvent: true, disableShortcuts: true)
        }
        defer { confirmUI.answer(.no) }
        #expect(await TestSetup.until(3) { confirmUI.confirming })
        await settle()
        let allowButton = GlideButton(title: "Allow", primary: true, target: confirmUI, action: #selector(ScreenUI.allowPressed(_:)))
        allowButton.refusesFirstResponder = false
        allowButton.performClick(nil)
        allowButton.performClick(allowButton)
        #expect(confirmUI.confirming)
        #expect(!confirmUI.answerYes(since: ProcessInfo.processInfo.systemUptime), "a spoken or typed yes is not a press")
        allowButton.keyDown(with: syntheticEvent)
        #expect(confirmUI.confirming && allowButton.hardwarePressed == nil)
        let keyCards = NSApp.windows.compactMap { $0 as? NSPanel }.filter { $0.isVisible && $0.canBecomeKey }
        #expect(!keyCards.isEmpty)
        allowButton.keyDown(with: hardwareEvent)
        #expect(!confirmUI.confirming && allowButton.hardwarePressed == nil)
        #expect(keyCards.contains { !$0.isVisible }, "the answered card holds no keyboard when the typing starts")
        #expect(await confirmTask.value == .yes)

        let handOverUI = ScreenUI(desktop: MacDesktop(), headless: true)
        let handOverTask = Task { await handOverUI.handOver("Sign in", seconds: 60, requireHardwareEvent: true) }
        defer { handOverUI.beginTask() }
        #expect(await TestSetup.until(3) { handOverUI.handingOver })
        let doneButton = GlideButton(title: "Done", primary: true, target: handOverUI, action: #selector(ScreenUI.handOverDone(_:)))
        doneButton.refusesFirstResponder = false
        doneButton.performClick(nil)
        doneButton.performClick(doneButton)
        #expect(handOverUI.handingOver)
        doneButton.keyDown(with: syntheticEvent)
        #expect(handOverUI.handingOver && doneButton.hardwarePressed == nil)
        doneButton.keyDown(with: hardwareEvent)
        #expect(!handOverUI.handingOver && doneButton.hardwarePressed == nil)
        #expect(await handOverTask.value == .done)
    }

    @Test func aCommandCannotPressYesButARemoteUserCanWhenNoneRuns() async {
        let (ui, answer) = await asking()
        var mayBeACommand = true
        ui.needsHardwareAnswer = { mayBeACommand }
        await settle()
        #expect(ui.confirmKeys.decide(code: 36, pid: 4242), "kept from the app in front, as an answer is")
        ui.allowPressed(nil)
        #expect(!ui.answerYes(since: ProcessInfo.processInfo.systemUptime, bySoftware: true))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(ui.confirming)
        mayBeACommand = false
        #expect(ui.confirmKeys.decide(code: 36, pid: 4242))
        #expect(await answer.value == .yes)

        for (code, expected) in [(36, ConfirmAnswer.yes), (53, .no)] as [(UInt16, ConfirmAnswer)] {
            let (ui, answer) = await asking()
            ui.needsHardwareAnswer = { true }
            await settle()
            #expect(ui.confirmKeys.decide(code: code, pid: expected == .yes ? 0 : 4242), "a real Yes, and any No")
            #expect(await answer.value == expected)
        }
    }

    @Test func aQuestionWaitsLongerForVoiceOver() async {
        for (voiceOver, expected) in [(false, ConfirmAnswer.noAnswer), (true, .yes)] {
            let ui = ScreenUI(desktop: MacDesktop(), headless: true)
            ui.voiceOver = { voiceOver }
            let answer = Task { await ConfirmWait.$seconds.withValue(0.3) { await ui.confirm("Pay this?") } }
            _ = await TestSetup.until(3) { ui.confirming }
            try? await Task.sleep(for: .seconds(2))
            #expect(ui.confirming == voiceOver)
            ui.answer(.yes)
            #expect(await answer.value == expected)
        }
    }

    @Test func aLongQuestionCannotBeApprovedBeforeItsEndWasSeen() async {
        let (ui, answer) = await asking(Self.long)
        await settle()
        #expect(!ui.reading.seenEnd)
        ui.allowPressed(nil)
        ui.answer(.yes)
        #expect(ui.confirming, "not by the button, and not by saying yes")
        #expect(ui.confirmKeys.decide(code: 36), "Return reads on, and never reaches the app in front")
        #expect(ui.confirming)
        ui.reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        ui.allowPressed(nil)
        #expect(ui.confirming, "the press that reached the end is not the answer")
        await settle()
        #expect(ui.confirmKeys.decide(code: 36))
        #expect(await answer.value == .yes)
    }

    @Test func aTextThatIsNotLaidOutYetIsNotRead() {
        let reading = ConfirmReading()
        reading.begin(overflows: true)
        reading.moved(text: .zero, height: 300)
        reading.moved(text: CGRect(x: 0, y: -100, width: 300, height: 700), height: 300)
        #expect(!reading.seenEnd)
        reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        #expect(reading.seenEnd)
    }

    @Test func onlyAWholeCommandGetsABoxOfItsOwn() {
        let boxed = ConfirmBody.parts("Type this into an app that can run it? “echo “hi” && ls”")
        #expect(boxed.heading == "Type this into an app that can run it?")
        #expect(boxed.command == "echo “hi” && ls")
        for whole in ["Send this? (“Send”)", "Type this into an app that can run it? “ls” Then send it", "Type this into an app that can run it? “”"] {
            #expect(ConfirmBody.parts(whole).heading == whole && ConfirmBody.parts(whole).command == nil)
        }
    }

    @Test func aLongCommandInItsBoxMustBeReadToItsEnd() async throws {
        final class Target: NSObject { @objc func press() {} }
        let reading = ConfirmReading(), press = #selector(Target.press)
        let (view, size) = ScreenUI.confirmContent("Type this into an app that can run it? “\(Self.long)”", reading: reading, target: Target(), allow: press, deny: press)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!reading.seenEnd)
        for _ in 0..<20 where !reading.seenEnd {
            #expect(ScreenUI.readOn(in: view))
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(reading.seenEnd)
    }

    @Test func aOneLineAnswerTakesOneRow() {
        let row = ScreenUI.cardContent("It is 27° and clear.") {}.1.height
        #expect(row == DS.Size.smallControl + 32)
        #expect(ScreenUI.cardContent(String(repeating: "It is 27° and clear. ", count: 4)) {}.1.height > row)
    }

    /// macOS has a Settings of its own, which Glide's pages are not in.
    @Test(arguments: [("Turn on Microphone in Glide's Settings > Permissions", Optional(SettingsTab.permissions)),
                      ("Check it in Settings > Saved tasks.", .tasks), ("Allow it in System Settings > General.", nil), ("Done.", nil)])
    func aMessageThatNamesASettingsPageOpensIt(_ text: String, _ page: SettingsTab?) {
        #expect(CardAction.settingsPage(in: text) == page)
    }

    @Test func aButtonOnACardGetsItsOwnRoom() {
        let plain = ScreenUI.cardContent("Turned off.") {}.1.height
        let action = CardAction(title: "Open Settings") {}
        #expect(ScreenUI.cardContent("Turned off.", action: action) {}.1.height == plain + CardView.actionGap + DS.Size.control)
        let two = ScreenUI.cardContent("Turned off.", choices: [action, action]) {}.1.height
        #expect(two == plain + CardView.actionGap + 2 * DS.Size.control + CardView.choiceGap)
    }

    /// What the card draws must fit in the size the panel gets, also with labels too long for it.
    @Test func longAnswersAreCutInsteadOfWideningTheCard() {
        let long = CardAction(title: String(repeating: "W", count: 40)) {}
        let (view, size) = ScreenUI.cardContent("Which one?", choices: [long, long, long, long]) {}
        #expect(view.fittingSize.width <= size.width)
        #expect(view.fittingSize.height <= size.height)
    }

    @Test func anAnswerIsSentOnceAndClosesTheCard() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        var sent: [String] = []
        ui.onChoice = { sent.append($0) }
        ui.finishTask("Which calendar?", choices: ["Work", "Personal"])
        #expect(ui.choicesShown == ["Work", "Personal"])
        ui.choose("Work")
        ui.choose("Personal")
        #expect(sent == ["Work"])
        #expect(ui.choicesShown.isEmpty)
        ui.finishTask("Which calendar?", choices: ["Work", "Personal"])
        ui.showCard("Something else")
        ui.choose("Work")
        #expect(sent == ["Work"], "the card that asked is gone")
        ui.finishTask("I used Work.", choices: ["Work", "Personal"])
        #expect(ui.choicesShown.isEmpty, "only a question has answers")
    }

    @Test func theButtonIsOffUntilALongQuestionIsRead() {
        final class Target: NSObject { @objc func press() {} }
        func button(_ summary: String, _ reading: ConfirmReading) -> GlideButton? {
            let press = #selector(Target.press)
            let (view, _) = ScreenUI.confirmContent(summary, reading: reading, target: Target(), allow: press, deny: press)
            return view.subviews.compactMap { $0 as? GlideButton }.first { $0.title == "Do it" }
        }
        let reading = ConfirmReading()
        let off = button(Self.long, reading)
        #expect(off?.isEnabled == false)
        reading.moved(text: CGRect(x: 0, y: -400, width: 300, height: 700), height: 300)
        #expect(off?.isEnabled == true)
        #expect(button("Send this?", ConfirmReading())?.isEnabled == true)
    }

    @Test func aChangeIsSentAndTheQuestionIsNeverApprovedByIt() async {
        let (ui, answer) = await asking()
        var sent: [String] = []
        ui.onSubmit = { text in
            sent.append(text)
            ui.cancelConfirm()
        }
        await settle()
        ui.changePressed()
        #expect(ui.typingInField)
        #expect(!ui.confirmKeys.decide(code: 36), "Return belongs to the box")
        #expect(!ui.confirmKeys.decide(code: 53), "and so does Esc")
        ui.field.stringValue = "yes"
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent.isEmpty && ui.confirming, "yes is no change, and no approval")
        ui.changePressed()
        ui.field.stringValue = "make it shorter"
        _ = ui.control(ui.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(sent == ["make it shorter"])
        #expect(await answer.value == .replaced)
    }

    @Test func closingTheChangeBoxEmptyLeavesTheQuestionAndTheDraft() async {
        let (ui, answer) = await asking()
        ui.showInput()
        ui.field.stringValue = "book a table"
        ui.changePressed()
        #expect(ui.field.stringValue == "")
        ui.closeInput()
        #expect(ui.confirming)
        #expect(ui.model.text == "Waiting for your answer")
        #expect(ui.confirmKeys.decide(code: 0) == false)
        ui.showInput()
        #expect(ui.field.stringValue == "book a table")
        ui.answer(.no)
        #expect(await answer.value == .no)
    }

    /// The real scroll view, moved the way a wheel or the Yes key moves it.
    @Test func scrollingToTheEndTurnsTheButtonOn() async throws {
        final class Target: NSObject { @objc func press() {} }
        let reading = ConfirmReading(), press = #selector(Target.press)
        let (view, size) = ScreenUI.confirmContent(Self.long, reading: reading, target: Target(), allow: press, deny: press)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        func pause() async { try? await Task.sleep(nanoseconds: 100_000_000) }
        view.layoutSubtreeIfNeeded()
        await pause()
        #expect(!reading.seenEnd)
        for _ in 0..<20 where !reading.seenEnd {
            #expect(ScreenUI.readOn(in: view))
            view.layoutSubtreeIfNeeded()
            await pause()
        }
        #expect(reading.seenEnd)
    }
}

@MainActor
struct BarDetailTests {
    @Test func theArrowsBringEarlierRequestsBack() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.earlierRequests = { ["open Mail", "book a table"] }
        ui.showInput()
        func press(_ selector: Selector) -> Bool { ui.control(ui.field, textView: NSTextView(), doCommandBy: selector) }
        let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
        #expect(press(up) && ui.field.stringValue == "open Mail")
        #expect(press(up) && ui.field.stringValue == "book a table")
        #expect(press(down) && ui.field.stringValue == "open Mail")
        #expect(press(down) && ui.field.stringValue == "")
        ui.field.stringValue = "my own words"
        #expect(!press(up))
        #expect(ui.field.stringValue == "my own words")
    }

    @Test func aMessageWaitsForAPointerOnItButNotForever() {
        #expect(PillModel.flashHold(mode: .flash, pointerInside: true, held: 0) != nil)
        #expect(PillModel.flashHold(mode: .flash, pointerInside: false, held: 0) == nil)
        #expect(PillModel.flashHold(mode: .working, pointerInside: true, held: 0) == nil)
        #expect(PillModel.flashHold(mode: .flash, pointerInside: true, held: PillModel.longestHold) == nil)
    }

    @Test func lockedVoiceTypingShowsItsButtonsAtOneWidth() {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        var pressed: [String] = []
        ui.onFinishDictation = { pressed.append("finish") }
        ui.onDiscardDictation = { pressed.append("discard") }
        ui.showDictating("Press right ⌥ to finish", locked: true)
        #expect(ui.model.dictationLocked)
        ui.model.onDiscardDictation?()
        ui.model.onFinishDictation?()
        #expect(pressed == ["discard", "finish"])
        #expect(PillModel.size(for: .dictating, text: "", locked: true) == PillModel.size(for: .dictating, text: "Press right ⌥ to finish", locked: true))
        ui.showDictating("", busy: true)
        #expect(!ui.model.dictationLocked)
        ui.showDictating("Press right ⌥ to finish", locked: true)
        ui.restore(working: false)
        ui.showWorking("Opening Mail")
        #expect(!ui.model.dictationLocked)
    }

    /// The fill of the bar and cards over a white page, with the panel's blur left out.
    @Test func theBarReadsOverAWhitePage() {
        func luminance(_ white: CGFloat) -> CGFloat { white <= 0.04045 ? white / 12.92 : pow((white + 0.055) / 1.055, 2.4) }
        let back = Look.surface.greenComponent * Look.surfaceOpacity + (1 - Look.surfaceOpacity)
        let muted = Look.mutedOpacity + back * (1 - Look.mutedOpacity)
        #expect((luminance(muted) + 0.05) / (luminance(back) + 0.05) >= 4.5)
    }
}

@MainActor
struct TaskBarTests {
    private func working(paused: Bool = false) -> ScreenUI {
        let ui = ScreenUI(desktop: MacDesktop(), headless: true)
        ui.showWorking("Opening Mail")
        if paused { ui.showPaused("Paused") }
        return ui
    }

    @Test func aBarThatStaysTheSameSaysTheTaskIsStillGoing() {
        let ui = working()
        ui.noteProgress()
        #expect(ui.model.text == "Opening Mail")
        ui.noteProgress(now: Date().addingTimeInterval(41))
        #expect(ui.model.text.hasPrefix("Still on it (41 seconds): Opening Mail") || ui.model.text.hasPrefix("Still on it (40 seconds): Opening Mail"))
        ui.flash("Hello", seconds: 60)
        ui.messageEnded()
        #expect(ui.model.text == "Opening Mail", "the step itself is kept")
    }

    @Test func noNoteOverAPauseOrAQuestion() async {
        let ui = working(paused: true)
        ui.noteProgress(now: Date().addingTimeInterval(300))
        #expect(ui.model.text == "Paused")
        ui.resumeWorking("Opening Mail")
        let answer = Task { await ui.confirm("Send it?") }
        #expect(await TestSetup.until(3) { ui.confirming })
        let asking = ui.model.text
        ui.noteProgress(now: Date().addingTimeInterval(300))
        #expect(ui.model.text == asking)
        ui.answer(.no)
        _ = await answer.value
        ui.noteProgress(now: Date().addingTimeInterval(310))
        #expect(!ui.model.text.hasPrefix("Still on it"), "waiting for the user is not the step's time")
    }

    @Test(arguments: [false, true])
    func aShortMessageGivesTheTaskBarBack(paused: Bool) {
        let ui = working(paused: paused)
        ui.flash("Finish the current task first", seconds: 60)
        #expect(ui.model.mode == .flash)
        ui.messageEnded()
        #expect(ui.model.mode == (paused ? .paused : .working))
        #expect(ui.model.text == (paused ? "Paused" : "Opening Mail"))
    }

    @Test func voiceTypingDuringAPauseEndsOnThePausedBar() {
        let ui = working(paused: true)
        ui.showDictating()
        ui.restore(working: true)
        #expect(ui.model.mode == .paused)
    }

    @Test func aTaskThatEndsWhilePausedIsNoLongerPaused() {
        let ui = working(paused: true)
        ui.finishTask("Sent the message")
        #expect(!ui.isPaused)
        ui.showWorking("Next task")
        #expect(ui.model.mode == .working)
    }
}

struct MarkLayoutTests {
    private let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func theLabelStaysOnTheScreen() throws {
        let boxes = [NSRect(x: 960, y: 400, width: 30, height: 30), NSRect(x: 400, y: 5, width: 60, height: 40),
                     NSRect(x: 100, y: -6, width: 300, height: 812), NSRect(x: -6, y: 400, width: 40, height: 30)]
        for box in boxes {
            let layout = ScreenUI.markLayout(box: box, labelWidth: 180, on: screen)
            let label = try #require(layout.label)
            #expect(screen.contains(label), "\(box)")
            #expect(layout.window.contains(label) && layout.window.contains(box), "\(box)")
        }
    }

    @Test func theLabelSitsUnderTheBoxWhenThereIsRoom() {
        let box = NSRect(x: 100, y: 400, width: 200, height: 50)
        #expect(ScreenUI.markLayout(box: box, labelWidth: 80, on: screen).label == NSRect(x: 104, y: 372, width: 80, height: 22))
        #expect(ScreenUI.markLayout(box: box, labelWidth: nil, on: screen).label == nil)
    }
}

struct MarkdownTests {
    @Test func aFenceKeepsItsLinesAndAHeadingLosesItsMarks() {
        let shown = markdown("## Plan\nRun **this**:\n```swift\nlet a = 1\n# not a heading\n```\nDone")
        #expect(String(shown.characters) == "Plan\nRun this:\nlet a = 1\n# not a heading\nDone")
        let code = shown.runs.filter { $0.inlinePresentationIntent == .code }.map { String(shown[$0.range].characters) }
        #expect(code == ["let a = 1\n# not a heading"])
    }

    @Test func aFenceStillBeingWrittenIsShownAsCode() {
        #expect(String(markdown("Try:\n```\nls\npwd").characters) == "Try:\nls\npwd")
    }

    @Test func hashtagsAndInlineCodeAreLeftAlone() {
        #expect(String(markdown("#glide is ```fine```").characters) == "#glide is fine")
    }
}
