import Foundation

/// The `run_command` tool: terminal work in Unrestricted, without the screen. `SafetyGate.checkCommand` lets each command
/// through first.
struct RunCommand {
    static let name = "run_command"
    static let defaultTimeout = 120.0
    /// The AI gives up on a tool call after ten minutes, and a question before the command takes up to three of them.
    static let longestTimeout = 400.0

    static var definition: [String: Any] { [
        "name": name,
        "description": """
            Run a zsh command on this Mac without the screen: servers, installs, builds, Docker, git, files. Use it instead of typing into a terminal app. \
            Each call is a new shell, so a cd or a variable does not carry over: pass folder (default the home folder), and write && after cd. \
            timeout: seconds before it is ended, 120 if not given, 400 at most. keep_running true is for a server or anything that does not end by itself: \
            it goes on after your turn, and you get its log file and how to stop it. Do not use & or nohup: what they leave behind is ended with the command. \
            Nobody can type into it, so pass -y and the like. There is no administrator password: use "sudo -n", and skip what still needs one. \
            To delete or move the user's files, use the files tool, which they can undo; where it can't, prefer mv to ~/.Trash over rm, and name full paths. \
            Erasing disks, deleting whole main folders, switching off macOS protection, the keychain, Glide's own files and Never touch apps are always refused.
            """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "command": ["type": "string"], "folder": ["type": "string"], "timeout": ["type": "number"], "keep_running": ["type": "boolean"],
            ],
            "required": ["command"],
        ] as [String: Any],
    ] }

    struct Call: Equatable {
        let command: String
        let folder: String
        let timeout: Double
        let keepsRunning: Bool

        /// Asks the disk about the folder, so never on the main thread.
        init(_ args: [String: Any]) throws {
            command = (args["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { throw GlideError("'command' must be the command to run") }
            let given = args["folder"] as? String ?? ""
            let path = given.isEmpty ? NSHomeDirectory() : (given as NSString).expandingTildeInPath
            guard RealPath.of(path) != nil else { throw GlideError("the disk with the folder “\(given)” does not answer. Skip this and say so at the end.") }
            guard !CommandFloor.isGlidesFile(path) else { throw GlideError(CommandFloor.message("commands do not run in Glide's own folder")) }
            guard let folder = TaskRunner.directory(path) else { throw GlideError("there is no folder “\(given)”") }
            self.folder = folder
            let seconds = (args["timeout"] as? NSNumber)?.doubleValue ?? RunCommand.defaultTimeout
            timeout = seconds.isFinite ? min(max(seconds, 1), RunCommand.longestTimeout) : RunCommand.defaultTimeout
            keepsRunning = args["keep_running"] as? Bool ?? false
        }
    }

    /// Tools that would open a box or wait for an answer fail at once instead: nobody may be there to give one.
    static let environment = ["SUDO_ASKPASS": "/usr/bin/false", "SSH_ASKPASS": "/usr/bin/false", "GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true"]

    var execute: (_ command: String, _ folder: String, _ seconds: Double) async -> TaskRunner.Finished = {
        await TaskRunner.execute("/bin/zsh", ["-c", $0], in: $1, seconds: $2, adding: environment, leftovers: .end)
    }
    /// Whether `sudo` works right now without a password. Where sudo asks for a fingerprint it would open a box and wait.
    var sudoIsOpen: () async -> Bool = {
        let finished = await TaskRunner.execute("/usr/bin/sudo", ["-n", "true"], in: "/", seconds: 5)
        return finished.status == 0 && !finished.timedOut
    }
    var startJob: (_ command: String, _ folder: String) async throws -> CommandJobs.Start = {
        try await CommandJobs.shared.start($0, in: $1)
    }

    private static let needsPassword = "That needs the Mac's administrator password, which Glide does not have, so nothing was run. Find a way without sudo, or skip it and say so at the end."

    /// What the model is told. A command that ends with an error is an ordinary answer: the call itself worked.
    /// `willRun` is called just before anything runs.
    func run(_ call: Call, willRun: () -> Void = {}) async throws -> String {
        switch CommandFloor.asksForPassword(call.command) {
        case .none: break
        case .always: throw GlideError(Self.needsPassword)
        case .sudo: guard await sudoIsOpen() else { throw GlideError(Self.needsPassword) }
        }
        try Task.checkCancellation()
        willRun()
        guard call.keepsRunning else {
            let finished = await execute(call.command, call.folder, call.timeout)
            try Task.checkCancellation()
            return try Self.report(finished, after: call.timeout)
        }
        switch try await startJob(call.command, call.folder) {
        case .tooMany(let running):
            throw GlideError("It was not started: \(running.count) commands are already running in the background. Stop one that is no longer needed, then try again. "
                + "To stop one: kill -TERM -- -pid\n" + running.map { "pid \($0.pid): \(TaskPlan.clip($0.command, 100))" }.joined(separator: "\n"))
        case .stopped:
            throw GlideError("The user stopped it as it started. Do not start it again.")
        case .ended(let finished):
            return "It did not keep running. " + (try Self.report(finished, after: CommandJobs.longest))
        case let .running(pid, log):
            let (output, isCut) = TaskRunner.end(of: log)
            return "It is running in the background, also after your turn, until Glide quits. Its output goes to \(log.path). To stop it: kill -TERM -- -\(pid)"
                + Self.shown(output, isCut: isCut, nothing: " It has printed nothing so far.")
        }
    }

    private static func report(_ finished: TaskRunner.Finished, after seconds: Double) throws -> String {
        if finished.status == TaskRunner.Finished.notStarted { throw GlideError(finished.output) }
        let how = if finished.timedOut {
            "It was ended after \(Int(seconds)) seconds, before it was done. Give long work more time, up to \(Int(longestTimeout)) seconds; for a server use keep_running."
        } else if finished.printedTooMuch {
            "It was ended because it printed far too much."
        } else if finished.status == 0 {
            "It finished."
        } else {
            "It ended with exit code \(finished.status), so it may not have worked."
        }
        let left = finished.leftSomething ? " What it had left running in the background was ended with it. For a server use keep_running, without &." : ""
        return how + left + shown(finished.output, isCut: finished.isCut, nothing: " It printed nothing.")
    }

    private static func shown(_ output: String, isCut: Bool, nothing: String) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nothing : "\n" + TaskRunner.fenced(text, as: isCut ? "The end of what it printed" : "What it printed")
    }
}

/// Commands left running in the background: servers and the like. They outlive the task that started them, are listed in
/// the menu with a Stop button, and end when Glide quits.
@MainActor final class CommandJobs: ObservableObject {
    static let shared = CommandJobs()

    struct Job: Identifiable {
        let id: UUID
        let command: String
        let folder: String
        let log: URL
        /// 0 until it has started.
        fileprivate(set) var pid: Int32 = 0
        fileprivate(set) var isStopping = false
        fileprivate var task: Task<Void, Never>?
    }

    enum Start {
        case running(pid: Int32, log: URL)
        case ended(TaskRunner.Finished)
        /// The user pressed Stop before it had run for a moment.
        case stopped
        case tooMany([Job])
    }

    typealias Runner = @Sendable (_ command: String, _ folder: String, _ log: URL, _ started: @escaping @Sendable (Int32) -> Void) async -> TaskRunner.Finished

    nonisolated static let most = 8
    nonisolated static let longest = 7 * 24 * 3_600.0
    private nonisolated static let logsKept = 20
    /// Bytes that the logs of ended commands may take together.
    private nonisolated static let logsSize = 200_000_000
    nonisolated static let logFolder = Journal.logs.appendingPathComponent("Commands")

    @Published private(set) var running: [Job] = []
    private let logs: URL
    private let firstLook: Double
    private let run: Runner
    private let onEnded: @MainActor (String) -> Void

    /// `firstLook`: seconds in which a command that cannot start usually fails. `onEnded` tells the user that Glide ended one.
    init(logs: URL = logFolder, firstLook: Double = 3,
         run: @escaping Runner = { command, folder, log, started in
             await TaskRunner.execute("/bin/zsh", ["-c", command], in: folder, seconds: longest, adding: RunCommand.environment, log: log, leftovers: .follow, started: started)
         }, onEnded: @escaping @MainActor (String) -> Void = { ChatLog.shared.notice($0) }) {
        self.logs = logs
        self.firstLook = firstLook
        self.run = run
        self.onEnded = onEnded
    }

    private enum Event { case started(Int32), ended(TaskRunner.Finished, stopped: Bool), looked }

    /// Returns once the command has run for a moment, or ended before that. The same command again in the same folder
    /// is the one that already runs: a task that is sent again would otherwise start its server twice.
    func start(_ command: String, in folder: String) async throws -> Start {
        if let same = running.first(where: { $0.command == command && $0.folder == folder && $0.pid != 0 && !$0.isStopping }) {
            return .running(pid: same.pid, log: same.log)
        }
        guard running.count < Self.most else { return .tooMany(running) }
        let id = UUID(), log = logs.appendingPathComponent("\(id.uuidString).log")
        let (events, event) = AsyncStream.makeStream(of: Event.self)
        let logs = logs, run = run, keep = openLogs
        let task = Task.detached { [weak self] in
            try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            Self.makeRoom(in: logs, keeping: keep)
            let finished = await run(command, folder, log) { event.yield(.started($0)) }
            let stopped = await self?.ended(id, finished) ?? false
            if let keep = await self?.openLogs { Self.makeRoom(in: logs, keeping: keep) }
            event.yield(.ended(finished, stopped: stopped))
            event.finish()
        }
        running.append(Job(id: id, command: command, folder: folder, log: log, task: task))
        var pid: Int32 = 0
        for await next in events {
            switch next {
            case .started(let started):
                pid = started
                if let i = running.firstIndex(where: { $0.id == id }) { running[i].pid = pid }
                Task { [firstLook] in
                    try? await Task.sleep(for: .seconds(firstLook))
                    event.yield(.looked)
                }
            case let .ended(finished, stopped): return stopped ? .stopped : .ended(finished)
            case .looked: return .running(pid: pid, log: log)
            }
        }
        // The task that asked for it was stopped while it was starting.
        task.cancel()
        throw CancellationError()
    }

    /// Asks it to end, and kills it and what it started two seconds later. The row goes once it has ended.
    func stop(_ id: UUID) {
        guard let i = running.firstIndex(where: { $0.id == id }) else { return }
        running[i].isStopping = true
        running[i].task?.cancel()
    }

    /// True when the user had asked it to stop.
    private func ended(_ id: UUID, _ finished: TaskRunner.Finished) -> Bool {
        guard let i = running.firstIndex(where: { $0.id == id }) else { return false }
        let job = running.remove(at: i)
        if finished.printedTooMuch { onEnded("Glide ended “\(TaskPlan.clip(job.command, 60))”: it had printed far too much.") }
        return job.isStopping
    }

    /// The file names of the logs that are being written.
    var openLogs: Set<String> { Set(running.map(\.log.lastPathComponent)) }

    /// Drops the oldest logs, by number and by size. The newest always stays: the model was told about it.
    private nonisolated static func makeRoom(in folder: URL, keeping running: Set<String>) {
        let logs = endedLogs(in: folder, besides: running).map { log in
            let values = try? log.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return (log: log, changed: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }.sorted { $0.changed > $1.changed }
        var size = 0
        for (index, log) in logs.enumerated() {
            size += log.size
            if index >= logsKept || (index > 0 && size > logsSize) { try? FileManager.default.removeItem(at: log.log) }
        }
    }

    private nonisolated static func endedLogs(in folder: URL, besides running: Set<String>) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        return all.filter { $0.pathExtension == "log" && !running.contains($0.lastPathComponent) }
    }

    /// For "Delete activity". False when one could not be deleted.
    nonisolated static func deleteLogs(in folder: URL, besides running: Set<String>) -> Bool {
        endedLogs(in: folder, besides: running).reduce(true) { ok, log in (try? FileManager.default.removeItem(at: log)) != nil && ok }
    }
}
