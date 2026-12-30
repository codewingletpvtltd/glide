import AVFoundation
import Foundation
import os
import Testing
@testable import Glide

/// Microphones that take long to stop, or never do.
@MainActor
struct MicrophoneStopsTests {
    /// Stands in for CoreAudio waiting without end; let go when the test ends.
    private final class Hang: @unchecked Sendable {
        private let gate = DispatchSemaphore(value: 0)
        func wait() { _ = gate.wait(timeout: .now() + 8) }
        func end() { for _ in 0..<10 { gate.signal() } }
    }

    private func voice(_ stops: MicrophoneStops, stop: @escaping @Sendable () -> Void, opened: @escaping () -> Void = {}) -> Voice {
        Voice(backup: AudioBackup(folder: TestSetup.workdir(), keep: { 0 }), testMicrophone: {
            opened()
            return SpeechAudio.format
        }, testStop: stop, stops: stops)
    }

    @Test func aStopThatNeverReturnsHoldsNothingUpAndANewMicrophoneOpens() async throws {
        let hang = Hang(), stops = MicrophoneStops(limit: 0.3, tryOut: {})
        defer { hang.end() }
        var opened = 0, lost = 0
        let v = voice(stops, stop: { hang.wait() }) { opened += 1 }
        v.onMicrophoneLost = { lost += 1 }
        try v.start { _ in }
        let start = Date()
        v.cancel()
        try v.start { _ in }
        #expect(Date().timeIntervalSince(start) < 2, "the main thread waited for the microphone")
        #expect(opened == 1, "the new one waits for the old one")
        #expect(await TestSetup.until(5) { opened == 2 })
        v.heard("open my mail", segmentDone: false)
        #expect(await v.finish() == "open my mail")
        #expect(lost == 0)
    }

    @Test func whenTheMacsSoundHangsTheUserIsToldInsteadOfFreezing() async throws {
        let hang = Hang(), stops = MicrophoneStops(limit: 0.3, tryOut: { hang.wait() })
        defer { hang.end() }
        var opened = 0, lost = 0
        let v = voice(stops, stop: { hang.wait() }) { opened += 1 }
        v.onMicrophoneLost = { lost += 1 }
        try v.start { _ in }
        v.cancel()
        try v.start { _ in }
        #expect(await TestSetup.until(5) { lost == 1 })
        #expect(opened == 1)
        v.cancel()

        // Once it answers again, so does the microphone.
        hang.end()
        #expect(await TestSetup.until(5) { !stops.busy })
        try v.start { _ in }
        #expect(opened == 2)
        v.cancel()
    }

    @Test func aMicrophoneIsTriedOutAgainAfterATryOutThatHung() async throws {
        let hang = Hang(), tries = OSAllocatedUnfairLock(initialState: 0)
        defer { hang.end() }
        let stops = MicrophoneStops(limit: 0.1, again: 0.5, tryOut: {
            if tries.withLock({ $0 += 1; return $0 }) == 1 { hang.wait() }
        })
        stops.stop { hang.wait() }
        var answers: [Bool] = []
        stops.whenFree { answers.append($0) }
        #expect(await TestSetup.until(3) { answers == [false] })
        #expect(stops.busy)
        try await Task.sleep(nanoseconds: 600_000_000)
        stops.whenFree { answers.append($0) }
        #expect(await TestSetup.until(3) { answers == [false, true] })
        #expect(!stops.busy)
    }

    @Test func aRequestThatEndsWhileTheMicrophoneRestartsIsStartedAgain() async throws {
        let stops = MicrophoneStops(limit: 5, tryOut: {})
        var opened = 0, renewed = 0
        let v = voice(stops, stop: { Thread.sleep(forTimeInterval: 0.2) }) { opened += 1 }
        v.testRenew = { renewed += 1 }
        try v.start { _ in }
        v.restartEngine(watching: false)
        v.requestEnded(at: Date() + 6)
        #expect(await TestSetup.until(5) { opened == 2 })
        #expect(renewed == 1)
        v.cancel()
    }

    @Test func aRecordingDroppedWhileItWaitsOpensNoMicrophone()async throws {
        let stops = MicrophoneStops(limit: 5, tryOut: {})
        var opened = 0
        let v = voice(stops, stop: { Thread.sleep(forTimeInterval: 0.2) }) { opened += 1 }
        try v.start { _ in }
        v.cancel()
        try v.start { _ in }
        v.cancel()
        #expect(await TestSetup.until(5) { !stops.busy })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(opened == 1)
    }
}
