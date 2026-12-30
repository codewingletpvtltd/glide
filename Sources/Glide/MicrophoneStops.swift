import AVFoundation
import Foundation

/// Stops microphones away from the main thread. CoreAudio can wait without end for its own audio thread there, which
/// froze Glide on 26 Dec 2026. One that does not stop is given up on, and since it can hold up the next one too, a
/// microphone is tried out in the background before Glide opens one again.
@MainActor
final class MicrophoneStops {
    static let shared = MicrophoneStops()

    private let limit: TimeInterval
    private let tryOut: @Sendable () -> Void
    private var stopping: Set<UUID> = []
    private var stuck: Set<UUID> = []
    private var waiting: [(Bool) -> Void] = []
    /// The try-out that runs, and whether it is over its time.
    private var trying: (id: UUID, began: Date, late: Bool)?
    /// How long after a try-out that hangs another one is made.
    private let again: TimeInterval

    init(limit: TimeInterval = 2, again: TimeInterval = 30, tryOut: @escaping @Sendable () -> Void = MicrophoneStops.openAndStop) {
        self.limit = limit
        self.again = again
        self.tryOut = tryOut
    }

    /// One is still being stopped or tried out, or never stopped: a new one must not be opened before `whenFree` says so.
    var busy: Bool { !stopping.isEmpty || !stuck.isEmpty || trying != nil }

    func stop(_ stop: @escaping @Sendable () -> Void) {
        let id = UUID()
        stopping.insert(id)
        // A thread of its own: one that hangs must not hold up a queue.
        Thread.detachNewThread {
            stop()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.stopping.remove(id)
                self.stuck.remove(id)
                self.settle()
            } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { MainActor.assumeIsolated {
            guard self.stopping.remove(id) != nil else { return }
            VoiceLog.add("microphone: it did not stop in time, given up on")
            self.stuck.insert(id)
            self.settle()
        } }
    }

    /// Runs `then` once a microphone can be opened, at once when none is stopping. False: the Mac's audio does not answer.
    func whenFree(_ then: @escaping (Bool) -> Void) {
        guard busy else { return then(true) }
        waiting.append(then)
        settle()
    }

    private func settle() {
        guard stopping.isEmpty, !waiting.isEmpty else { return }
        if let trying {
            guard trying.late else { return }
            // Seldom, as each one that hangs keeps a thread.
            guard Date().timeIntervalSince(trying.began) > again else { return tell(false) }
        } else if stuck.isEmpty {
            return tell(true)
        }
        let id = UUID(), tryOut = self.tryOut
        trying = (id, Date(), false)
        Thread.detachNewThread {
            tryOut()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.trying?.id == id else { return }
                self.trying = nil
                self.stuck = []
                self.settle()
            } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { MainActor.assumeIsolated {
            guard self.trying?.id == id else { return }
            self.trying?.late = true
            self.tell(false)
        } }
    }

    private func tell(_ free: Bool) {
        let told = waiting
        waiting = []
        for then in told { then(free) }
    }

    /// An error is an answer too: it is told when Glide opens the microphone itself.
    @Sendable private nonisolated static func openAndStop() {
        try? catching {
            let engine = AVAudioEngine()
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return }
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { _, _ in }
            try engine.start()
            engine.stop()
        }
    }
}

/// A running microphone. Once closed no more sound comes from it, although it stops a moment later.
final class OpenMicrophone: @unchecked Sendable {
    private let engine: AVAudioEngine
    private let lock = NSLock()
    private var open = true

    init(_ engine: AVAudioEngine) { self.engine = engine }

    /// On the audio thread, for each buffer.
    func pass(_ body: () -> Void) {
        lock.withLock { if open { body() } }
    }

    func close() { lock.withLock { open = false } }

    /// Not on the main thread, see `MicrophoneStops`.
    func stop() {
        try? catching {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}
