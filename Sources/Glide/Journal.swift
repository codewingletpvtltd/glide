import Foundation

/// Ways of doing things that worked after the obvious way failed. Written by the agent as it works,
/// read into its instructions whenever a new session starts.
struct Playbook {
    var url = Journal.home.appendingPathComponent("playbook.md")

    /// Held to the same rules as a lesson, also when something else wrote the file.
    var text: String {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
            .filter(LessonReview.isSafe).joined(separator: "\n")
    }

    /// False when the note is not one Glide may keep.
    @discardableResult
    func add(_ note: String) -> Bool {
        let clean = String(Redact.clean(note.split(whereSeparator: \.isWhitespace).joined(separator: " ")).prefix(300))
        guard !clean.isEmpty, LessonReview.isSafe("- \(clean)") else { return false }
        Journal.withFileLock { write(clean) }
        return true
    }

    private func write(_ clean: String) {
        // Writing over a file that cannot be read would lose what was learned.
        if FileManager.default.fileExists(atPath: url.path), (try? String(contentsOf: url, encoding: .utf8)) == nil,
           !DamagedFile.setAside(url) { return }
        // From the file itself: a line that `text` leaves out is not Glide's to delete.
        let saved = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = saved.split(whereSeparator: \.isNewline).map(String.init).filter { $0 != "- \(clean)" }
        lines.append("- \(clean)")
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        fm.createFile(atPath: url.path, contents: Data((lines.suffix(40).joined(separator: "\n") + "\n").utf8), attributes: [.posixPermissions: 0o600])
    }
}

/// What happened on each real task, kept on this Mac for the daily self-review. Used from the agent's queue only.
/// Screen content and typed text are left out on purpose.
final class Journal {
    /// A test run or a `--shot` run: neither may touch the user's own files.
    static let isTemporary = CommandLine.arguments.contains { $0.contains(".xctest") || $0 == "--shot" }
    private static let temporaryPrefix = "glide-test-home-"

    /// Private to this user: folders made by older versions are tightened on first use. A test run gets a temporary
    /// folder, decided here because any test may be the first to use it.
    static let home: URL = {
        let fm = FileManager.default
        let dir = isTemporary ? fm.temporaryDirectory.appendingPathComponent("\(temporaryPrefix)\(getpid())")
            : fm.homeDirectoryForCurrentUser.appendingPathComponent(".glide")
        if isTemporary {
            removeTemporaryHomes(in: fm.temporaryDirectory)
            atexit { if Journal.isTemporary { try? FileManager.default.removeItem(at: Journal.home) } }
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        for name in ["chat.json", "voice.log", "system-prompt.txt", "usage.jsonl", "journal.jsonl", "metrics.jsonl"] {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent(name).path)
        }
        return dir
    }()

    /// Where the logs of the programs Glide runs go.
    static let logs = isTemporary ? home.appendingPathComponent("logs")
        : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glide")

    /// Those of runs that were killed, which could not remove their own.
    static func removeTemporaryHomes(in folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(temporaryPrefix) {
            guard let pid = Int32(name.dropFirst(temporaryPrefix.count)), CommandLedger.startTime(of: pid) == nil else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private var entry: [String: Any]?
    private var steps: [String] = []
    private var errors: [String] = []
    private var tools: [String: String] = [:]
    /// Never written: only taken out of what is, since it can be a password.
    private var typed: [String] = []
    private var aboutSecret = false
    /// Ordinary words Glide typed, such as a folder's name, stay readable in the log.
    private var hidden: [String] {
        typed.filter { aboutSecret || Redact.looksSecret($0) || ActionLog.shared.wasTypedInPasswordField($0) }
    }
    private var began = Date()
    private var tokens = Tokens()
    private var metrics: MetricsBuilder?
    private let lane: String
    /// An eval agent keeps no journal lines; it writes metrics only when a benchmark names a file for them.
    private let writesJournal: Bool

    init(lane: String = "model", writesJournal: Bool = true) {
        self.lane = lane
        self.writesJournal = writesJournal
    }

    func spent(_ more: Tokens) {
        tokens = tokens + more
    }

    func turn(id: String?, promptTokens: Int) {
        metrics?.turn(id: id, promptTokens: promptTokens)
    }

    func runs(on provider: Provider, model: String?) {
        metrics?.provider = provider.rawValue
        metrics?.model = model
    }

    /// `submitted` is when the request was handed to the agent, before the screenshot was taken.
    /// `pictures` are attachment file names; the pictures themselves never go in the journal.
    func request(_ text: String, pictures: [String] = [], submitted: Date = Date()) {
        if entry != nil {
            aboutSecret = aboutSecret || Redact.speaksOfSecret(text)
            steps.append("user added while it was working: \(Redact.clean(text).prefix(300))" + (pictures.isEmpty ? "" : " (pictures: \(pictures.joined(separator: ", ")))"))
            return
        }
        defer { if !pictures.isEmpty { entry?["pictures"] = pictures } }
        began = Date()
        _ = ActionLog.shared.drain()
        _ = ActionLog.shared.drainSent()
        tokens = Tokens()
        steps = []
        errors = []
        tools = [:]
        typed = []
        aboutSecret = Redact.speaksOfSecret(text)
        entry = ["at": ISO8601DateFormatter().string(from: began), "request": String(Redact.clean(text).prefix(600))]
        metrics = MetricsBuilder(began: submitted, lane: lane)
    }

    func toolUse(id: String, name: String, input: [String: Any]) {
        tools[id] = name
        metrics?.toolUse(name, at: Date())
        guard entry != nil else { return }
        let actions = name == "mcp__glide__act" ? input["actions"] as? [[String: Any]] : nil
        typed += (actions ?? []).filter { $0["do"] as? String == "type" }.compactMap { $0["text"] as? String }
        guard steps.count < 60 else { return }
        if let actions {
            steps.append("act: " + actions.map { a in
                switch a["do"] as? String ?? "?" {
                case "type": return "type(\((a["text"] as? String ?? "").count) chars)"
                case "key": return "key \(a["keys"] as? String ?? "")"
                case "open": return "open \(String(Redact.clean(a["target"] as? String ?? "").prefix(80)))"
                case let other: return other
                }
            }.joined(separator: ", "))
        } else {
            steps.append(name.replacingOccurrences(of: "mcp__glide__", with: ""))
        }
    }

    func toolError(id: String, content: Any?) {
        guard entry != nil, errors.count < 20 else { return }
        var text = content as? String ?? ""
        if let blocks = content as? [[String: Any]] {
            text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        // What the CLI says for a call the user stopped. Nothing failed, and the outcome already says "stopped".
        if text.hasPrefix("The user doesn't want to proceed with this tool use.") { return }
        let name = tools[id] ?? "tool"
        // Only Glide's own error messages are kept whole; other tools' output can contain anything.
        guard name.hasPrefix("mcp__glide__") else {
            errors.append(Self.failure(of: name, text, typed: hidden))
            return
        }
        // What a field holds is the user's own text. It can have quotes in it, so nothing after its start is kept.
        text = text.replacingOccurrences(of: #"(?s)\bholds ".*"#, with: "holds something else", options: .regularExpression)
        errors.append(String(Redact.clean(text, typed: hidden).prefix(300)))
    }

    /// What kind of failure a tool's words describe, most telling first.
    private static let failureKinds: [(kind: String, pattern: String)] = [
        ("timed out", #"timed? ?out"#),
        ("not allowed", #"permission denied|operation not permitted|not allowed|denied|blocked"#),
        ("command not found", #"command not found"#),
        ("file not found", #"no such file|does not exist|file not found"#),
        ("too large", #"too large|exceeds maximum|too many tokens"#),
        ("no connection", #"could not resolve|connection (?:refused|reset|timed)|network is unreachable"#),
        ("syntax error", #"syntax ?error|parse error"#),
        ("error", #"\b(?:error|fatal|failed|exception|traceback|not found|not installed)\b|error:"#),
    ]

    /// "Bash failed (command not found, exit code 127): zsh: command not found: foo". One line only: the one that says
    /// what went wrong, else the first, since the rest can be the contents of a file. A command's first line can be too, so
    /// there it is left out.
    static func failure(of tool: String, _ output: String, typed: [String] = []) -> String {
        // Cleaned whole: a private key is only recognised by all its lines.
        var lines = Redact.clean(String(output.prefix(20_000)), typed: typed).replacingOccurrences(of: #"</?tool_use_error>"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var details: [String] = []
        var exitCode: Substring?
        if let first = lines.first, let found = first.range(of: #"^(?:Error: )?Exit code -?\d+"#, options: [.regularExpression, .caseInsensitive]) {
            exitCode = first[found].split(separator: " ").last
            lines.removeFirst()
        }
        var reason = tool == "Bash" ? nil : lines.first
        for (kind, pattern) in failureKinds {
            guard let line = lines.first(where: { $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }) else { continue }
            if kind != "error" { details.append(kind) }
            reason = line
            break
        }
        if let exitCode { details.append("exit code \(exitCode)") }
        let said = reason?.replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? ""
        return "\(tool) failed" + (details.isEmpty ? "" : " (\(details.joined(separator: ", ")))") + (said.isEmpty ? "" : ": \(said.prefix(200))")
    }

    func end(_ outcome: String, _ message: String, stoppedBy: String? = nil) {
        guard var e = entry else { return }
        entry = nil
        if let builder = metrics, writesJournal || MetricsLog.override != nil {
            MetricsLog.append(builder.row(journalOutcome: outcome, tokens: tokens, now: Date()))
        }
        metrics = nil
        guard writesJournal else { return }
        e["outcome"] = outcome
        if let stoppedBy { e["stopped_by"] = stoppedBy }
        if tokens.total > 0 { e["tokens"] = tokens.total }
        e["said"] = String(Redact.clean(message, typed: hidden).prefix(300))
        e["seconds"] = Int(Date().timeIntervalSince(began))
        e["steps"] = steps
        if !errors.isEmpty { e["errors"] = errors }
        let actions = ActionLog.shared.drain()
        if !actions.isEmpty { e["actions"] = actions }
        let sent = ActionLog.shared.drainSent()
        e["frames"] = sent.frames
        e["table_lines"] = sent.tableLines
        guard var line = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        Self.withFileLock { Self.append(line) }
        Self.trim()
    }

    private static func append(_ line: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = home.appendingPathComponent("journal.jsonl")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
        try? handle.close()
    }

    static func trim(in home: URL = home, keep: Int = 500) {
        _ = withReviewLock(in: home) {
            let url = home.appendingPathComponent("journal.jsonl")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let lines = text.split(separator: "\n")
            let dropped = lines.count - keep
            guard dropped > 0 else { return }
            let kept = Data((lines.suffix(keep).joined(separator: "\n") + "\n").utf8)
            guard (try? kept.write(to: url, options: .atomic)) != nil else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            moveReviewCursor(in: home) { max(0, $0 - dropped) }
        }
    }

    /// False if a file could not be removed or a self-review is running.
    /// `openLogs`: those of commands that still run, which stay.
    static func deleteActivity(in home: URL = home, commandLogs: URL = CommandJobs.logFolder, besides openLogs: Set<String> = []) -> Bool {
        var ok = true
        let ran = withReviewLock(in: home) {
            let fm = FileManager.default
            for name in ["journal.jsonl", "usage.jsonl", "metrics.jsonl", "outside.log", "files.json", "tasks/continue.json", "saved-tasks.before.json", SecretsCleanup.backups] {
                let path = home.appendingPathComponent(name).path
                if fm.fileExists(atPath: path), (try? fm.removeItem(atPath: path)) == nil { ok = false }
            }
            Attachments.removeAll(except: [], in: home.appendingPathComponent("attachments"))
            if !PastChats.removeAll(in: home) { ok = false }
            if !CommandJobs.deleteLogs(in: commandLogs, besides: openLogs) { ok = false }
            if !fm.fileExists(atPath: home.appendingPathComponent("journal.jsonl").path) {
                moveReviewCursor(in: home) { _ in 0 }
            }
        }
        return ran && ok
    }

    private static let fileLock = NSLock()

    /// Whoever adds to a file takes this, so that nothing is lost while the whole file is written anew. Unlike the
    /// review lock it is only held for a moment, so it is waited for.
    static func withFileLock<T>(_ body: () -> T) -> T { fileLock.withLock(body) }

    /// improve.py holds this lock for a whole review, and its cursor counts journal lines, so lines
    /// are only removed while no review is running.
    static func withReviewLock(in home: URL, _ body: () -> Void) -> Bool {
        let dir = home.appendingPathComponent("improve")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        fileLock.withLock(body)
        return true
    }

    private static func moveReviewCursor(in home: URL, _ change: (Int) -> Int) {
        let url = home.appendingPathComponent("improve/state.json")
        guard let data = try? Data(contentsOf: url),
              var state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seen = state["journal_lines"] as? Int
        else { return }
        state["journal_lines"] = change(seen)
        try? JSONSerialization.data(withJSONObject: state).write(to: url, options: .atomic)
    }
}
