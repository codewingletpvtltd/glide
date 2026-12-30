import Foundation
import Testing
@testable import Glide

struct TaskPlanTests {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 0)
    }

    private let clock = Clock()

    private func planner(steps: Int = 3, file: URL? = nil) throws -> Planner {
        let p = Planner(file: file) { [clock] in clock.time }
        _ = try p.set(goal: "Do the job", steps: (1...steps).map { "Step \($0)" })
        p.turnStarted()
        return p
    }

    private func isAsk(_ turn: PlanTurn) -> Bool {
        if case .ask = turn { return true }
        return false
    }

    @Test func aKeyInTheGoalIsNotSaved() throws {
        let file = TestSetup.workdir().appendingPathComponent("plan.json")
        _ = try Planner(file: file).set(goal: "Sign in, use password: Maple@Tree", steps: ["Open the site", "Sign in"])
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Maple"))
        #expect(Planner(file: file).snapshot?.goal == "Sign in, use password: [key]")
    }

    @Test func aPlanNeedsTwoToFortySteps() {
        let p = Planner()
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: ["one"]) }
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: (1...41).map { "s\($0)" }) }
        #expect(throws: Never.self) { try p.set(goal: "x", steps: (1...40).map { "s\($0)" }) }
    }

    @Test func aRunningPlanOnlyGrowsAndKeepsEveryStep() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        _ = try p.set(goal: "Other", steps: ["Step 2", "Step 4"])
        let plan = try #require(p.snapshot)
        #expect(plan.goal == "Do the job")
        #expect(plan.steps.map(\.text) == ["Step 1", "Step 2", "Step 3", "Step 4"])
        #expect(plan.steps[0].state == .done)
        #expect(throws: GlideError.self) { try p.set(goal: "x", steps: (5...41).map { "s\($0)" }) }
    }

    @Test func aPausedPlanAlsoKeepsItsSteps() throws {
        let p = try planner()
        p.pause()
        _ = try p.set(goal: "New job", steps: ["A", "B"])
        #expect(p.snapshot?.goal == "Do the job")
        #expect(p.snapshot?.steps.count == 5)
        #expect(!p.isRunning)
    }

    @Test func anotherJobReplacesAStoppedPlanInsteadOfRestartingIt() throws {
        let p = try planner()
        p.pause()
        p.userSpoke("book a table for two")
        // More steps for the stopped job are still added to it.
        _ = try p.set(goal: "Do the job", steps: ["Step 2", "Step 4"])
        #expect(p.snapshot?.steps.count == 4)
        #expect(try p.set(goal: "Book a table", steps: ["Open the site", "Pick a time"]).contains("Do the job"))
        #expect(p.snapshot?.goal == "Book a table")
        _ = try p.done(evidence: "seen")
        #expect(p.snapshot?.steps.map(\.text) == ["Open the site", "Pick a time"])
        #expect(p.snapshot?.label == "Step 2 of 2")
    }

    @Test func aStepDoneInFlightDuringAStopDoesNotRestartThePlan() throws {
        let p = try planner()
        p.pause()
        _ = try p.done(evidence: "seen")
        #expect(!p.isRunning)
        p.userSpoke("the second account")
        _ = try p.done(evidence: "seen")
        #expect(p.isRunning)
    }

    @Test func glideCarriesAStepOnThreeTimesThenAsks() throws {
        let p = try planner()
        for _ in 0..<TaskPlan.continuesPerStep {
            #expect(p.afterTurn(reply: "Working on it.", screenUnchanged: false) == .carryOn)
            p.turnStarted()
        }
        #expect(isAsk(p.afterTurn(reply: "Working on it.", screenUnchanged: false)))
        #expect(!p.isRunning)
    }

    @Test func aFinishedStepGivesTheNextOneItsOwnContinues() throws {
        let p = try planner()
        for _ in 0..<TaskPlan.continuesPerStep {
            #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
            p.turnStarted()
        }
        _ = try p.done(evidence: "seen")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func aStepThatFailsAgainOnAnUnchangedScreenAsks() throws {
        let p = try planner()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: true)))
    }

    @Test func anUnchangedScreenAfterProgressIsFine() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        #expect(p.afterTurn(reply: "", screenUnchanged: true) == .carryOn)
    }

    @Test func aStepThatMayHaveSentIsNotRepeated() throws {
        let p = try planner()
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
    }

    @Test func aSentStepThatWasMarkedDoneCarriesOn() throws {
        let p = try planner()
        p.riskTaken()
        _ = try p.done(evidence: "sent")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func aSendForTheNextStepAfterADoneStepIsNotRepeated() throws {
        let p = try planner()
        _ = try p.done(evidence: "seen")
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
    }

    @Test func aTaskCutOffIsOnlyRepeatedWhenThatIsSafe() throws {
        let p = try planner(steps: 2)
        #expect(p.again == .safe)
        p.riskTaken()
        #expect(p.again == .mayRepeat)
        _ = try p.done(evidence: "sent")
        #expect(p.again == .safe, "the plan says that it is done")
        p.ownShellRan()
        #expect(p.again == .mayRepeat)
        p.turnStarted(sameTask: true)
        #expect(p.again == .mayRepeat, "the same step goes on")
        _ = try p.done(evidence: "ran")
        #expect(p.again == .nothingLeft)
        p.closeIfFinished()
        #expect(p.again == .nothingLeft, "only its report is missing")
        p.turnStarted()
        #expect(p.again == .safe)
        p.riskTaken()
        #expect(p.again == .mayRepeat)

        let stopped = try planner()
        stopped.pause()
        stopped.turnStarted()
        stopped.riskTaken()
        #expect(stopped.again == .mayRepeat, "the open plan is an earlier task's")
    }

    @Test func aQuestionWaitsForTheUser() throws {
        let p = try planner()
        #expect(p.afterTurn(reply: "Which account?", screenUnchanged: false) == .finish)
        #expect(!p.isRunning)
        #expect(p.isOpen)
        for (answer, resumes) in [("Go on.", true), ("Sure", true), ("resume please", true), ("the second one", true), ("My choice: Work", true),
                                  ("which ones are there", false), ("wait a moment", false), ("not that one", false), ("I will do it later", false),
                                  ("what is the weather like in Springfield", false), ("(heard hands-free) the second one", false)] {
            let waiting = try planner()
            _ = waiting.afterTurn(reply: "Which account?", screenUnchanged: false)
            waiting.userSpoke(answer)
            #expect(waiting.isRunning == resumes, "\(answer)")
        }
        p.pause()
        p.userSpoke("the second one")
        #expect(!p.isRunning, "nothing was asked since the stop")
    }

    @Test(arguments: [ContinueLater.note, RequestStart.partlyDoneNote])
    func aNoteOfGlidesOwnIsNoRefusal(note: String) throws {
        let p = try planner()
        p.pause()
        p.userSpoke(try #require(p.snapshot).resumeRequest + note)
        #expect(p.isRunning)
    }

    @Test func aLateAnswerToThePlansQuestionKeepsWhatItForbade() throws {
        let p = Planner()
        _ = try p.set(goal: "Write to Ana", steps: ["Write the letter", "Save it"], forbidden: [.send])
        #expect(!p.isAbout("the second one"))
        _ = p.afterTurn(reply: "Which account?", screenUnchanged: false)
        #expect(p.isAbout("the second one") && !p.isAbout("what is the weather like in Springfield"))
    }

    @Test func aNoToCarryingOnKeepsThePlanWaiting() throws {
        let p = try planner()
        p.riskTaken()
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
        for answer in ["No, don't continue", "do not carry on", "stop, I will check it", "nahi, ruk jao, keep it"] {
            p.userSpoke(answer)
            #expect(!p.isRunning, "\(answer)")
        }
        p.userSpoke("Resume the unfinished plan. Check the screen first and skip any step that already took effect. Carry on.")
        #expect(p.isRunning)
    }

    /// A plan must not go on after the user moves to another subject.
    @Test(arguments: ["save this as a task", "I will try tomorrow", "ok I'll do it later", "ok not now", "leave it for now", "stop",
                      "delete the other two tasks", "ok open the mail app", "what is the weather like in Springfield"])
    func anotherSubjectOrLaterLeavesThePlanAlone(said: String) throws {
        let p = Planner()
        _ = try p.set(goal: "Read every page of the website", steps: ["Read the pricing page", "Read the blog"])
        p.pause()
        p.userSpoke(said)
        #expect(!p.isRunning)
        // The model may still tick a step off while it does what the user asked for.
        _ = try p.done(evidence: "seen")
        #expect(!p.isRunning && p.afterTurn(reply: "Saved.", screenUnchanged: false) == .finish)
        p.userSpoke("go on with the blog")
        _ = try p.set(goal: "Read every page of the website", steps: ["Read the blog", "Read the docs"])
        _ = try p.done(evidence: "seen")
        #expect(p.isRunning)
    }

    @Test(arguments: ["Finish my essay in Pages", "Keep my Mac awake", "Check the rest of my inbox", "Look ahead at my calendar",
                      "Try the wifi again", "Ok, forget it, open Slack", "ok thanks"])
    func aWordOfGoingOnInAnotherRequestDoesNotStartThePlan(said: String) throws {
        let p = Planner()
        _ = try p.set(goal: "Plan the Goa trip", steps: ["Pick flights", "Pick a hotel"])
        p.pause()
        p.userSpoke(said)
        #expect(!p.isRunning)
        for goOn in ["(heard hands-free) Resume the unfinished plan. Check the screen first and skip any step that already took effect. Carry on.", "ok go ahead","do the rest", "Continue, but skip the photos"] {
            p.pause()
            p.userSpoke(goOn)
            #expect(p.isRunning, "\(goOn)")
        }
    }

    @Test(arguments: ["Send it to my work email address", "No, make it the blue one instead", "Change it to 5 star please",
                      "Set the budget to 20000 rupees", "Show me the cheaper ones first", "Add my wife as the second guest"])
    func anAnswerToThePlansQuestionKeepsIt(said: String) throws {
        for (answer, resumes) in [(said, true), ("what is the weather like in Springfield", false)] {
            let p = try planner()
            #expect(p.afterTurn(reply: "Which one?", screenUnchanged: false) == .finish)
            p.userSpoke(answer)
            _ = try p.done(evidence: "seen")
            #expect(p.isRunning == resumes, "\(answer)")
        }
    }

    @Test func puttingOffARunningPlanEndsIt() throws {
        for (said, goesOn) in [("I will try tomorrow", false), ("save this as a task", false), ("use the blue one", true), ("book it for tomorrow at 5", true),
                               ("Go on, I will do the payment later", true), ("Let's go on with the hotel for next week", true),
                               ("I want to do the meeting tomorrow, not Friday", true), ("The second one is sold out, leave it", true),
                               ("If it asks for a login, cancel it", true), ("ok, leave it for now", false), ("we'll finish the rest later", false)] {
            let p = try planner()
            p.userSpoke(said)
            #expect(p.isRunning == goesOn, "\(said)")
        }
    }

    @Test func onlyWordsThatGoOnWithThePlanMayLiftWhatItForbade() throws {
        let p = Planner { [clock] in clock.time }
        _ = try p.set(goal: "Write to Ana", steps: ["Write the letter", "Save it"], forbidden: [.send])
        #expect(p.held(for: "send the letter to Raj") == ([.send], false))
        #expect(p.held(for: "go ahead") == ([.send], true))
        #expect(p.held(for: "send Raj the invoice").risks.isEmpty)
        p.forbid([.delete], lifting: false)
        #expect(p.snapshot?.forbidden == [.send, .delete])
        clock.time += TaskPlan.banLasts
        #expect(p.held(for: "send the letter to Raj").risks.isEmpty, "days later it is another letter")
        #expect(p.held(for: "go ahead").risks == [.send, .delete])
        p.forbid([])
        #expect(p.snapshot?.forbidden == nil)
    }

    @Test func whatAPlanForbadeIsKeptOnlyForWordsAboutIt() throws {
        let p = Planner()
        _ = try p.set(goal: "Write to Ana", steps: ["Write the letter", "Save it"], forbidden: [.send])
        #expect(p.isAbout("continue") && p.isAbout("make the letter shorter") && !p.isAbout("send Raj the invoice"))
    }

    @Test func aBlockedStepAsksAndTheAnswerUnblocksIt() throws {
        let p = try planner()
        _ = try p.blocked(why: "a login is needed")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .ask("Step 1 needs you: a login is needed. How should I go on?"))
        p.userSpoke("done, carry on")
        #expect(p.snapshot?.steps[0].state == .todo)
    }

    @Test func glideStopsCarryingOnAnHourAfterTheUserLastSpoke() throws {
        let p = try planner()
        clock.time += TaskPlan.wallClock
        #expect(isAsk(p.afterTurn(reply: "", screenUnchanged: false)))
        p.userSpoke("continue")
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    // MARK: Without the user

    @Test func aPlanNobodyWatchesGoesOnPastQuestionsRisksAndAStuckScreen() throws {
        for (reply, risky, unchanged) in [("Which account?", false, false), ("", true, false), ("", false, true)] {
            let p = try planner()
            p.isUnattended = { true }
            if risky { p.riskTaken() }
            #expect(p.afterTurn(reply: reply, screenUnchanged: unchanged) == .carryOn, "\(reply) \(risky) \(unchanged)")
            p.turnStarted()
            #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
            let message = try #require(p.snapshot).continueMessage(request: "send the reports", unattended: true)
            #expect(message.contains("do not ask") && message.contains("send the reports"))
            #expect(message.contains(TaskPlan.riskNote) == risky, "also a turn later")
        }
        #expect(try !#require(planner().snapshot).continueMessage(request: "send the reports").contains("do not ask"))
    }

    @Test func aStepThatWillNotFinishIsSkippedAndReportedAtTheEnd() throws {
        let p = try planner(steps: 2)
        p.isUnattended = { true }
        for _ in 0...TaskPlan.continuesPerStep { #expect(p.afterTurn(reply: "", screenUnchanged: true) == .carryOn) }
        #expect(p.snapshot?.steps[0].state == .skipped && p.snapshot?.label == "Step 2 of 2")
        #expect(try p.blocked(why: "It wants a captcha").contains("last step"))
        #expect(p.afterTurn(reply: "Done. Skipped both.", screenUnchanged: false) == .finish, "the model's own report ends it")

        // When Glide skips the last step itself, one more turn writes the report.
        let last = try planner(steps: 2)
        last.isUnattended = { true }
        #expect(try last.done(evidence: "seen").contains("Step 2"))
        for _ in 0...TaskPlan.continuesPerStep { #expect(last.afterTurn(reply: "", screenUnchanged: false) == .carryOn) }
        let report = try #require(last.snapshot).continueMessage(request: "do both", unattended: true)
        #expect(report.contains("Write the report") && report.contains("Step 2, Step 2: Not finished"))
        #expect(last.afterTurn(reply: "One done, one skipped.", screenUnchanged: false) == .finish && last.snapshot == nil)
    }

    @Test func aPlanNobodyWatchesIsNotEndedForItsTime() throws {
        let p = try planner()
        p.isUnattended = { true }
        clock.time += 48 * 3600
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .carryOn)
    }

    @Test func anUnfinishedPlanIsOfferedOnceUntilTheUserSpeaksToIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-plan-\(UUID().uuidString)/plan.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        _ = try planner(file: file)
        #expect(Planner(file: file).takeOffer()?.label == "Step 1 of 3")
        let later = Planner(file: file)
        #expect(later.takeOffer() == nil, "also after another launch")
        #expect(later.isOpen, "“continue” still works")
        later.userSpoke("continue")
        #expect(Planner(file: file).takeOffer() != nil)
        #expect(Planner().takeOffer() == nil)
    }

    @Test func whatTheRequestForbadeIsKeptWithThePlan() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-plan-\(UUID().uuidString)/plan.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let p = Planner(file: file)
        _ = try p.set(goal: "Write to Ana", steps: ["Write", "Save"], forbidden: [.send])
        #expect(Planner(file: file).snapshot?.forbidden == [.send])
        p.forbid([])
        #expect(Planner(file: file).snapshot?.forbidden == nil)
    }

    @Test func aStopMeansNoMoreContinues() throws {
        let p = try planner()
        p.pause()
        #expect(p.afterTurn(reply: "", screenUnchanged: false) == .finish)
    }

    @Test func aFinishedPlanIsClosed() throws {
        let p = try planner(steps: 2)
        _ = try p.done(evidence: "a")
        _ = try p.done(evidence: "b")
        #expect(throws: GlideError.self) { try p.done(evidence: "c") }
        #expect(p.afterTurn(reply: "All done.", screenUnchanged: false) == .finish)
        #expect(p.snapshot == nil)
    }

    @Test func anOpenPlanSurvivesARestartButNeverResumesByItself() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-plan-\(UUID().uuidString)/plan.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let p = try planner(file: file)
        _ = try p.done(evidence: "seen")
        let again = Planner(file: file)
        #expect(again.snapshot?.label == "Step 2 of 3")
        #expect(!again.isRunning)
        #expect(again.afterTurn(reply: "", screenUnchanged: false) == .finish)
        again.discard()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func thePlanBlockIsShortAndOnlyThereWithAPlan() throws {
        #expect(Planner().block == nil)
        let p = Planner()
        _ = try p.set(goal: String(repeating: "g", count: 500), steps: (1...40).map { "\($0) " + String(repeating: "s", count: 300) })
        let block = try #require(p.block)
        #expect(block.contains("Now step 1"))
        #expect(block.count < 700)
    }

    @Test func opusPlanPlansOnOpusAndRunsOnSonnet() {
        #expect(ModelTier.cliModel(ModelTier.opusPlan, planOpen: false) == "opus")
        #expect(ModelTier.cliModel(ModelTier.opusPlan, planOpen: true) == "sonnet")
        #expect(ModelTier.cliModel("haiku", planOpen: true) == "haiku")
    }
}
