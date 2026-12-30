import Foundation

/// A step that was not done because nobody answered its question.
struct SkippedStep: Codable, Equatable {
    /// The question that got no answer.
    let what: String
    /// Why it was asked and why it was skipped.
    let why: String
    /// In a saved task: the step to carry on from.
    var step: Int?
    /// The saved task was started by words Glide overheard, which allow nothing.
    var overheard: Bool?
    /// What the task was told not to do, also by an earlier request.
    var forbidden: [Risk]?
    /// "Do it now" was pressed.
    var started = false

    init(question: String, why: String, step: Int? = nil, overheard: Bool? = nil, forbidden: [Risk]? = nil) {
        self.forbidden = forbidden
        what = Self.kept(question)
        self.why = why
        self.step = step
        self.overheard = overheard
    }

    /// The text of a message is left out, and so is anything secret.
    static func kept(_ question: String) -> String {
        let end = question.range(of: " Last typed: “")?.lowerBound ?? question.endIndex
        return String(Redact.clean(String(question[..<end])).prefix(300))
    }

    /// As in the rest of the chat, a command the AI wrote is not saved: it can hold something typed or secret.
    static func onDisk(_ what: String) -> String {
        for (start, hidden) in [("Run “", "Run a command?"), ("Type “", "Type a command?"), ("Type this into", "Type a command?"),
                                ("Paste this into", "Paste into an app that can run it?")] where what.hasPrefix(start) { return hidden }
        return what
    }

    private enum CodingKeys: String, CodingKey { case what, why, step, overheard, forbidden, started }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        // A saved task's own question is the user's, and it has to be recognised again.
        try values.encode(step == nil ? Self.onDisk(what) : what, forKey: .what)
        try values.encode(why, forKey: .why)
        try values.encodeIfPresent(step, forKey: .step)
        try values.encodeIfPresent(overheard, forKey: .overheard)
        try values.encodeIfPresent(forbidden, forKey: .forbidden)
        try values.encode(started, forKey: .started)
    }

    static func noAnswer(in seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        return "No answer in \(minutes) minute\(minutes == 1 ? "" : "s")."
    }
    static let locked = "Your Mac was locked or asleep."
    static let notAsked = "Glide did not ask, because the last \(Unattended.mostUnanswered) questions got no answer."
}

/// How a task ended while nobody was looking.
enum AwayEnding: String, Codable {
    /// `continued`: it goes on by itself in a later turn, and only its skipped steps are worth telling.
    case finished, needsYou, failed, continued

    init(reply: String) {
        self = reply.endsInQuestion ? .needsYou : ModelTier.gaveUp(reply) ? .failed : .finished
    }
}

/// What the "While you were away" card says.
struct AwaySummary: Equatable {
    struct Line: Equatable {
        let ending: AwayEnding
        let title: String
        let detail: String
    }

    struct Step: Equatable {
        let turn: ChatLog.Turn.ID
        let index: Int
        let item: SkippedStep
    }

    static let most = 5
    let lines: [Line]
    let skipped: [Step]

    /// `turns`: the ones the user has not seen the end of. Nil when there is nothing to say.
    init?(_ turns: [ChatLog.Turn]) {
        lines = turns.compactMap(Self.line)
        skipped = turns.flatMap { turn in
            (turn.skipped ?? []).enumerated().filter { !$0.element.started }.map { Step(turn: turn.id, index: $0.offset, item: $0.element) }
        }
        if lines.isEmpty, skipped.isEmpty { return nil }
    }

    private static func line(_ turn: ChatLog.Turn) -> Line? {
        guard let ending = turn.unseen, ending != .continued else { return nil }
        let detail: String
        switch turn.outcome {
        case .working: return nil
        case .failed(let why): detail = FriendlyError.inChat(why)
        case .replied(let text):
            guard !["", "Stopped.", "Continued below"].contains(text) else { return nil }
            detail = text
        }
        return Line(ending: ending, title: oneLine(turn.doing?.what ?? turn.request), detail: oneLine(detail))
    }

    private static func oneLine(_ text: String) -> String {
        String(text.prefix(400)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "2 finished, 1 needs your answer, 1 skipped"
    var counts: String {
        func count(_ ending: AwayEnding) -> Int { lines.filter { $0.ending == ending }.count }
        let asks = count(.needsYou)
        return [(count(.finished), "finished"), (count(.failed), "didn't finish"), (asks, asks == 1 ? "needs your answer" : "need your answer"),
                (skipped.count, "skipped")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    /// Whether the end of a task was probably missed. `untouched`: how long nobody has used the Mac. `skipped`: a question
    /// of it got no answer.
    static func isDue(untouched: TimeInterval, locked: Bool, skipped: Bool) -> Bool {
        locked || skipped || untouched >= 300
    }
}
