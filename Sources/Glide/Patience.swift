import Foundation

/// How long Glide may work between two progress updates to the user before it is asked for one, and before it
/// is stopped and asks the user. A whole task also has a ceiling. Time spent waiting for the user's answer to a
/// confirmation does not count. A task that goes on without the user is stopped only when nothing at all happens in it.
final class Patience {
    private let lock = NSLock()
    private let nudgeAfter: TimeInterval
    private let usualLimits: Limits
    private let unattendedLimits: Limits
    private let now: () -> Date
    private var unattended = false
    private var startedAt: Date?
    private var stepAt: Date?
    private var pausedAt: Date?
    private var paused: TimeInterval = 0
    private var stepPaused: TimeInterval = 0
    /// The last sign of life, which unlike `stepAt` needs no word to the user.
    private var activeAt: Date?
    private var activePaused: TimeInterval = 0
    private var nudged = false
    private var warnedOfLimit = false

    /// How long a quiet step and a whole task may take.
    private struct Limits { let step, task: TimeInterval }
    private var limits: Limits { unattended ? unattendedLimits : usualLimits }

    /// `now` stands still while the Mac sleeps, so a closed lid does not make a task look stuck.
    init(nudgeAfter: TimeInterval = 45, giveUpAfter: TimeInterval = 300, taskLimit: TimeInterval = 3600,
         now: @escaping () -> Date = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }) {
        self.nudgeAfter = nudgeAfter
        self.usualLimits = Limits(step: giveUpAfter, task: taskLimit)
        self.unattendedLimits = Limits(step: 15 * 60, task: .infinity)
        self.now = now
    }

    /// A new task, or new direction from the user for the running one. `unattended`: it goes on without asking the user.
    func start(unattended: Bool = false) {
        lock.withLock { begin(unattended: unattended) }
    }

    /// The user may switch Unrestricted on or off while a task runs. The limits then change, and count from here.
    func keepUp(unattended: Bool) {
        lock.withLock {
            guard startedAt != nil, pausedAt == nil, self.unattended != unattended else { return }
            begin(unattended: unattended)
        }
    }

    private func begin(unattended: Bool) {
        self.unattended = unattended
        startedAt = now()
        stepAt = startedAt
        activeAt = startedAt
        pausedAt = nil
        paused = 0
        stepPaused = 0
        activePaused = 0
        nudged = false
        warnedOfLimit = false
    }

    /// Glide told the user where it is, so a new step begins.
    func stepped() {
        lock.withLock {
            guard startedAt != nil else { return }
            stepAt = pausedAt ?? now()
            stepPaused = 0
            nudged = false
            markActive()
        }
    }

    /// The AI did something, whether or not it told the user.
    func active() {
        lock.withLock { if startedAt != nil { markActive() } }
    }

    private func markActive() {
        activeAt = pausedAt ?? now()
        activePaused = 0
    }

    func end() {
        lock.withLock { startedAt = nil }
    }

    func pause() {
        lock.withLock { if pausedAt == nil { pausedAt = now() } }
    }

    func resume() {
        lock.withLock {
            if let p = pausedAt {
                let waited = now().timeIntervalSince(p)
                paused += waited
                stepPaused += waited
                activePaused += waited
            }
            pausedAt = nil
        }
    }

    private func spent(since start: Date?, paused: TimeInterval) -> TimeInterval {
        guard let start else { return 0 }
        return (pausedAt ?? now()).timeIntervalSince(start) - paused
    }

    private var inTask: TimeInterval { spent(since: startedAt, paused: paused) }
    private var inStep: TimeInterval { spent(since: stepAt, paused: stepPaused) }

    private var quiet: TimeInterval { unattended ? spent(since: activeAt, paused: activePaused) : inStep }

    var shouldGiveUp: Bool {
        lock.withLock { startedAt != nil && pausedAt == nil && (quiet >= limits.step || inTask >= limits.task) }
    }

    /// A note for the agent: once per step when it has gone quiet, and once when the task nears its ceiling.
    func takeNudge() -> String? {
        lock.withLock {
            guard startedAt != nil else { return nil }
            if !warnedOfLimit, inTask >= limits.task - 600 {
                warnedOfLimit = true
                return "[From Glide, not the user's screen] This task has been running for \(Int(inTask / 60)) minutes and will be stopped in 10. Finish the item you are on, then stop and tell the user in a few short lines what is done and what is left."
            }
            guard !nudged, inStep >= nudgeAfter else { return nil }
            nudged = true
            return "[From Glide, not the user's screen] You have worked for \(Int(inStep)) seconds since your last update to the user. Tell them in one short sentence where you are, with what you have found so far, then carry on with the task. "
                + (unattended ? "If you are blocked, try another way. If that does not work either, skip the item, go on with the rest and say so at the end."
                              : "Only if you are blocked and need them, stop and make your final message one short question about what you need.")
        }
    }
}

/// What the bar says when it has shown the same line for a while, such as during a web search or a helper's work. It
/// comes from Glide itself, as the AI can't say anything while its tool runs.
struct ProgressNote {
    /// Looked at every 5 seconds, so a note comes at most 45 seconds after the last change.
    static let every: TimeInterval = 40
    private var line = ""
    private var said: String?
    private var saidAt = Date.distantPast
    private var since = Date.distantPast
    private var changedAt = Date.distantPast

    mutating func showed(_ text: String, now: Date) {
        guard text != line else { return }
        line = text
        restart(now: now)
        // Words from before an earlier step say nothing about this one.
        if now.timeIntervalSince(saidAt) > 10 { said = nil }
    }

    /// The AI's own words are in Chat only, so the next note repeats them for someone who sees just the bar.
    mutating func heard(_ text: String, now: Date) {
        guard let first = text.split(whereSeparator: \.isNewline).first else { return }
        said = String(first)
        saidAt = now
    }

    /// Time spent waiting for the user is not the step's.
    mutating func restart(now: Date) {
        since = now
        changedAt = now
    }

    mutating func reset() { self = ProgressNote() }

    mutating func due(now: Date) -> String? {
        guard !line.isEmpty, now.timeIntervalSince(changedAt) >= Self.every else { return nil }
        changedAt = now
        defer { said = nil }
        return said ?? "Still on it (\(soFar(Int(now.timeIntervalSince(since))))): \(line)"
    }
}

/// How many tool calls Glide may make between two progress updates, and in a whole task.
struct StepBudget {
    static let perStep = 150
    static let perTask = 1500
    /// The same for a task that goes on without the user, which may run all night.
    static let unattendedPerStep = 400
    static let unattendedPerTask = 12_000
    private(set) var total = 0
    private(set) var sinceProgress = 0
    private var isSpent = false

    mutating func start() {
        total = 0
        sinceProgress = 0
        isSpent = false
    }

    mutating func progressed() { sinceProgress = 0 }

    /// Counts one tool call. True once, for the first call at or past a limit: the limits get lower when the user switches
    /// Unrestricted off during the task.
    mutating func use(unattended: Bool = false) -> Bool {
        total += 1
        sinceProgress += 1
        guard !isSpent, sinceProgress >= (unattended ? Self.unattendedPerStep : Self.perStep) || total >= (unattended ? Self.unattendedPerTask : Self.perTask) else { return false }
        isSpent = true
        return true
    }
}
