import Foundation

/// A job of many steps, held by Glide rather than by the model's memory, so a fresh, shortened or different-model
/// session still knows the goal, what is done and what is next. The model may only mark steps; it never removes them.
struct TaskPlan: Codable, Equatable {
    /// `skipped`: given up on while nobody was there to ask, and reported at the end.
    enum State: String, Codable { case todo, done, blocked, skipped }

    struct Step: Codable, Equatable {
        var text: String
        var state = State.todo
        /// What the model saw when it marked the step done, or why it is blocked or skipped.
        var note: String?
        /// Times Glide carried the task on by itself while this was the current step.
        var continues = 0
        /// Something may have been sent, posted, paid or deleted for it before it was carried on.
        var risked: Bool?
    }

    static let maxSteps = 40
    static let continuesPerStep = 3
    /// Not for a plan that goes on without the user: each of its steps has its own limit.
    static let wallClock: TimeInterval = 3600
    /// How long what the plan's request forbade holds for a request that only shares a word with it.
    static let banLasts: TimeInterval = 6 * 3600

    var goal: String
    var steps: [Step]
    /// When the user last spoke to this plan. Glide carries it on by itself only for so long after that.
    var since: Date
    /// Made from speech Glide only overheard, so resuming it keeps that request's checks.
    var overheard: Bool?
    /// What its request said not to do, since `resumeRequest` no longer has those words.
    var forbidden: [Risk]?
    /// The user was asked once whether to resume it, and has not spoken to it since.
    var offered: Bool?

    var resumeRequest: String {
        (overheard == true ? "(heard hands-free) " : "")
            + "Resume the unfinished plan. Check the screen first and skip any step that already took effect. Carry on."
    }

    var current: Int? { steps.firstIndex { $0.state != .done && $0.state != .skipped } }
    var doneCount: Int { steps.filter { $0.state == .done }.count }
    var label: String? { place.map { "Step \($0)" } }
    /// "3 of 8", for the bar, where room is short.
    var place: String? { current.map { "\($0 + 1) of \(steps.count)" } }

    /// Sent with every message while the plan is open; kept short because it rides on every turn.
    func block(paused: Bool) -> String? {
        guard let i = current else { return nil }
        var parts = ["[Plan held by Glide. Goal: \(Self.clip(goal, 160)). \(doneCount) of \(steps.count) done.",
                     "Now step \(i + 1): \(Self.clip(steps[i].text, 120))."]
        if steps[i].state == .blocked, let why = steps[i].note { parts.append("It was blocked: \(Self.clip(why, 120)).") }
        if i + 1 < steps.count { parts.append("Next: \(Self.clip(steps[i + 1].text, 120)).") }
        parts.append(paused ? "Paused. Work on it only if this message asks to go on with it; otherwise do just what the message says and leave the plan alone.]"
                            : "Mark steps with step_done or step_blocked.]")
        return parts.joined(separator: " ")
    }

    /// What Glide sends when a turn ends with steps left and no question. `unattended`: nobody may be there to answer.
    func continueMessage(request: String, unattended: Bool = false) -> String {
        let asked = "The user asked: \(Self.clip(spokenText(request, limit: 600), 300))\n"
        guard let i = current else {
            return "[From Glide, not the user] No step of the plan is left. \(asked)Do nothing more. Write the report: what is done, "
                + "and each of these that was skipped and why.\n\(skippedList)"
        }
        var parts = ["[From Glide, not the user] The plan is not finished. \(asked)Carry on with step \(i + 1): \(Self.clip(steps[i].text, 120)). "
            + "Check the screen first and never repeat a step that already took effect; if this step is already done, call step_done."]
        if steps[i].risked == true {
            parts.append(Self.riskNote + " If you cannot tell, call step_blocked.")
        }
        if unattended {
            parts.append("Nobody may be there to answer, so do not ask: choose what fits best. If the last way did not work, try another. If the step cannot be done, call step_blocked with why; Glide skips it and goes on.")
        }
        return parts.joined(separator: " ")
    }

    static let riskNote = "Something may already have been sent, posted, paid or deleted for this. Look for proof of it first, and never do that part again."

    private var skippedList: String {
        steps.enumerated().filter { $0.element.state == .skipped }
            .map { step in
                "Step \(step.offset + 1), \(Self.clip(step.element.text, 120)): \(Self.clip(step.element.note ?? "", 120))"
                    + (step.element.risked == true ? " Something may already have been sent, paid or deleted for it." : "")
            }.joined(separator: "\n")
    }

    /// What the user reads when the AI ends the job without a word although steps were skipped.
    var ownReport: String? {
        current == nil && steps.contains { $0.state == .skipped } ? "Not everything was done.\n\(skippedList)" : nil
    }

    static func clip(_ s: String, _ limit: Int) -> String {
        let line = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}

/// What a message means for a plan that is still open. In doubt the plan waits: one that waits goes on at a word, and one
/// that goes on by mistake acts on the user's Mac.
enum PlanWords {
    private static let when = #"(later|tomorrow|tonight|another (time|day)|some other (time|day)|next (time|week|month))"#

    /// "I will try tomorrow", "not now", "leave it", "stop". A day inside an order ("book it for tomorrow") is not one.
    /// `running`: said to a plan at work, where "the second one is sold out, leave it" corrects a step. Only words that are
    /// about nothing else end it then.
    static func putOff(_ text: String, running: Bool) -> Bool {
        let words = spokenText(text, limit: 300)
        if RequestStart.saysStop(text) { return true }
        if matches(words, startsGoingOn) { return false }
        let start = #"^\W*((ok|okay|no|nah|yes|actually|please)\W+)*"#
        if running {
            return [
                start + #"(i|i'll|i’ll|we|we'll|we’ll|let's|let’s|let me|you can)\s+(\w+\s+){0,3}(try|do|continue|finish|resume|check|look|see|come back|get back|go on|start|handle|carry on|work on)"#
                    + #"(\s+(it|this|that|them|the|rest|plan|task|again|at|on|more))*\s+"# + when + #"\W*$"#,
                start + #"(leave|drop|forget|cancel|pause|stop)\s+(it|this|that|here|everything|(the|this|that|your) (old )?plan)(\s+(for\s+)?(now|today))?\W*$"#,
                start + #"("# + when + #"|not now|(that's all|that’s all|enough) for (now|today))\W*$"#,
            ].contains { matches(words, $0) }
        }
        return [
            start + #"(forget|cancel|drop)\s+(it|this|that)\s*[,.;!]"#,
            #"\b(i|i'll|i’ll|we|we'll|we’ll|let's|let’s|let me|you can)\s+(\w+\s+){0,3}(try|do|continue|finish|resume|check|look|see|come back|get back|go on|start|handle|carry on|work on)\b[^.!?\n]{0,40}\b"# + when + #"\b"#,
            #"^\W*((ok|okay|no|nah|yes|maybe|do|try|continue|finish|it|this|that|the|rest|again|for|until|till|please|let's|let’s)\W+)*("# + when + #"|not now)\W*$"#,
            #"\b(leave|drop|forget|cancel|pause|stop)\s+(it|this|that|here|everything|(the|this|that|your) (old )?plan)(\s+(for\s+)?(now|today))?\W*$"#,
            #"\b(enough|that's all|that’s all) for (now|today)\b|\b(kal|baad m(e|ein|ain))\s+(kar|dekh)\w*"#,
        ].contains { matches(words, $0) }
    }

    /// "Save this as a task", "make a saved task from it".
    static func savesATask(_ text: String) -> Bool {
        matches(spokenText(text, limit: 300), #"\bsave\b[^.!?\n]{0,60}\b(tasks?|routines?|workflows?)\b|\bsaved (tasks?|routines?|workflows?)\b"#)
    }

    /// `answering`: the plan has just asked something, and an answer need not repeat any word of it.
    static func changesSubject(_ text: String, from plan: TaskPlan, answering: Bool) -> Bool {
        var words = Routines.words(of: text)
        guard !shares(text, with: plan) else { return false }
        while let first = words.first, lead.contains(first) { words.removeFirst() }
        if answering {
            // "Change it to 5 star", "show me the cheaper ones first" are answers too.
            guard let first = words.first, orders.contains(first), !answers.contains(first) else { return false }
            return words.count > 4 && Set(words).isDisjoint(with: ["it", "one", "ones", "them", "instead"])
        }
        if let first = words.first, orders.contains(first) { return true }
        return !goesOn(text) && words.count > 4
    }

    /// "Go ahead", "continue, but skip the photos", "do the rest". One such word inside another request ("check the rest of my
    /// inbox") is not that. `answering`: a "yes, the blue one" goes on as well.
    static func goesOn(_ text: String, answering: Bool = false) -> Bool {
        let words = Routines.words(of: text).joined(separator: " ")
        return matches(spokenText(text, limit: 300), startsGoingOn) || answering && matches(words, #"^(yes|yeah|yep|haan)\b"#)
            || matches(words, #"^(?=.*\b(yes|yeah|yep|ok|okay|sure|haan|chalo|continue|carry on|keep going|proceed|go on|go ahead|resume|retry|again|rest|finish)\b)"#
                + #"((yes|yeah|yep|ok|okay|sure|haan|chalo|ji|continue|carry on|keep going|proceed|go on|go ahead|resume|retry|try|again|do|finish|it|this|that|the|rest|of|with|plan|task|all|done|and|then|now|please|just)( |$))+$"#)
    }

    private static let startsGoingOn = #"^\W*((ok|okay|yes|yeah|yep|sure|please)\W+)*(continue|go on|go ahead|carry on|keep going|proceed|resume)( please| (with )?(the|this|that|your) (\w+ )?(plan|task))?\s*([,.;:!]|$|\b(but|from|where)\b)"#

    static func shares(_ text: String, with plan: TaskPlan) -> Bool {
        let said = Set(Routines.words(of: text)).filter { $0.count > 3 && !common.contains($0) }
        return said.contains("plan") || !said.isDisjoint(with: ([plan.goal] + plan.steps.map(\.text)).flatMap(Routines.words))
    }

    /// Whether these words settle what the plan asked. Asking back, or needing a moment, leaves it waiting, and so does what
    /// an open microphone picked up.
    static func settles(_ text: String) -> Bool {
        let words = Routines.words(of: text)
        guard !text.hasPrefix(ContinueLater.heardMark), !text.endsInQuestion, let first = words.first, !questions.contains(first) else { return false }
        return Set(words).isDisjoint(with: ["wait", "hold", "cancel", "later", "busy", "thanks", "ruko"])
    }

    /// Whether `text` is certainly the answer to `question` and no request of its own. In doubt it is not: an answer goes on
    /// with what the request before it allowed.
    static func answers(_ text: String, to question: String) -> Bool {
        guard !text.hasPrefix(ContinueLater.heardMark), !text.contains(where: { $0.isNewline || "\"“”«»`>?？؟".contains($0) }) else { return false }
        var words = Routines.words(of: text)
        guard Set(words).isDisjoint(with: ["except", "only", "just", "without", "instead", "until", "unless", "wait", "hold", "stop", "cancel", "leave", "skip",
                                               "neither", "none", "wrong"]),
              !Planner.refuses(text) else { return false }
        if spokenText(text).hasPrefix(AnswerChoices.reply("")) { return true }
        guard (1...6).contains(words.count) else { return false }
        while let first = words.first, agreeing.contains(first) { words.removeFirst() }
        guard Set(words).isDisjoint(with: orders) else { return false }
        while let first = words.first, ["the", "my", "use"].contains(first) { words.removeFirst() }
        guard let first = words.first, let last = words.last else { return Routines.words(of: text).contains(where: agreeing.contains) }
        return ["to", "from", "at", "both", "second", "third"].contains(first) || first.allSatisfy(\.isNumber) || ["one", "ones"].contains(last)
            || !topics(of: first).isDisjoint(with: topics(of: question))
    }

    /// Whether `text` takes up `earlier` again, gives it up or names something in it.
    static func concerns(_ text: String, _ earlier: String) -> Bool {
        let said = Routines.words(of: text)
        // A bare "ok" says nothing about it.
        return goesOn(text) && !agreeing.isSuperset(of: said) || putOff(text, running: false) || said == Routines.words(of: earlier)
            || matches(said.joined(separator: " "), #"^((i|i ve|have|already|now|please) )*(do|did|done|finish|finished) (it|that|this)\b"#)
            || !topics(of: text).isDisjoint(with: topics(of: earlier))
    }

    /// Whether `text` goes on from `earlier`, so that what that one forbade holds for it too.
    static func followsUp(_ text: String, after earlier: String) -> Bool {
        let words = Routines.words(of: text)
        return concerns(text, earlier) || !Set(words).isDisjoint(with: pointing) || words.count <= 4 && !startsAnew(text)
    }

    /// "Open Spotify", but not "make it shorter" or "add a greeting".
    static func startsAnew(_ text: String) -> Bool {
        var words = Routines.words(of: text)
        while let first = words.first, lead.contains(first) { words.removeFirst() }
        guard let first = words.first else { return false }
        return orders.contains(first) && !["make", "change", "edit", "add", "remove", "write", "translate"].contains(first)
    }

    private static func topics(of text: String) -> Set<String> {
        Set(Routines.words(of: text).filter { $0.count > 2 && !common.contains($0) && !orders.contains($0) && !short.contains($0) }
            .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 })
    }

    private static let agreeing: Set<String> = ["yes", "yeah", "yep", "ok", "okay", "sure", "haan"]
    private static let questions: Set<String> = ["what", "why", "who", "when", "where", "how", "which"]
    private static let pointing: Set<String> = [
        "it", "this", "that", "them", "these", "those", "one", "ones", "same", "again", "also", "instead", "too", "more", "draft", "version",
    ]
    private static let short: Set<String> = [
        "the", "and", "for", "you", "can", "are", "was", "all", "any", "not", "now", "its", "out", "our", "one", "get", "put", "did", "has", "had",
        "her", "his", "him", "she", "let", "may", "new", "too", "two", "use", "yes", "off", "don", "please", "which", "should", "could", "would",
        "first", "glide",
    ]
    private static let lead: Set<String> = ["ok", "okay", "yes", "yeah", "yep", "no", "now", "and", "then", "so", "also", "hey", "hi", "first"]
    private static let orders: Set<String> = [
        "open", "close", "show", "find", "search", "make", "create", "write", "read", "send", "play", "remove", "delete", "rename", "change",
        "edit", "add", "move", "copy", "book", "buy", "download", "turn", "set", "tell", "explain", "summarise", "summarize", "translate",
        "what", "why", "who", "when", "where", "how",
    ]
    /// Of those, the ones that also change or choose something the plan asked about.
    private static let answers: Set<String> = ["show", "make", "send", "remove", "change", "edit", "add", "move", "book", "buy", "set", "write"]
    private static let common: Set<String> = [
        "this", "that", "with", "from", "then", "them", "they", "have", "will", "what", "when", "where", "your", "into", "about", "make", "open",
        "step", "every", "each", "just", "also", "some", "want", "need", "like", "there", "here", "after", "before", "task",
    ]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// What Glide does when a turn ends.
enum PlanTurn: Equatable {
    /// Nothing to carry on: the reply ends the task as usual.
    case finish
    /// Glide sends the continue itself.
    case carryOn
    /// Glide stops and asks the user this.
    case ask(String)
}

/// The open plan, shared by the tools that change it, the agent that sends it and the chat that shows it.
/// Thread safe; saved to disk after every change so it survives a restart.
final class Planner {
    private let lock = NSLock()
    private let file: URL?
    private let now: () -> Date
    private var plan: TaskPlan?
    /// Glide may carry the plan on by itself. Off after a restart, a stop or a question, until the user or a
    /// finished step says to go on.
    private var running = false
    /// The user has spoken since the last stop, so a step they saw done may let Glide carry on again. A step_done
    /// still in flight when Stop lands must not.
    private var mayResume = false
    /// The user has said anything at all since the last stop, so another job may take the stopped plan's place.
    private var spoken = false
    /// The last turn of the plan ended with a question, so the next words are probably the answer.
    private var asked = false
    /// A step was marked done in the turn now running.
    private var progressed = false
    /// The safety gate let a send, post, payment or delete through in the turn now running.
    private var risked = false
    /// A command that may do more than read ran for the current step, which leaves nothing to see on screen.
    private var ranUnseen = false
    /// Either of those at any time in the task now running, also when a step settled it since.
    private var actedInTask = false
    /// The plan of the task now running has no step left; only its report may be missing.
    private var planOver = false
    /// The last commands `run_command` ran in the turn now running.
    private var commands: [String] = []
    /// Called after every change, on whatever thread made it.
    var onChange: ((TaskPlan?) -> Void)?
    /// Whether the task now running goes on without asking the user. Set once by `Tools`, before any turn.
    var isUnattended: () -> Bool = { false }
    /// Whether Glide keeps its hands off the Mac for now. Set with `isUnattended`.
    var isHeld: () -> Bool = { false }

    static var defaultFile: URL { Journal.home.appendingPathComponent("tasks").appendingPathComponent("plan.json") }

    /// `file` nil keeps the plan in memory only, for tests.
    init(file: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
        guard let file, let data = try? Data(contentsOf: file) else { return }
        do {
            plan = try JSONDecoder().decode(TaskPlan.self, from: data)
            // Left by an older version, and gone from the file at the next change.
            if let goal = plan?.goal { plan?.goal = Redact.clean(goal) }
        } catch {
            VoiceLog.add("Plan: could not read the saved plan: \(error.localizedDescription)")
        }
    }

    var snapshot: TaskPlan? { lock.withLock { plan } }
    var isOpen: Bool { lock.withLock { plan?.current != nil } }
    var isRunning: Bool { lock.withLock { running && plan?.current != nil } }
    var progressedThisTurn: Bool { lock.withLock { progressed } }
    var block: String? { lock.withLock { plan?.block(paused: !running) } }

    func set(goal: String, steps raw: [String], overheard: Bool = false, forbidden: [Risk] = []) throws -> String {
        // The goal is saved to a file. The request itself still holds the key for the task now running.
        let goal = TaskPlan.clip(Redact.clean(goal), 300)
        let steps = raw.map { TaskPlan.clip($0, 200) }.filter { !$0.isEmpty }
        guard !goal.isEmpty else { throw GlideError("'goal' must be a short sentence") }
        let reply: String = try change { plan in
            // Adding another job to a stopped plan would restart the stopped one, so a wholly different job the user has
            // asked for since replaces it. Otherwise an open plan only grows: steps are never dropped. New chat clears it.
            let replaced = plan.flatMap { open -> String? in
                open.current != nil && !running && spoken && steps.count >= 2 && open.goal != goal
                    && !open.steps.contains { steps.contains($0.text) } ? open.goal : nil
            }
            if replaced == nil, let open = plan, open.current != nil {
                let added = steps.filter { s in !open.steps.contains { $0.text == s } }
                guard open.steps.count + added.count <= TaskPlan.maxSteps else {
                    throw GlideError("a plan has at most \(TaskPlan.maxSteps) steps; merge steps instead")
                }
                plan?.steps += added.map { TaskPlan.Step(text: $0) }
                if overheard { plan?.overheard = true }
                let new = forbidden.filter { open.forbidden?.contains($0) != true }
                if !new.isEmpty { plan?.forbidden = (open.forbidden ?? []) + new }
                return added.isEmpty ? "No new steps; the plan is unchanged. Steps are never removed." : "Added \(added.count) step(s). Steps are never removed."
            }
            guard steps.count >= 2 else { throw GlideError("a plan needs at least 2 steps; do a one-step job without one") }
            guard steps.count <= TaskPlan.maxSteps else { throw GlideError("a plan has at most \(TaskPlan.maxSteps) steps; merge steps instead") }
            plan = TaskPlan(goal: goal, steps: steps.map { TaskPlan.Step(text: $0) }, since: now(), overheard: overheard ? true : nil,
                            forbidden: forbidden.isEmpty ? nil : forbidden)
            running = true
            mayResume = true
            return (replaced.map { "This replaces the stopped plan “\(TaskPlan.clip($0, 160))”. " } ?? "")
                + "Plan saved: \(steps.count) steps. The user sees it as a checklist."
        }
        return reply
    }

    func done(evidence: String) throws -> String {
        try change { plan in
            guard let i = plan?.current else { throw GlideError("there is no open plan step") }
            plan?.steps[i].state = .done
            plan?.steps[i].note = TaskPlan.clip(evidence, 200)
            progressed = true
            // A send for this step is settled now; one for the next step counts again.
            risked = false
            ranUnseen = false
            if mayResume { running = true }
            guard let next = plan?.current, let step = plan?.steps[next] else { return "Done. That was the last step.\(Self.report(plan))" }
            return "Done. Now step \(next + 1): \(step.text)"
        }
    }

    func blocked(why: String) throws -> String {
        let goesOn = isUnattended()
        return try change { plan in
            guard let i = plan?.current else { throw GlideError("there is no open plan step") }
            if goesOn, risked { plan?.steps[i].risked = true }
            plan?.steps[i].state = goesOn ? .skipped : .blocked
            plan?.steps[i].note = TaskPlan.clip(why, 200)
            guard goesOn else { return "Noted. End your turn with one short question to the user." }
            progressed = true
            // Whatever it did is settled; the next step's own sends count again.
            risked = false
            ranUnseen = false
            guard let next = plan?.current, let step = plan?.steps[next] else { return "Skipped. That was the last step.\(Self.report(plan))" }
            return "Skipped; say so at the end. Now step \(next + 1): \(step.text)"
        }
    }

    private static func report(_ plan: TaskPlan?) -> String {
        plan?.steps.contains { $0.state == .skipped } == true ? " End with what is done, and each step that was skipped and why." : ""
    }

    /// A new turn begins: the request that starts a task, or Glide's own continue of the same one.
    func turnStarted(sameTask: Bool = false) {
        lock.withLock {
            progressed = false
            risked = false
            commands = []
            guard !sameTask else { return }
            ranUnseen = false
            actedInTask = false
            planOver = false
        }
    }

    /// The user wrote or spoke to Glide. Their words restart the hour and the step's continues, and "go on"
    /// lets Glide carry the plan on again.
    func userSpoke(_ message: String) {
        // A note of Glide's own that goes along says "not" and "never", which would read as a no.
        let text = message.range(of: Self.glideNote).map { String(message[..<$0.lowerBound]) } ?? message
        change { plan in
            guard let open = plan, let i = open.current else { return }
            spoken = true
            let answering = asked
            let leaves = PlanWords.putOff(text, running: running) || PlanWords.savesATask(text) && !PlanWords.shares(text, with: open)
                || !running && PlanWords.changesSubject(text, from: open, answering: answering)
            asked = false
            guard !leaves else {
                running = false
                mayResume = false
                return
            }
            plan?.since = now()
            plan?.offered = nil
            plan?.steps[i].continues = 0
            if plan?.steps[i].state == .blocked { plan?.steps[i].state = .todo }
            mayResume = true
            // In a long message "ok" or "keep" is only a word of it.
            let isShort = Routines.words(of: text).count <= 8
            let goesOn = PlanWords.goesOn(text, answering: answering) && (isShort || PlanWords.shares(text, with: open))
            if goesOn || answering && PlanWords.settles(text), !Self.refuses(text) { running = true }
        }
    }

    private static let glideNote = "\n\n[From Glide, not the user]"

    /// Whether the open plan is what these words are about, so that what its request forbade holds for them too.
    func isAbout(_ text: String) -> Bool {
        let (plan, answering) = lock.withLock { (self.plan, self.asked) }
        guard let open = plan, open.current != nil else { return false }
        if answering, !PlanWords.changesSubject(text, from: open, answering: true) { return true }
        // Any such word counts here: keeping a "don't send" once too often only asks once more.
        return ModelTier.continues(text) || PlanWords.goesOn(text) || PlanWords.shares(text, with: open)
    }

    /// What the open plan's request forbade, for words that are about it. `goesOn`: they take the plan up again ("go ahead",
    /// an answer), and only then may lift it. A request that shares one word with the plan may not, and
    /// after `TaskPlan.banLasts` is no longer held to it either.
    func held(for text: String) -> (risks: [Risk], goesOn: Bool) {
        guard isAbout(text) else { return ([], false) }
        let (plan, answering) = lock.withLock { (self.plan, self.asked) }
        guard let open = plan else { return ([], false) }
        let goesOn = answering && !PlanWords.changesSubject(text, from: open, answering: true) || PlanWords.goesOn(text)
        if !goesOn, now().timeIntervalSince(open.since) >= TaskPlan.banLasts { return ([], false) }
        return (open.forbidden ?? [], goesOn)
    }

    /// The user's words about the plan changed what it may do. Without `lifting` they only add to what it may not.
    func forbid(_ forbidden: [Risk], lifting: Bool = true) {
        change { plan in
            let all = lifting ? forbidden : (plan?.forbidden ?? []).filter { !forbidden.contains($0) } + forbidden
            plan?.forbidden = all.isEmpty ? nil : all
        }
    }

    /// The unfinished plan to ask about after a launch, or nil when that was done before.
    func takeOffer() -> TaskPlan? {
        change { plan in
            guard plan?.current != nil, plan?.offered != true else { return nil }
            plan?.offered = true
            return plan
        }
    }

    /// "Don't continue", "no, stop": a no wins over a continue word, so Glide waits rather than carries on.
    private static let noWords: Set<String> = ["no", "not", "don", "dont", "never", "stop", "nahi", "mat", "nah", "nope"]
    static func refuses(_ text: String) -> Bool { Routines.words(of: text).contains(where: noWords.contains) }

    func riskTaken() {
        lock.withLock {
            risked = true
            actedInTask = true
        }
    }
    var riskTakenThisTurn: Bool { lock.withLock { risked } }
    /// Whether Glide may give the running task to a session that doesn't know what was done, without a click: never after
    /// a send or a payment. A command leaves nothing to see on screen, so in Unrestricted nobody could tell that it would run twice.
    var maySendAgain: Bool {
        let unattended = isUnattended()
        return lock.withLock { !risked && !(unattended && ranUnseen) }
    }
    func ownShellRan() {
        lock.withLock {
            ranUnseen = true
            actedInTask = true
        }
    }

    /// What it means to give the task that just broke off to the AI again, hours later.
    enum Again { case safe, mayRepeat, nothingLeft }
    var again: Again {
        lock.withLock {
            if planOver { return .nothingLeft }
            // One that is not running belongs to an earlier task.
            guard running, let i = plan?.current else { return actedInTask ? .mayRepeat : .safe }
            return risked || ranUnseen || plan?.steps[i].risked == true ? .mayRepeat : .safe
        }
    }
    func ran(_ command: String) {
        if !CommandFloor.onlyReads(command) { ownShellRan() }
        lock.withLock { commands = (commands + [TaskPlan.clip(command, 200)]).suffix(20) }
    }

    /// What a request that Glide sends again by itself must not do twice; empty when nothing is known of. A command
    /// leaves nothing to see on screen, so the ones that ran are named.
    var alreadyDone: String {
        lock.withLock {
            var parts: [String] = []
            if risked || plan?.current.map({ plan?.steps[$0].risked == true }) == true {
                parts.append("\(TaskPlan.riskNote) If you cannot tell, skip it and say so at the end.")
            }
            if !commands.isEmpty {
                parts.append("These commands already ran. Do not repeat one that changed, sent or started something:\n\(commands.joined(separator: "\n"))")
            }
            return parts.joined(separator: "\n")
        }
    }

    /// Stop, Esc, a failure or a new chat: Glide never carries the plan on by itself after these.
    func pause() {
        lock.withLock {
            running = false
            mayResume = false
            spoken = false
            asked = false
        }
    }

    func discard() {
        change { plan in
            plan = nil
            running = false
            mayResume = false
        }
    }

    /// A plan whose steps are all done is closed once the task ends.
    func closeIfFinished() {
        change { plan in
            guard plan != nil, plan?.current == nil else { return }
            plan = nil
            running = false
        }
    }

    /// Decides what follows a turn that ended with `reply`. `screenUnchanged` is true when the turn did nothing
    /// for the current step and the screen looks as it did when the previous such turn ended on the same step.
    func afterTurn(reply: String, screenUnchanged: Bool) -> PlanTurn {
        let unattended = isUnattended()
        return change { plan in
            guard let open = plan else { return .finish }
            guard let i = open.current else {
                plan = nil
                running = false
                return .finish
            }
            guard running else { return .finish }
            let n = i + 1
            func ask(_ question: String) -> PlanTurn {
                running = false
                asked = true
                return .ask(question)
            }
            if unattended {
                if risked { plan?.steps[i].risked = true }
                guard open.steps[i].continues < TaskPlan.continuesPerStep else {
                    // The next turn takes the step after it, or writes the report when this was the last one.
                    plan?.steps[i].state = .skipped
                    plan?.steps[i].note = "Not finished after \(TaskPlan.continuesPerStep) more tries."
                    return .carryOn
                }
                plan?.steps[i].continues += 1
                return .carryOn
            }
            if reply.endsInQuestion {
                running = false
                asked = true
                return .finish
            }
            if open.steps[i].state == .blocked {
                return ask("Step \(n) needs you: \(open.steps[i].note ?? "I could not do it by myself"). How should I go on?")
            }
            if risked {
                return ask("Step \(n) may already have sent, posted, paid or deleted something, so I won't repeat it by myself. Please check it. Should I carry on?")
            }
            if !progressed, screenUnchanged {
                return ask("Step \(n) did not work twice and the screen did not change. How should I go on?")
            }
            if now().timeIntervalSince(open.since) >= TaskPlan.wallClock {
                return ask("This has run for an hour, so I paused at step \(n) of \(open.steps.count). Should I carry on?")
            }
            if open.steps[i].continues >= TaskPlan.continuesPerStep {
                return ask("I tried step \(n) \(TaskPlan.continuesPerStep) times without finishing it. How should I go on?")
            }
            plan?.steps[i].continues += 1
            return .carryOn
        }
    }

    /// Runs `body` under the lock, saves when the plan changed and reports the change.
    @discardableResult
    private func change<T>(_ body: (inout TaskPlan?) throws -> T) rethrows -> T {
        lock.lock()
        let before = plan
        var after = plan
        let result: T
        do {
            result = try body(&after)
        } catch {
            lock.unlock()
            throw error
        }
        plan = after
        if let after { planOver = after.current == nil }
        // Saved under the lock, so two quick changes reach the disk in the order they happened.
        if after != before { save(after) }
        lock.unlock()
        guard after != before else { return result }
        onChange?(after)
        return result
    }

    private func save(_ plan: TaskPlan?) {
        guard let file else { return }
        let fm = FileManager.default
        do {
            guard let plan else {
                if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
                return
            }
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(plan).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            VoiceLog.add("Plan: could not save: \(error.localizedDescription)")
        }
    }
}
