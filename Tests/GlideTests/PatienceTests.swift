import Foundation
import Testing
@testable import Glide

struct PatienceTests {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 0)
        func advance(_ seconds: TimeInterval) { time += seconds }
    }

    private let clock = Clock()

    private func patience() -> Patience {
        let p = Patience(nudgeAfter: 90, giveUpAfter: 180, taskLimit: 3600) { [clock] in clock.time }
        p.start()
        return p
    }

    @Test func nudgesOnceAfterTheSoftLimit() {
        let p = patience()
        clock.advance(89)
        #expect(p.takeNudge() == nil)
        clock.advance(2)
        #expect(p.takeNudge()?.contains("carry on") == true)
        #expect(p.takeNudge() == nil)
    }

    @Test func aLineThatStaysGetsANoteAgainAndAgain() {
        var note = ProgressNote()
        #expect(note.due(now: clock.time) == nil, "no task")
        note.showed("Searching the web", now: clock.time)
        clock.advance(30)
        note.showed("Searching the web", now: clock.time)
        #expect(note.due(now: clock.time) == nil)
        clock.advance(10)
        #expect(note.due(now: clock.time) == "Still on it (40 seconds): Searching the web", "the same line again is no news")
        #expect(note.due(now: clock.time) == nil)
        note.heard("\n12 of 25 found\nGoing on", now: clock.time)
        clock.advance(40)
        #expect(note.due(now: clock.time) == "12 of 25 found")
        clock.advance(40)
        #expect(note.due(now: clock.time) == "Still on it (2 min 0 s): Searching the web")
        clock.advance(39)
        note.heard("Nothing new on this page", now: clock.time)
        note.showed("Opening Mail", now: clock.time)
        clock.advance(39)
        #expect(note.due(now: clock.time) == nil)
        note.showed("Reading the page", now: clock.time)
        clock.advance(40)
        #expect(note.due(now: clock.time) == "Still on it (40 seconds): Reading the page", "the words were about an earlier step")
    }

    @Test func aTaskNobodyWatchesEndsOnlyWhenNothingHappensInIt() {
        let p = patience()
        p.start(unattended: true)
        clock.advance(14 * 60)
        #expect(!p.shouldGiveUp)
        #expect(p.takeNudge()?.contains("skip the item") == true)
        for _ in 0..<200 {
            p.active()
            clock.advance(600)
            #expect(!p.shouldGiveUp)
        }
        p.active()
        #expect(p.takeNudge() == nil, "no warning of a limit it does not have, and no second nudge for the same step")
        p.pause()
        clock.advance(3600)
        p.resume()
        #expect(!p.shouldGiveUp)
        clock.advance(15 * 60)
        #expect(p.shouldGiveUp, "it hangs")
        p.start()
        clock.advance(179)
        p.active()
        clock.advance(2)
        #expect(p.shouldGiveUp, "the next task has the usual limits")

        var budget = StepBudget()
        let steps = (1...StepBudget.unattendedPerStep).first { _ in budget.use(unattended: true) }
        #expect(steps == StepBudget.unattendedPerStep)
        budget.start()
        #expect((1...StepBudget.perStep).first { _ in budget.use() } == StepBudget.perStep)
    }

    /// The user switches Unrestricted off or on while a task runs.
    @Test func theLimitsFollowTheModeWhileATaskRuns() {
        let p = patience()
        p.start(unattended: true)
        for _ in 0..<20 {
            clock.advance(600)
            p.active()
        }
        p.keepUp(unattended: false)
        #expect(!p.shouldGiveUp, "the hours before do not count")
        clock.advance(181)
        p.active()
        #expect(p.shouldGiveUp)
        p.keepUp(unattended: true)
        #expect(!p.shouldGiveUp)
        p.pause()
        p.keepUp(unattended: false)
        clock.advance(600)
        #expect(!p.shouldGiveUp, "a question that is open stays open")

        // Past the lower limit already when it is switched off: the next call is the last, and said once.
        var budget = StepBudget()
        for _ in 0..<(StepBudget.perStep + 50) where budget.use(unattended: true) { Issue.record("too early") }
        #expect((0..<20).map { _ in budget.use() } == [true] + Array(repeating: false, count: 19))
        budget.start()
        let first = budget.use()
        #expect(!first)
    }

    @Test func limitsApplyToEachStepNotTheWholeTask() {
        let p = patience()
        for _ in 0..<10 {
            clock.advance(170)
            #expect(!p.shouldGiveUp)
            p.stepped()
        }
        clock.advance(100)
        #expect(p.takeNudge() != nil)
        p.stepped()
        clock.advance(100)
        #expect(p.takeNudge() != nil)
    }

    @Test func aWholeTaskStillHasACeilingWithAWarningFirst() {
        let p = patience()
        for _ in 0..<30 {
            clock.advance(100)
            p.stepped()
        }
        #expect(p.takeNudge()?.contains("stopped in 10") == true)
        #expect(!p.shouldGiveUp)
        for _ in 0..<6 {
            clock.advance(100)
            p.stepped()
        }
        #expect(p.shouldGiveUp)
    }

    @Test func theToolBudgetIsPerStepWithATaskCeiling() {
        var budget = StepBudget()
        var limits = 0
        for _ in 0..<1499 {
            if budget.sinceProgress == 100 { budget.progressed() }
            if budget.use() { limits += 1 }
        }
        #expect(limits == 0)
        let atCeiling = budget.use()
        #expect(atCeiling)

        var stalled = StepBudget()
        for _ in 1..<StepBudget.perStep where stalled.use() { limits += 1 }
        let atStepLimit = stalled.use()
        #expect(limits == 0)
        #expect(atStepLimit)
    }

    @Test func givesUpAfterTheHardLimit() {
        let p = patience()
        clock.advance(179)
        #expect(!p.shouldGiveUp)
        clock.advance(2)
        #expect(p.shouldGiveUp)
    }

    @Test func timeWaitingForTheUserDoesNotCount() {
        let p = patience()
        clock.advance(60)
        p.pause()
        clock.advance(600)
        #expect(!p.shouldGiveUp)
        p.resume()
        clock.advance(60)
        #expect(!p.shouldGiveUp)
        clock.advance(61)
        #expect(p.shouldGiveUp)
    }

    @Test func newDirectionFromTheUserStartsTheClockAgain() {
        let p = patience()
        clock.advance(170)
        p.start()
        clock.advance(100)
        #expect(!p.shouldGiveUp)
    }

    @Test func nothingHappensWithoutATask() {
        let p = patience()
        p.end()
        clock.advance(10_000)
        #expect(!p.shouldGiveUp)
        #expect(p.takeNudge() == nil)
    }
}
