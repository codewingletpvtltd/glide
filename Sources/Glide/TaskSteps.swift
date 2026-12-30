import CryptoKit
import Foundation

/// One thing a saved task does.
struct TaskStep: Codable, Hashable {
    enum Kind: String, Codable { case open, command, ask }
    var kind: Kind
    /// What to open, the command line, or what to ask Glide.
    var text: String
    /// Where a command runs; the home folder when empty.
    var folder = ""
    /// A command such as a server that keeps running, so the task does not wait for it.
    var keepRunning = false
    /// The user wants a yes before this step, every time.
    var asksFirst = false
    /// Seconds a command may take; the default when zero.
    var timeout = 0
    var signature = ""

    /// Short enough for the dangerous-command scan to read all of it.
    static let commandLimit = 50_000
    static let longestTimeout = 999_999

    /// The whole step in words, as the user must see it before allowing it.
    var described: String {
        var options = [String]()
        if !folder.isEmpty { options.append("in \(folder)") }
        if keepRunning { options.append("keeps running") }
        if asksFirst { options.append("asks first") }
        if timeout > 0 { options.append("stops after \(timeout) seconds") }
        return "\(kind.title)\(options.isEmpty ? "" : " (\(options.joined(separator: ", ")))"): \(text)"
    }
}

extension SavedTask {
    /// A question about the whole task, each step on a line of its own with anything unreadable made visible.
    func card(_ question: String, note: String? = nil) -> String {
        // The count is said up front, so a long line that wraps to look like one more step stands out.
        let count = steps.count == 1 ? "1 step:" : "\(steps.count) steps:"
        return ([question, note, count].compactMap { $0 } + steps.enumerated().map { "\($0.offset + 1). \($0.element.described)" }).map(Self.readable).joined(separator: "\n")
    }

    /// The question before this takes the place of `old`: every step, which of them are new, and what goes.
    /// `trusted`: the user has seen `old` as it is now, so what stayed the same needs no second look.
    func card(changing old: SavedTask, trusted: Bool) -> String {
        let question = "Change your saved task “\(old.name)”\(name == old.name ? "" : " and call it “\(name)”")? Nothing runs now."
        let before = old.unsigned.steps, difference = steps.difference(from: before)
        let new = difference.insertions.map { change -> String in
            guard case let .insert(offset, _, _) = change else { return "" }
            return "\(offset + 1)"
        }
        let gone = difference.removals.map { change -> String in
            guard case let .remove(offset, step, _) = change else { return "" }
            return Self.readable("Taken out, step \(offset + 1) before: \(step.described)")
        }
        let note = if !trusted {
            "“\(old.name)” \(old.whyUntrusted). Check every step."
        } else if !new.isEmpty {
            "New or changed: step \(new.joined(separator: ", "))."
        } else {
            gone.isEmpty ? "The steps stay the same." : "No step is new or changed."
        }
        return ([card(question, note: note)] + gone).joined(separator: "\n")
    }

    /// Past this a card is too slow to draw and too long to read.
    static let cardLimit = 20_000

    static func shortened(_ card: String) -> String {
        card.count <= cardLimit ? card : card.prefix(cardLimit) + "…\n(Too long to show here. Settings has all of it.)"
    }

    /// Text for a card. A script's later lines are indented so none can pass for a step of its own, and a long
    /// run of spaces is named so it cannot push the rest of a line out of sight.
    static func readable(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            ConfirmText.clean(line.replacingOccurrences(of: "\t", with: "    ")
                // Wide and blank-looking characters pad a line as well as ordinary spaces do.
                .replacingOccurrences(of: "(?<=\\S)[\\p{Zs}\u{2800}\u{3164}\u{FFA0}]{8,}", with: " ‹many spaces› ", options: .regularExpression))
        }.joined(separator: "\n      ")
    }

    static func tidied(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A task as the model drafts it. It is only a proposal: nothing is saved or run without the user's yes.
    static func proposed(_ args: [String: Any]) throws -> SavedTask {
        guard let name = args["name"] as? String, let listed = args["steps"] as? [[String: Any]] else {
            throw GlideError("save_task needs a name and a list of steps")
        }
        let steps = try listed.map { item in
            guard let kind = (item["kind"] as? String).flatMap(TaskStep.Kind.init(rawValue:)), let text = item["text"] as? String else {
                throw GlideError("Each step needs a kind (command, open or ask) and a text")
            }
            var step = TaskStep(kind: kind, text: tidied(text))
            step.asksFirst = item["ask_first"] as? Bool ?? false
            if kind == .command {
                step.folder = item["folder"] as? String ?? ""
                step.keepRunning = item["keeps_running"] as? Bool ?? false
                step.timeout = min(max(0, item["timeout"] as? Int ?? 0), TaskStep.longestTimeout)
            }
            return step
        }
        let task = SavedTask(name: name.trimmingCharacters(in: .whitespacesAndNewlines), steps: steps)
        if let problem = task.problem { throw GlideError(problem) }
        return task
    }

    static let hiddenSecret = "[secret hidden by Glide]"

    static func hidingSecrets(_ text: String) -> String {
        let clean = Redact.clean(text)
        // A mark of its own: a script can hold "[key]" itself.
        return clean == text ? text : clean.replacingOccurrences(of: "[key]", with: hiddenSecret)
    }

    /// A key or password is written out in a step. One that Glide hid, or that a script reads from somewhere, is not.
    var spellsOutSecret: Bool {
        steps.flatMap { [$0.text, $0.folder] }.contains { text in
            // `Redact` leaves its own mark as it is.
            let rest = text.replacingOccurrences(of: Self.hiddenSecret, with: "[key]")
                .replacingOccurrences(of: #"(?<=[=:"' ])(?:[$`<]|\[key\])[^"'\s]{0,300}"#, with: "[key]", options: .regularExpression)
            return Redact.clean(rest) != rest
        }
    }

    /// The task as `save_task` takes it, on one line, without its secrets.
    func forModel() throws -> String {
        let listed = steps.map { step -> [String: Any] in
            var item: [String: Any] = ["kind": step.kind.rawValue, "text": Self.hidingSecrets(step.text)]
            if !step.folder.isEmpty { item["folder"] = Self.hidingSecrets(step.folder) }
            if step.keepRunning { item["keeps_running"] = true }
            if step.asksFirst { item["ask_first"] = true }
            if step.timeout > 0 { item["timeout"] = step.timeout }
            return item
        }
        let data = try JSONSerialization.data(withJSONObject: ["name": name, "steps": listed] as [String: Any], options: [.sortedKeys, .withoutEscapingSlashes])
        // The fence around it rewrites these, and a copied command must stay exact.
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: ">>", with: ">\\u003e").replacingOccurrences(of: "<<", with: "<\\u003c")
    }

    /// Puts back what `forModel` hid in steps that were copied unchanged. `source` is looked in first, then `others`.
    func fillingInSecrets(from source: SavedTask?, others: [SavedTask]) throws -> SavedTask {
        guard steps.contains(where: { ($0.text + $0.folder).contains(Self.hiddenSecret) }) else { return self }
        // By kind too: a command's secret must not end up in words that are sent to the AI.
        struct Hidden: Hashable {
            let kind: TaskStep.Kind
            let isFolder: Bool
            let text: String
        }
        func originals(in tasks: [SavedTask]) -> [Hidden: Set<String>] {
            var found = [Hidden: Set<String>]()
            for step in tasks.flatMap(\.steps) {
                for (text, isFolder) in [(step.text, false), (step.folder, true)] {
                    found[Hidden(kind: step.kind, isFolder: isFolder, text: Self.tidied(Self.hidingSecrets(text))), default: []].insert(text)
                }
            }
            return found
        }
        let known = [originals(in: source.map { [$0] } ?? []), originals(in: others)]
        func filled(_ text: String, kind: TaskStep.Kind, isFolder: Bool) throws -> String {
            guard text.contains(Self.hiddenSecret) else { return text }
            for saved in known.compactMap({ $0[Hidden(kind: kind, isFolder: isFolder, text: text)] }) {
                if saved.count == 1, let only = saved.first { return only }
            }
            throw GlideError("Glide can't fill in the hidden secret in this step. Send the step exactly as saved_tasks gave it, or tell the user to choose Duplicate or Edit beside the task in Settings > Saved tasks and change that step there.")
        }
        var task = self
        for i in task.steps.indices {
            let kind = task.steps[i].kind
            task.steps[i].text = try filled(task.steps[i].text, kind: kind, isFolder: false)
            task.steps[i].folder = try filled(task.steps[i].folder, kind: kind, isFolder: true)
        }
        return task
    }
}

/// Signs saved steps. The file they live in can be written by the AI, so only a step signed with this key,
/// which lives in the Keychain, runs without being asked about again.
struct TaskKey {
    let key: SymmetricKey
    /// Made just now: nothing on this Mac has been signed yet.
    let isNew: Bool

    /// Nil on any Keychain failure, so that nothing is trusted. May wait on a system prompt: never call on the main thread.
    ///
    /// Goes through Apple's `security` tool: macOS ties an item Glide makes itself to that one ad-hoc signed build,
    /// and would ask for the Keychain password after every update.
    static func keychain(service: String = "Glide saved tasks key") -> TaskKey? {
        let item = "-s \"\(service)\" -a key"
        func read() -> (status: Int32, key: Data?)? {
            guard let found = security(["find-generic-password", "-s", service, "-a", "key", "-w"]) else { return nil }
            let data = Data(base64Encoded: found.output.trimmingCharacters(in: .whitespacesAndNewlines))
            return (found.status, data?.count == 32 ? data : nil)
        }
        guard let first = read() else { return nil }
        if first.status == 0 { return first.key.map { TaskKey(key: SymmetricKey(data: $0), isNew: false) } }
        // 44: there is no such item. Anything else is a Keychain that can't be read just now.
        guard first.status == 44 else { return nil }
        let made = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        // Given on standard input, so the key never shows in the list of running processes.
        guard security(["-i"], input: "add-generic-password \(item) -w \(made.base64EncodedString())\n") != nil,
              read()?.key == made else { return nil }
        return TaskKey(key: SymmetricKey(data: made), isNew: true)
    }

    private static func security(_ arguments: [String], input: String = "") -> (status: Int32, output: String)? {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nil }
        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        // Long enough to type the password of a locked Keychain. The output is far smaller than a pipe holds.
        guard ended.wait(timeout: .now() + 60) == .success else {
            process.terminate()
            return nil
        }
        let output = (try? stdout.fileHandleForReading.readToEnd()).flatMap { $0 }
        return (process.terminationStatus, String(decoding: output ?? Data(), as: UTF8.self))
    }

    /// A key that exists only while Glide runs, for tests and screenshots.
    static func temporary(isNew: Bool = false) -> TaskKey {
        TaskKey(key: SymmetricKey(size: .bits256), isNew: isNew)
    }

    /// Covers where the step sits and how many there are, so steps cannot be moved, copied between tasks or dropped.
    func signature(of step: TaskStep, task: String, index: Int, count: Int) -> String {
        let fields = [task, "\(index)", "\(count)", step.kind.rawValue, step.text, step.folder, "\(step.keepRunning)", "\(step.asksFirst)", "\(step.timeout)"]
        // An array of strings always encodes; an empty result would only fail to verify.
        let data = (try? JSONEncoder().encode(fields)) ?? Data()
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: key)).base64EncodedString()
    }
}
