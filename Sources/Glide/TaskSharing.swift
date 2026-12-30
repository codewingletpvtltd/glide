import Foundation
import UniformTypeIdentifiers

/// Saved tasks as a file one person sends another. The file may hold anything, so a task from it is never signed: it is
/// looked at here, added by the user, and runs only once they have allowed every step.
enum TaskSharing {
    static let fileExtension = "glidetasks"
    static let type = UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json
    static let sizeLimit = 2_000_000
    static let taskLimit = 100
    static let stepLimit = 100
    private static let version = 1
    /// Stands for the home folder where "~" would not work, such as inside quotes in a command.
    private static let homeMark = "{glide:home}"
    /// Seconds the checks of one file may take.
    private static let checkLimit = 20.0

    private struct Header: Decodable { let glideTasks: Int }

    private struct File: Codable {
        let glideTasks: Int
        let tasks: [Shared]
    }

    private struct Shared: Codable {
        let name: String
        let steps: [Step]
    }

    private struct Step: Codable {
        let kind: TaskStep.Kind
        let text: String
        var folder: String?
        var keepsRunning: Bool?
        var asksFirst: Bool?
        var timeout: Int?
    }

    // MARK: Export

    /// The names of the tasks with a step that holds what looks like a key or password.
    static func withSecrets(_ tasks: [SavedTask]) -> [String] {
        tasks.filter { task in
            ([task.name] + task.steps.flatMap { [$0.text, $0.folder] }).contains { SavedTask.hidingSecrets($0) != $0 }
        }.map(\.name)
    }

    /// Always without the keys and passwords Glide recognises, and without the name of the user's home folder.
    static func data(for tasks: [SavedTask], home: String = NSHomeDirectory()) throws -> Data {
        let shared = tasks.map { task in
            Shared(name: String(SavedTask.hidingSecrets(task.name).prefix(SavedTasks.nameLimit)), steps: task.steps.map { step in
                Step(kind: step.kind, text: withoutHome(step.text, isPath: step.kind == .open, home: home),
                     folder: step.folder.isEmpty ? nil : withoutHome(step.folder, isPath: true, home: home),
                     keepsRunning: step.keepRunning ? true : nil, asksFirst: step.asksFirst ? true : nil, timeout: step.timeout > 0 ? step.timeout : nil)
            })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(glideTasks: version, tasks: shared))
        guard tasks.count <= taskLimit, tasks.allSatisfy({ $0.steps.count <= stepLimit }), data.count <= sizeLimit else {
            throw GlideError("That is too much for one file. Export the tasks one at a time.")
        }
        return data
    }

    private static func withoutHome(_ text: String, isPath: Bool, home: String) -> String {
        let text = SavedTask.hidingSecrets(text)
        guard home.count > 1 else { return text }
        if isPath, text == home || text.hasPrefix(home + "/") { return "~" + text.dropFirst(home.count) }
        // Not the start of another user's name, such as /Users/anna for /Users/ann.
        return text.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: home) + #"(?![\w-]|\.\w)"#,
                                         with: NSRegularExpression.escapedTemplate(for: homeMark), options: .regularExpression)
    }

    /// A name for the file of these tasks.
    static func fileName(for tasks: [SavedTask]) -> String {
        guard tasks.count == 1, let name = tasks.first?.name else { return "Glide tasks" }
        let plain = name.map { "/:\\".contains($0) ? "-" : String($0) }.joined()
        return plain.hasPrefix(".") ? "Glide task" : plain
    }

    // MARK: Import

    /// One task of a file, with what the user should know before adding it.
    struct Incoming: Identifiable, Equatable {
        let id = UUID()
        let task: SavedTask
        /// Why Glide will not add it.
        var refusal: String?
        var warnings: [String] = []
    }

    /// Reads and checks a file. It waits for the disk, so never on the main thread.
    static func read(_ url: URL, home: String = NSHomeDirectory()) throws -> [Incoming] {
        let deadline = Date().addingTimeInterval(checkLimit)
        guard let path = RealPath.of(url.path), (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
            throw GlideError("Glide can't open that file. Check that it is still there and that you can read it.")
        }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: sizeLimit + 1) else { throw GlideError("That file is empty or can't be read.") }
        return try tasks(in: data, home: home).map { look(at: $0, home: home, until: deadline) }
    }

    /// Variation selectors draw nothing, and enough of them spell a text only the AI would read. An emoji has one at most.
    static func hasUnseenText(_ text: String) -> Bool {
        text.range(of: "[\u{E0100}-\u{E01EF}]|[\u{FE00}-\u{FE0F}]{2}", options: .regularExpression) != nil
    }

    /// The tasks as they would be on this Mac. One bad task turns down the whole file: Glide did not write it like that.
    static func tasks(in data: Data, home: String = NSHomeDirectory()) throws -> [SavedTask] {
        guard data.count <= sizeLimit else { throw GlideError("That file is too large to be a file of Glide tasks.") }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.glideTasks > 0 else {
            throw GlideError("That is not a file of Glide tasks. Ask for one made with Export in Settings > Saved tasks.")
        }
        guard header.glideTasks <= version else { throw GlideError("That file was made by a newer Glide. Update Glide, then import it again.") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            throw GlideError("That file is damaged. Ask for it to be exported again.")
        }
        guard !file.tasks.isEmpty else { throw GlideError("There are no tasks in that file.") }
        guard file.tasks.count <= taskLimit, file.tasks.allSatisfy({ $0.steps.count <= stepLimit }) else {
            throw GlideError("That file has too many tasks or steps. Glide takes up to \(taskLimit) tasks with \(stepLimit) steps each.")
        }
        var names = Set<[String]>()
        return try file.tasks.enumerated().map { index, shared in
            let steps = shared.steps.map { step -> TaskStep in
                func here(_ text: String) -> String { SavedTask.tidied(text.replacingOccurrences(of: homeMark, with: home)) }
                var own = TaskStep(kind: step.kind, text: here(step.text))
                own.asksFirst = step.asksFirst ?? false
                if step.kind == .command {
                    own.folder = here(step.folder ?? "")
                    own.keepRunning = step.keepsRunning ?? false
                    own.timeout = min(max(0, step.timeout ?? 0), TaskStep.longestTimeout)
                }
                return own
            }
            let task = SavedTask(name: shared.name.trimmingCharacters(in: .whitespacesAndNewlines), steps: steps)
            if let problem = SavedTasks.problem(withName: task.name) ?? task.problem {
                throw GlideError("Task \(index + 1) in that file can't be used, so nothing was added. \(problem)")
            }
            guard names.insert(Routines.words(of: task.name)).inserted else { throw GlideError("Two tasks in that file have the same name, so nothing was added.") }
            return task
        }
    }

    static func look(at task: SavedTask, home: String = NSHomeDirectory(), until deadline: Date = .distantFuture) -> Incoming {
        var incoming = Incoming(task: task)
        for (index, step) in task.steps.enumerated() {
            let number = "Step \(index + 1)"
            guard Date() < deadline else {
                incoming.refusal = incoming.refusal ?? "Checking this file took too long. Ask for this task in a file of its own."
                return incoming
            }
            if (step.text + step.folder).contains(SavedTask.hiddenSecret) {
                incoming.warnings.append("\(number): a key or password was left out. Add yours with Edit.")
            }
            switch step.kind {
            case .ask: break
            case .open:
                if CommandFloor.isGlidesFile(step.text, home: home) { incoming.refusal = incoming.refusal ?? "\(number) opens Glide's own files, which Glide never does." }
                if let missing = missing(toOpen: step.text) { incoming.warnings.append("\(number): \(missing)") }
            case .command:
                let hasFolder = step.folder.isEmpty || exists(step.folder)
                if !hasFolder { incoming.warnings.append("\(number): the folder \(short(step.folder)) is not on this Mac.") }
                let folder = hasFolder ? TaskRunner.directory(step.folder) : nil
                if let why = CommandFloor.refusal(step.text, folder: folder, home: home) {
                    incoming.refusal = incoming.refusal ?? "\(number) is a command Glide never runs: \(why)."
                } else if TaskRunner.isDangerous(step.text) || CommandFloor.deletionsByAge(step.text, folder: folder, home: home) > 0 {
                    incoming.warnings.append("\(number): \(AskReason.dangerousStep)")
                } else if let doubt = CommandFloor.doubt(step.text, folder: folder, home: home) {
                    incoming.warnings.append("\(number): \(doubt)")
                }
            }
        }
        return incoming
    }

    private static func missing(toOpen text: String) -> String? {
        let target = NativeExecutor.resolve(text)
        if target.hasPrefix("/") { return exists(target) ? nil : "\(short(text)) is not on this Mac." }
        if target.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil { return nil }
        let isKnown = InstalledApps.bundleID(of: target) != nil || InstalledApps.names.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
        return isKnown ? nil : "Glide did not find the app \(short(text)) on this Mac."
    }

    /// False also for a disk that does not answer.
    private static func exists(_ path: String) -> Bool {
        RealPath.of((path as NSString).expandingTildeInPath).map(FileManager.default.fileExists(atPath:)) ?? false
    }

    private static func short(_ text: String) -> String { "“\(SavedTask.readable(TaskPlan.clip(text, 60)))”" }
}
