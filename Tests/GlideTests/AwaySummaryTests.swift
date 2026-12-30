import Foundation
import Testing
@testable import Glide

@MainActor
struct AwaySummaryTests {
    @Test func itSaysHowEachMissedTaskEnded() throws {
        let log = ChatLog()
        func task(_ request: String, _ outcome: ChatLog.Turn.Outcome, _ unseen: AwayEnding?) {
            log.asked(request)
            if request == "buy it" { log.skipped(SkippedStep(question: "Pay in Safari?", why: "Why.")) }
            log.ended(outcome, unseen: unseen)
        }
        task("seen already", .replied("Done"), nil)
        task("rename files", .replied("Renamed\n34 files."), .finished)
        task("book a flight", .replied("Which one?"), .init(reply: "Which one?"))
        task("open the site", .replied("I couldn't open it."), .init(reply: "I couldn't open it."))
        task("check mail", .failed("No network"), .failed)
        task("buy it", .replied("Stopped."), .finished)
        let summary = try #require(AwaySummary(log.unseen))
        #expect(summary.lines.map(\.title) == ["rename files", "book a flight", "open the site", "check mail"])
        #expect(summary.lines[0].detail == "Renamed 34 files.")
        #expect(summary.counts == "1 finished, 2 didn't finish, 1 needs your answer, 1 skipped")
        #expect(summary.skipped.map(\.item.what) == ["Pay in Safari?"])

        _ = log.startSkipped(summary.skipped[0].turn, summary.skipped[0].index)
        #expect(AwaySummary(log.unseen)?.skipped.isEmpty == true)
        log.awaySeen()
        #expect(AwaySummary(log.unseen) == nil)
    }

    @Test func aStoppedTaskAloneIsNothingToSay() {
        let log = ChatLog()
        log.asked("open mail")
        log.ended(.replied("Stopped."), unseen: .finished)
        #expect(AwaySummary(log.unseen) == nil)
    }

    @Test func itIsDueOnlyWhenTheEndWasProbablyMissed() {
        #expect(!AwaySummary.isDue(untouched: 299, locked: false, skipped: false))
        #expect(AwaySummary.isDue(untouched: 300, locked: false, skipped: false))
        #expect(AwaySummary.isDue(untouched: 0, locked: true, skipped: false))
        #expect(AwaySummary.isDue(untouched: 0, locked: false, skipped: true))
    }

    @Test func aTaskThatGoesOnLaterOnlyTellsWhatItSkipped() {
        let log = ChatLog()
        log.asked("buy it")
        log.skipped(SkippedStep(question: "Pay in Safari?", why: "Why."))
        log.ended(.failed("Your usage limit"), unseen: .continued)
        #expect(AwaySummary(log.unseen)?.counts == "1 skipped")
    }

    /// A task cut off by a crash or a restart must not lose the steps that were left out.
    @Test func aTaskCutOffWithSkippedStepsIsToldAtTheNextStart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("chat.json")
        let log = ChatLog(file: file)
        log.asked("open mail")
        log.ended(.replied("Done"))
        log.asked("buy it")
        log.skipped(SkippedStep(question: "Pay in Safari?", why: "Why."))
        log.flush()
        let next = ChatLog(file: file)
        #expect(next.unseen.map(\.request) == ["buy it"])
        #expect(AwaySummary(next.unseen)?.counts == "1 didn't finish, 1 skipped")
    }
}
