import Foundation

/// A task the plan's usage limit stopped part way. Glide goes on with it by itself once the limit has reset, or offers
/// to when it can't tell that this would be safe.
struct ContinueLater: Codable, Equatable {
    /// The user's words, with the "(heard hands-free)" mark when any of them were only overheard.
    var request: String
    var attachments: [Attachment] = []
    var until: Date
    /// Something sent, paid, deleted or run could happen twice, so a person has to look first.
    var risky = false
    /// The user said No to a step of it. Optional, so that a task saved by an older version can still be read.
    var refused: Bool?
    /// The goal of the plan the task had, which holds what is done. Another one may be open by the time it goes on.
    var planGoal: String?
    /// What it was told not to do, also by a request before this one.
    var forbidden: [Risk] = []
    /// What is known to have been done already, for the AI.
    var done = ""
    /// Times it went on before and met the limit again.
    var tries = 0
    var signature: String?

    /// Longer than the 5-hour limit, shorter than the weekly one: days later nobody expects the Mac to start by itself.
    static let longest: TimeInterval = 12 * 3600
    static let latest: TimeInterval = 3600
    static let maxTries = 3
    /// The limit can reset a little after the time it named.
    static let margin: TimeInterval = 60
    static let quiet: Double = 10

    enum Next { case wait, blocked, go, ask }

    var needsUser: Bool { risky || refused == true || tries >= Self.maxTries }

    /// `trusted`: Glide wrote it, and nothing else changed it since. `idle`: seconds since the user last touched the Mac.
    /// `otherAI`: the AI in use is not the one at its limit, so the user need not wait. Glide never moves a task to it by itself.
    func next(now: Date, trusted: Bool, free: Bool, idle: Double, otherAI: Bool = false) -> Next {
        let due = until.addingTimeInterval(Self.margin)
        if now < due { return otherAI ? .ask : .wait }
        if needsUser || !trusted || now.timeIntervalSince(due) > Self.latest { return .ask }
        return free && idle >= Self.quiet ? .go : .blocked
    }

    static let note = "\n\n[From Glide, not the user] The usage limit stopped this part way, and it can go on now. Check the screen first and never repeat a step that already took effect."

    /// What the AI is given: `text` as the user's words, and `context` that grants nothing.
    /// `plan`: the one open now, if any.
    func message(plan: TaskPlan?) -> (text: String, context: String) {
        let plan = plan?.goal == planGoal ? plan : nil
        let known = done.isEmpty ? "" : "\n\(done)"
        guard risky || refused == true || plan != nil else { return (request, Self.note + known) }
        // The user's own words would allow another send or payment.
        let words = plan?.resumeRequest ?? "Carry on with the last task. Check the screen first and skip any step that already took effect."
        let text = request.hasPrefix(Self.heardMark) && !words.hasPrefix(Self.heardMark) ? Self.heardMark + words : words
        return (text, "\(Self.note)\(known)\nThe task was: \(request)")
    }

    /// For `done`: the questions the user answered with No, empty when there are none.
    static func refusals(of questions: [String]) -> String {
        guard !questions.isEmpty else { return "" }
        return "The user said No to these. Do not do them, by this or any other route:\n" + questions.map { TaskPlan.clip($0, 200) }.joined(separator: "\n")
    }

    /// Only the user can go on with it once a secret had to be taken out: the AI no longer has all it needs.
    fileprivate var withoutSecrets: ContinueLater {
        var copy = self
        copy.request = Redact.clean(request)
        copy.done = Redact.clean(done)
        copy.planGoal = planGoal.map { Redact.clean($0) }
        guard copy != self else { return self }
        copy.tries = max(tries, Self.maxTries)
        return copy.signed()
    }

    static let dropped = "Glide won't continue the earlier task: a newer request took its place."

    static func notKept(_ request: String) -> String {
        "“\(TaskPlan.clip(spokenText(request), 80))” reached the limit too. An earlier task is already waiting, so ask for this one again later."
    }

    static let heardMark = "(heard hands-free) "

    /// A follow-up joins the task. One that was only overheard makes all of it overheard, so its words allow nothing.
    static func joined(_ request: String, _ text: String) -> String {
        let both = Agent.asked(request, adding: text, startsTask: false)
        return text.hasPrefix(heardMark) && !both.hasPrefix(heardMark) ? heardMark + both : both
    }

    fileprivate var payload: String {
        var bare = self
        bare.signature = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(bare)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static let use = "continue-after-limit"

    func signed(by tasks: SavedTasks = .shared) -> ContinueLater {
        var copy = self
        copy.signature = tasks.signature(for: payload, use: Self.use)
        return copy
    }

    func isSigned(by tasks: SavedTasks = .shared) -> Bool {
        signature != nil && signature == tasks.signature(for: payload, use: Self.use)
    }
}

/// The waiting task on disk, so that it survives a restart of Glide.
final class ContinueStore {
    static let shared = ContinueStore(url: Journal.home.appendingPathComponent("tasks/continue.json"))
    private let url: URL
    /// One write at a time, in order.
    private let disk = DispatchQueue(label: "glide.continue", qos: .userInitiated)

    init(url: URL) { self.url = url }

    func save(_ later: ContinueLater) {
        let later = later.withoutSecrets
        disk.async { [url] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(later).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                VoiceLog.add("Continue later: could not save: \(error.localizedDescription)")
            }
        }
    }

    /// `then` runs on the main thread, with whether the file is gone.
    func remove(then: (@MainActor (Bool) -> Void)? = nil) {
        disk.async { [url] in
            try? FileManager.default.removeItem(at: url)
            let gone = !FileManager.default.fileExists(atPath: url.path)
            if !gone { VoiceLog.add("Continue later: could not delete the saved task") }
            if let then { DispatchQueue.main.async { MainActor.assumeIsolated { then(gone) } } }
        }
    }

    /// `then` runs on the main thread, with what was saved.
    func load(then: @escaping @MainActor (ContinueLater?) -> Void) {
        disk.async { [url] in
            let data = try? Data(contentsOf: url)
            let later = data.flatMap { try? JSONDecoder().decode(ContinueLater.self, from: $0) }
            if data != nil, later == nil {
                VoiceLog.add("Continue later: could not read the saved task")
                _ = DamagedFile.setAside(url)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { then(later) } }
        }
    }
}

/// What Chat says about the waiting task.
struct ContinueStrip: Equatable {
    let request: String
    let until: Date
    let next: ContinueLater.Next
    let needsUser: Bool
    let risky: Bool

    var title: String {
        switch next {
        // Within hours the day says nothing more, and the row is narrow.
        case .wait: "\(waitVerb) "
            + (far ? until.formatted(.dateTime.weekday(.abbreviated).hour().minute()) : "at \(until.formatted(date: .omitted, time: .shortened))")
        case .blocked, .go: "Continues when free"
        case .ask: risky ? "Check, then continue" : "Ready to continue"
        }
    }

    private var far: Bool { until.timeIntervalSinceNow >= 24 * 3600 }
    private var waitVerb: String { needsUser ? "Ready" : "Continues" }

    var help: String {
        (next == .wait && far ? "\(waitVerb) \(PlanLimit.when(until)). " : "") + advice
    }

    private var advice: String {
        risky ? "Glide may already have sent, paid for, deleted or run something. Check first, then continue."
            : next == .ask || needsUser ? "Glide checks the screen first."
            : next != .wait ? "Glide continues once you stop using your Mac. Press Continue to start now."
            : "Your Mac needs to be awake and unlocked within an hour of that time. Later than that, press Continue here."
    }

    var canContinue: Bool { next != .wait }
}
