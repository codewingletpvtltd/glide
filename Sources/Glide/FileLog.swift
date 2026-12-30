import Foundation

/// One file or folder Glide moved, or a Terminal command that may have deleted or changed some.
struct FileChange: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case trashed, moved, command }
    /// `pending` is written before the move, so one that Glide did not live to see finish is still listed.
    enum State: String, Codable { case pending, done, putBack }

    var id = UUID()
    var task: UUID
    var at = Date()
    /// The request it was done for, without secrets.
    var request: String
    var kind: Kind
    var from = ""
    var to = ""
    var mark: FileMark?
    var state = State.done

    var name: String { (from as NSString).lastPathComponent }
    /// The folder it came from, as the user knows it.
    var folder: String { ((from as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath }
}

/// Tells a file from another one that has taken its name since.
struct FileMark: Codable, Equatable {
    let volume: String
    let number: UInt64

    init?(_ path: String) {
        // The file itself, not what a link leads to.
        guard let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? UInt64,
              let volume = Self.volume((path as NSString).deletingLastPathComponent) else { return nil }
        self.number = number
        self.volume = volume
    }

    static func volume(_ folder: String) -> String? {
        try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }
}

/// Moves files for the AI and remembers where they were, so that the user can put them back. Everything it does on the
/// disk is on one queue of its own: a disk that does not answer holds up only that.
final class FileLog {
    static let shared = FileLog(url: Journal.home.appendingPathComponent("files.json"))
    /// Also the most one request may move: its files are never dropped from the list while it runs.
    static let mostKept = 2_000
    static let keptFor: TimeInterval = 30 * 24 * 3600
    static let noAnswer = "The disk did not answer in time, so it is not known whether this was done."
    static let notThere = "This file isn't where Glide put it any more."

    /// What Settings shows for a file.
    enum Standing: Equatable { case canPutBack, back, gone, replaced, unsure, command }

    struct Item: Equatable, Identifiable {
        let change: FileChange
        let standing: Standing
        var id: UUID { change.id }
    }

    /// Everything one request moved.
    struct Group: Equatable, Identifiable {
        let id: UUID
        let request: String
        let at: Date
        let items: [Item]
    }

    private let url: URL
    private let seconds: Double
    private let mostKept: Int
    private let trashItem: (URL) throws -> URL?
    /// False when the disk under a folder does not answer. Asked before plain disk calls, which would never return.
    private let answers: (String) -> Bool
    private let disk = DispatchQueue(label: "glide.files", qos: .userInitiated)
    /// Read on `disk` only, like everything below it up to the lock.
    private var changes: [FileChange] = []
    private var loaded = false
    private let lock = NSLock()
    private var task = UUID()
    private var request = ""
    /// The number of files just moved, on any thread.
    var onMoved: ((Int) -> Void)?

    init(url: URL, seconds: Double = 10, mostKept: Int = FileLog.mostKept, trashItem: @escaping (URL) throws -> URL? = FileLog.systemTrash,
         answers: @escaping (String) -> Bool = { RealPath.of($0) != nil }) {
        self.answers = answers
        self.url = url
        self.mostKept = mostKept
        self.seconds = seconds
        self.trashItem = trashItem
    }

    static func systemTrash(_ url: URL) throws -> URL? {
        var to: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &to)
        return to as URL?
    }

    /// A new request: what is moved from now on is listed under it.
    func begin(request: String) {
        lock.withLock {
            task = UUID()
            self.request = TaskPlan.clip(Redact.clean(spokenText(request, limit: 1000)), 120)
        }
    }

    // MARK: For the AI

    /// Moves `path` to the Trash, or fails without touching it.
    func trash(_ path: String, folders: [String]) async throws {
        try await onDisk {
            let real = try Self.place(of: path, in: folders)
            try self.move(from: real, kind: .trashed) {
                guard let to = try self.trashItem(URL(fileURLWithPath: real)) else { return "" }
                return to.path
            }
        }
        onMoved?(1)
    }

    /// Moves `path` into `folder`, which is made when it is missing. Never over another file.
    func move(_ path: String, to folder: String, folders: [String]) async throws {
        try await onDisk {
            let real = try Self.place(of: path, in: folders)
            let target = try Self.folder(folder, in: folders)
            guard target != real, !target.hasPrefix(real + "/") else { throw GlideError("a folder can't go into itself") }
            let to = target + "/" + (real as NSString).lastPathComponent
            guard (real as NSString).deletingLastPathComponent != target else { throw GlideError("it is in that folder already") }
            try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
            guard !Self.exists(to) else { throw GlideError("there is already something with that name in the folder") }
            // A copy to another disk can stop half way.
            guard let from = FileMark.volume((real as NSString).deletingLastPathComponent), from == FileMark.volume(target) else {
                throw GlideError("the folder is on another disk, and Glide only moves files within one")
            }
            try self.move(from: real, kind: .moved) {
                try FileManager.default.moveItem(atPath: real, toPath: to)
                return to
            }
        }
        onMoved?(1)
    }

    /// A Terminal command ran that can delete or change files. Listed once for each request, without its words.
    func ranCommand() {
        let (task, request) = lock.withLock { (self.task, self.request) }
        disk.async {
            self.load()
            guard !self.changes.contains(where: { $0.task == task && $0.kind == .command }) else { return }
            self.changes.append(FileChange(task: task, request: request, kind: .command))
            try? self.save()
        }
    }

    /// The user deleted their activity. After a move still going on, which would write the list again.
    func forget() {
        disk.async {
            self.changes = []
            try? FileManager.default.removeItem(at: self.url)
        }
    }

    /// Runs on `disk`. The line is written first: a file whose place could not be noted is not moved.
    private func move(from: String, kind: FileChange.Kind, _ work: () throws -> String) throws {
        load()
        let (task, request) = lock.withLock { (self.task, self.request) }
        guard changes.lazy.filter({ $0.task == task && $0.kind != .command }).count < mostKept else {
            throw GlideError("this request has moved \(mostKept) files, the most Glide can put back, so it moves no more")
        }
        guard let mark = FileMark(from) else { throw GlideError("there is no such file") }
        let change = FileChange(task: task, request: request, kind: kind, from: from, mark: mark, state: .pending)
        changes.append(change)
        do {
            try save()
        } catch {
            changes.removeAll { $0.id == change.id }
            throw GlideError("Glide could not note where it was, so it was not moved")
        }
        do {
            let to = try work()
            update(change.id) {
                $0.to = to
                $0.state = .done
            }
        } catch {
            // The disk may have moved it before it failed.
            if Self.exists(from) { changes.removeAll { $0.id == change.id } }
            try? save()
            throw error
        }
        try? save()
    }

    // MARK: For Settings

    /// The newest requests first, with what can still be put back.
    func recent(_ most: Int = 20) async throws -> [Group] {
        try await onDisk {
            self.load()
            var order: [UUID] = [], found: [UUID: [FileChange]] = [:]
            for change in self.changes.reversed() {
                if found[change.task] == nil { order.append(change.task) }
                found[change.task, default: []].append(change)
            }
            var silent = Set<String>()
            return order.prefix(most).map { task in
                let changes = found[task] ?? []
                return Group(id: task, request: changes.first?.request ?? "", at: changes.first?.at ?? Date(),
                             items: changes.map { Item(change: $0, standing: self.standing(of: $0, silent: &silent)) })
            }
        }
    }

    /// Never over another file: the one that comes back gets another name. Throws why it could not, for the user.
    func putBack(_ id: UUID) async throws {
        try await onDisk {
            self.load()
            var silent = Set<String>()
            guard let change = self.changes.first(where: { $0.id == id }), self.standing(of: change, silent: &silent) == .canPutBack else {
                throw GlideError(Self.notThere)
            }
            let folder = (change.from as NSString).deletingLastPathComponent
            guard RealPath.of(folder) == folder else { throw GlideError("The folder it was in has changed. Move the file yourself in Finder.") }
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            guard FileMark.volume(folder) == change.mark?.volume else { throw GlideError("The disk this file was on isn't connected.") }
            let to = Self.freeName(for: change.from)
            try FileManager.default.moveItem(atPath: change.to, toPath: to)
            self.update(id) {
                $0.to = to
                $0.state = .putBack
            }
            try? self.save()
        }
    }

    /// Runs on `disk`.
    /// `silent` holds the disks that did not answer, so that each is waited for once.
    private func standing(of change: FileChange, silent: inout Set<String>) -> Standing {
        switch (change.kind, change.state) {
        case (.command, _): return .command
        case (_, .putBack): return .back
        case (_, .pending): return .unsure
        case (_, .done):
            guard !change.to.isEmpty else { return .gone }
            let folder = (change.to as NSString).deletingLastPathComponent
            let parts = (folder as NSString).pathComponents
            let disk = parts.count > 2 && parts[1] == "Volumes" ? "/Volumes/" + parts[2] : folder
            guard !silent.contains(disk) else { return .unsure }
            guard answers(folder) else {
                silent.insert(disk)
                return .unsure
            }
            guard Self.exists(change.to) else { return .gone }
            return FileMark(change.to) == change.mark ? .canPutBack : .replaced
        }
    }

    static func freeName(for path: String) -> String {
        guard exists(path) else { return path }
        let whole = path as NSString, folder = whole.deletingLastPathComponent, type = whole.pathExtension
        let name = (whole.lastPathComponent as NSString).deletingPathExtension
        for n in 1... {
            let next = "\(folder)/\(name) (put back\(n == 1 ? "" : " \(n)"))\(type.isEmpty ? "" : ".\(type)")"
            if !exists(next) { return next }
        }
        return path
    }

    // MARK: Which files

    /// The real place of a file the AI may move: inside one of the user's open folders, never such a folder itself, and
    /// nothing hidden. The last part is not followed, so a link is moved and not what it leads to.
    static func place(of path: String, in folders: [String]) throws -> String {
        let full = (path as NSString).expandingTildeInPath
        guard full.hasPrefix("/") else { throw GlideError("give its full path") }
        let whole = (full as NSString).standardizingPath as NSString
        guard let parent = RealPath.of(whole.deletingLastPathComponent) else { throw GlideError("the disk does not answer") }
        let real = parent + "/" + whole.lastPathComponent
        // One open folder can lie in another.
        guard inside(real, folders), !folders.contains(where: { RealPath.of($0) == real }) else { throw GlideError("it is not in a folder that is open to you") }
        guard exists(real) else { throw GlideError("there is no such file") }
        return real
    }

    private static func folder(_ path: String, in folders: [String]) throws -> String {
        let full = (path as NSString).expandingTildeInPath
        guard full.hasPrefix("/"), let real = RealPath.of((full as NSString).standardizingPath) else { throw GlideError("give the folder's full path") }
        guard inside(real, folders) || folders.contains(where: { RealPath.of($0) == real }) else { throw GlideError("the folder is not one that is open to you") }
        return real
    }

    private static func inside(_ real: String, _ folders: [String]) -> Bool {
        folders.contains { folder in
            guard let base = RealPath.of(folder), real.hasPrefix(base + "/") else { return false }
            return !real.dropFirst(base.count + 1).split(separator: "/").contains { $0.hasPrefix(".") }
        }
    }

    /// Also true for a link that leads nowhere.
    private static func exists(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)) != nil }

    // MARK: Disk

    /// `work` on the disk queue. Work that has not begun when the time is up does not begin later.
    private func onDisk<T>(_ work: @escaping () throws -> T) async throws -> T {
        let late = Late()
        do {
            return try await within(seconds, Self.noAnswer) { [disk] in
                try await withCheckedThrowingContinuation { done in
                    disk.async { done.resume(with: Result { try late.check(); return try work() }) }
                }
            }
        } catch {
            late.set()
            throw error
        }
    }

    private final class Late: @unchecked Sendable {
        private let lock = NSLock()
        private var isLate = false
        func set() { lock.withLock { isLate = true } }
        func check() throws { if lock.withLock({ isLate }) { throw CancellationError() } }
    }

    private func update(_ id: UUID, _ change: (inout FileChange) -> Void) {
        guard let i = changes.firstIndex(where: { $0.id == id }) else { return }
        change(&changes[i])
    }

    private func load() {
        guard !loaded else {
            // Deleted with the user's activity.
            if !changes.isEmpty, !Self.exists(url.path) { changes = [] }
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            // A file that is there but can't be read now must not be written over.
            loaded = !Self.exists(url.path)
            return
        }
        do {
            changes = try JSONDecoder().decode([FileChange].self, from: data)
            loaded = true
        } catch {
            VoiceLog.add("Files: could not read the list: \(error.localizedDescription)")
            loaded = DamagedFile.setAside(url)
        }
    }

    private func save() throws {
        guard loaded else { throw GlideError("the list of moved files can't be read") }
        let oldest = Date().addingTimeInterval(-Self.keptFor), running = lock.withLock { task }
        let kept = changes.filter { $0.at > oldest || $0.task == running }
        let older = max(0, kept.count - mostKept)
        changes = kept.enumerated().filter { $0.offset >= older || $0.element.task == running }.map(\.element)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(changes).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            VoiceLog.add("Files: could not save the list: \(error.localizedDescription)")
            throw error
        }
    }
}

/// The `files` tool: what the AI uses to delete or move files, so that the user can undo it.
struct FilesTool {
    static let name = "files"
    static let most = 100
    static let mostUnasked = 10

    static var definition: [String: Any] { [
        "name": name,
        "description": """
            Move the user's files to the Trash or into another folder. Use it for every delete or move instead of a command: the user can put these back. \
            do: "trash" or "move". paths: up to \(most) full paths of files or folders. to: the folder for "move", made if it is missing. \
            It never writes over a file and never deletes for good. It works only in the folders open to you.
            """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "do": ["type": "string", "enum": ["trash", "move"]],
                "paths": ["type": "array", "items": ["type": "string"], "maxItems": most] as [String: Any],
                "to": ["type": "string"],
            ],
            "required": ["do", "paths"],
        ] as [String: Any],
    ] }

    let paths: [String]
    /// Nil for the Trash.
    let to: String?

    init(_ args: [String: Any]) throws {
        var seen = Set<String>()
        paths = (args["paths"] as? [String] ?? []).filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !paths.isEmpty, paths.count <= Self.most else { throw GlideError("'paths' must be 1 to \(Self.most) full paths") }
        switch args["do"] as? String {
        case "trash": to = nil
        case "move":
            guard let folder = args["to"] as? String, !folder.isEmpty else { throw GlideError("'to' must be the folder to move them into") }
            to = folder
        default: throw GlideError("'do' must be trash or move")
        }
    }

    var question: String {
        let what = paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : "\(paths.count) files"
        let place = to.map { "“\(($0 as NSString).lastPathComponent)”" } ?? "the Trash"
        return "Move \(what) to \(place)? You can put \(paths.count == 1 ? "it" : "them") back."
    }

    /// One after another. A file that can't be moved is named and the rest go on, unless the disk stopped answering.
    func run(in log: FileLog, folders: [String]) async throws -> String {
        var moved = 0, problems: [String] = []
        for path in paths {
            try Task.checkCancellation()
            do {
                if let to { try await log.move(path, to: to, folders: folders) } else { try await log.trash(path, folders: folders) }
                moved += 1
            } catch {
                problems.append("\(path): \(error.localizedDescription)")
                // Each of the others would wait as long.
                if error.localizedDescription == FileLog.noAnswer { break }
            }
        }
        let place = to.map { "to \($0)" } ?? "to the Trash"
        if problems.isEmpty { return "Moved \(moved) \(place). The user can put them back from Settings > Activity." }
        let left = paths.count - moved - min(problems.count, 10)
        let why = problems.prefix(10).joined(separator: "; ") + (left > 0 ? "; and \(left) more" : "")
        guard moved > 0 else {
            throw GlideError((why.contains(FileLog.noAnswer) ? "" : "nothing was moved. ") + "\(why). Do not delete those another way.")
        }
        return "Moved \(moved) of \(paths.count) \(place). Not moved: \(why). Do not delete those another way."
    }
}
