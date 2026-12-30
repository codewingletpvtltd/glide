import Foundation
import Testing
@testable import Glide

struct RecogniserFailuresTests {
    @Test func oneRecogniserServesALanguageUntilItFailsOrIsNoLongerGood() {
        var kept = KeptByLanguage<Int>(), made = 0
        func next(_ language: String, good: Bool = true) -> Int? {
            kept.value(for: language, isGood: { _ in good }) {
                made += 1
                return language == "xx" ? nil : made
            }
        }
        #expect((0..<20).map { _ in next("en") } == Array(repeating: 1, count: 20))
        #expect(next("en", good: false) == 2)
        #expect(next("hi") == 3 && next("hi") == 3)
        #expect(next("xx") == nil)
        #expect(next("hi") == 3, "a language macOS does not know leaves the last one")
        kept.forget()
        #expect(next("hi") == 5)
    }

    /// The real one, which needs no permission to be made.
    @Test @MainActor func appleRecognisersAreNotMadeAgainForEachRecording() throws {
        let first = try #require(AppleRecogniser.of("en-US", for: .status))
        guard first.isAvailable, first.supportsOnDeviceRecognition else { return }
        #expect(AppleRecogniser.of("en-US", for: .status) === first)
        #expect(AppleRecogniser.of("en-US", for: .key) !== first)
    }

    @Test func listeningIsTriedAgainLessAndLessOftenAndTheReasonIsSaidOnce() {
        var retry = ListeningRetry()
        var now = Date()
        let waits = (0..<7).map { _ -> TimeInterval in
            let wait = retry.wait(now: now)
            now += wait
            return wait
        }
        #expect(waits == [1, 5, 15, 60, 300, 300, 300], "it never gives up")
        let first = retry.shouldSay("No microphone")
        _ = retry.wait(now: now)
        let again = retry.shouldSay("No microphone")
        #expect(first && !again)
        let startsOver = retry.wait(now: now + 3600) == 1, newTrouble = retry.shouldSay("No microphone")
        #expect(startsOver && newTrouble)
    }

    @Test func onlyQuickFailuresInARowCountAsBroken() {
        var f = RecogniserFailures()
        let durations: [Double] = [0.1, 0.1, 0.1, 0.1, 30, 0.1, 0.1, 0.1, 0.1, 0.1]
        let broken = durations.map { f.isBroken(after: $0) }
        #expect(broken == Array(repeating: false, count: 9) + [true])
    }

    @Test func aStretchOfSilenceIsNotAQuickFailure() {
        #expect(RecogniserFailures.isQuick(0.1))
        #expect(!RecogniserFailures.isQuick(8))
    }
}
