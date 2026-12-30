import Foundation

struct SavedTask: Codable, Hashable, Identifiable {
    var name: String
    var steps: [TaskStep]
    /// Added from a file and not allowed yet. It only picks the words: without a signature nothing runs either way.
    var isImported = false
    var id: String { name.lowercased() }
    /// Follows the name of a task that is not trusted.
    var whyUntrusted: String { isImported ? "was imported" : "was changed outside Glide" }
    /// The words Glide is asked, for a task that asks it something.
    var request: String { steps.first { $0.kind == .ask }?.text ?? "" }

    init(name: String, steps: [TaskStep]) {
        self.name = name
        self.steps = steps
    }

    /// Why these steps cannot be saved or allowed, in words for the user. The file may hold anything.
    var problem: String? {
        guard !steps.isEmpty else { return "Give the task a name and say what Glide should do." }
        if let empty = steps.firstIndex(where: { $0.text.isEmpty }) { return "Step \(empty + 1) is empty." }
        if let unseen = steps.firstIndex(where: { TaskSharing.hasUnseenText($0.text) || TaskSharing.hasUnseenText($0.folder) }) {
            return "Step \(unseen + 1) holds text that can't be seen."
        }
        for step in steps {
            // What runs without the model is allowed by being read, so all of it must be readable.
            if step.kind != .ask {
                guard (step.text + step.folder).unicodeScalars.count <= TaskStep.commandLimit else { return "Keep each command or thing to open under \(TaskStep.commandLimit) letters." }
                // A command may be a script; its line breaks and tabs are shown, so they are not hidden.
                let text = step.kind == .command ? step.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ") : step.text
                guard !TypedRules.hasHiddenCharacter(text + step.folder) else { return "A command or thing to open can't have hidden characters, and only a command can span lines." }
            } else {
                guard step.text.count <= SavedTasks.requestLimit else { return "That is too long for one task. Keep it under \(SavedTasks.requestLimit) letters." }
            }
        }
        return nil
    }

    var unsigned: SavedTask {
        var task = self
        for i in task.steps.indices { task.steps[i].signature = "" }
        return task
    }

    private enum CodingKeys: String, CodingKey { case name, steps, request, isImported }

    /// Tasks saved before steps existed hold only `request`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        isImported = try c.decodeIfPresent(Bool.self, forKey: .isImported) ?? false
        if let saved = try c.decodeIfPresent([TaskStep].self, forKey: .steps) {
            steps = saved
        } else {
            steps = [TaskStep(kind: .ask, text: try c.decode(String.self, forKey: .request))]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(steps, forKey: .steps)
        if isImported { try c.encode(true, forKey: .isImported) }
        // An older Glide reads only this, and would otherwise find no tasks and save over them.
        try c.encode(request, forKey: .request)
    }
}

/// Tasks the user named, to ask for again by name, by voice or from the menu. The model does its part fresh each
/// time, and it is checked exactly as if the saved words had been typed or said then.
final class SavedTasks: ObservableObject {
    /// Has no key until `unlock`, so nothing in it is trusted before then.
    static let shared = SavedTasks(url: Journal.home.appendingPathComponent("saved-tasks.json"))
    static let requestLimit = 50_000
    static let nameLimit = 40

    @Published private(set) var all: [SavedTask] = []
    private let url: URL
    private var key: TaskKey?
    /// The file was there and could not be read, so writing would destroy it.
    private var unreadable = false
    /// The tasks still in the file as they were saved before steps.
    private var oldTasks: Set<String> = []
    /// Entries of the file that are not a task Glide understands. They go back into the file as they are.
    private var damaged: [Any] = []

    /// A task as it was before it was changed or deleted. It keeps its signatures, so putting it back adds no trust.
    struct Earlier: Codable, Equatable {
        var task: SavedTask
        /// The task that took its place; nil when it was deleted.
        var nowNamed: String?
        var index: Int
    }

    /// What the last change or deletion took away, for one step back. Kept in a file of its own beside the tasks.
    @Published private(set) var lastChange: [Earlier] = []
    private var lastChangeURL: URL { url.deletingPathExtension().appendingPathExtension("before.json") }

    init(url: URL, key: TaskKey? = nil) {
        self.url = url
        load()
        lastChange = (try? Data(contentsOf: lastChangeURL)).flatMap { try? JSONDecoder().decode([Earlier].self, from: $0) } ?? []
        // Left by an older version.
        if lastChange.contains(where: \.task.spellsOutSecret) { remember(lastChange) }
        unlock(key)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else {
            unreadable = true
            return
        }
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            // Nothing in it can be read, and leaving it there would stop every later save.
            // An older copy may be the only one that still holds the user's tasks.
            unreadable = !DamagedFile.setAside(url, keepingOlder: true)
            return
        }
        for entry in entries {
            guard let fields = entry as? [String: Any], let one = try? JSONSerialization.data(withJSONObject: fields),
                  let task = try? JSONDecoder().decode(SavedTask.self, from: one)
            else {
                damaged.append(entry)
                continue
            }
            all.append(task)
            if fields["steps"] == nil { oldTasks.insert(task.id) }
        }
    }

    /// The tasks as the file holds them, with the entries that could not be read.
    private func contents() throws -> Data {
        let tasks = try JSONEncoder().encode(all)
        guard !damaged.isEmpty, let list = try JSONSerialization.jsonObject(with: tasks) as? [Any] else { return tasks }
        return try JSONSerialization.data(withJSONObject: list + damaged)
    }

    var locked: Bool { key == nil }

    /// Old tasks are trusted only when the key is brand new: later, an old-format file is one somebody else wrote.
    func unlock(_ key: TaskKey?) {
        guard let key else { return }
        self.key = key
        guard key.isNew, !oldTasks.isEmpty else { return }
        all = all.map { oldTasks.contains($0.id) ? signed($0, key) : $0 }
        write()
    }

    /// For something else Glide keeps on disk and runs later. Nil while there is no key. A task's id is lowercase, so
    /// with these capitals the signature never fits a saved task.
    func signature(for text: String, use: String) -> String? {
        key?.signature(of: TaskStep(kind: .ask, text: text), task: "NOT A TASK: \(use)", index: 0, count: 1)
    }

    /// Every step is as it was when the user saved or approved it.
    func isTrusted(_ task: SavedTask) -> Bool {
        guard let key else { return false }
        return !task.steps.isEmpty && signed(task, key) == task
    }

    /// The user has read `task` and allows it. False when it changed since they were shown it, or was not saved.
    @discardableResult
    func approve(_ task: SavedTask) -> Bool {
        guard task.problem == nil, let key, let i = all.firstIndex(of: task) else { return false }
        all[i] = signed(task, key)
        guard write() else {
            all[i] = task
            return false
        }
        return true
    }

    private func signed(_ task: SavedTask, _ key: TaskKey) -> SavedTask {
        var task = task
        task.isImported = false
        for i in task.steps.indices {
            task.steps[i].signature = key.signature(of: task.steps[i], task: task.id, index: i, count: task.steps.count)
        }
        return task
    }

    /// Nil when saved, otherwise why not, in words for the user.
    func save(name: String, request: String) -> String? {
        save(name: name, steps: [TaskStep(kind: .ask, text: request)])
    }

    /// `replacing` is the task being edited, which keeps its place in the list.
    func save(name: String, steps: [TaskStep], replacing original: SavedTask? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var steps = steps
        for i in steps.indices {
            steps[i].text = SavedTask.tidied(steps[i].text)
            steps[i].folder = steps[i].folder.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let task = SavedTask(name: name, steps: steps)
        // Signing it again while the editor is open is not a change to it.
        let index = original.flatMap { old in all.firstIndex { $0.unsigned == old.unsigned } }
        if let refusal = refusal(of: task, at: index) { return refusal }
        // The file changed under the editor: saving as a new task would keep both.
        guard original == nil || index != nil else { return "That task changed while you were editing it. Close this and open it again." }
        guard let key else { return "Glide can't reach your Keychain yet, so the task was not saved." }
        let before = all
        if let index { all[index] = signed(task, key) } else { all.append(signed(task, key)) }
        guard write() else {
            all = before
            return "Glide could not save the file. Check that your disk has free space."
        }
        if let index, before[index].name != name || before[index].unsigned.steps != task.unsigned.steps {
            remember([Earlier(task: before[index], nowNamed: name, index: index)])
        }
        return nil
    }

    private func remember(_ change: [Earlier]) {
        lastChange = change
        // Without the file, one step back works until Glide quits. A password the user took out of a task is not kept in one.
        if !change.isEmpty, !change.contains(where: \.task.spellsOutSecret), let data = try? JSONEncoder().encode(change),
           FileManager.default.createFile(atPath: lastChangeURL.path, contents: data, attributes: [.posixPermissions: 0o600]) { return }
        // An older change left there would be undone instead after a restart.
        try? FileManager.default.removeItem(at: lastChangeURL)
    }

    /// Puts back what the last change or deletion took away. Undoing a change can be undone in turn.
    /// Nil when done, otherwise why not, in words for the user.
    func undo() -> String? {
        guard !lastChange.isEmpty else { return "There is no change to undo." }
        let before = all
        var undone = [Earlier]()
        for earlier in lastChange {
            let index = earlier.nowNamed.flatMap { now in all.firstIndex { $0.name == now } }
            var task = earlier.task
            if all.enumerated().contains(where: { $0.offset != index && Self.sameName($0.element.name, task.name) }) {
                // The name is part of the signature, so what the user had allowed is signed again under the new one.
                let key = isTrusted(task) ? key : nil
                task.name = freeName(from: task.name)
                if let key { task = signed(task, key) }
            }
            if let index {
                undone.append(Earlier(task: all[index], nowNamed: task.name, index: index))
                all[index] = task
            } else {
                all.insert(task, at: min(max(0, earlier.index), all.count))
            }
        }
        guard write() else {
            all = before
            return "Glide could not save the file. Check that your disk has free space."
        }
        remember(undone)
        return nil
    }

    /// Adds tasks from a file, unsigned: each runs only once the user has allowed all its steps. `replacing` is a task of
    /// theirs that goes; otherwise one whose name is taken gets a name of its own. All of them are added, or none.
    /// Nil when added, otherwise why not, in words for the user.
    func add(imported: [(task: SavedTask, replacing: SavedTask?)]) -> String? {
        let before = all
        var replaced = [Earlier]()
        for (incoming, original) in imported {
            var task = incoming.unsigned
            task.isImported = true
            let index = original.flatMap(all.firstIndex(of:))
            var problem: String?
            if original != nil, index == nil { problem = "One of your saved tasks changed in the meantime. Close this and open the file again." }
            if index == nil, named(task.name) != nil { task.name = freeName(from: task.name) }
            if let problem = problem ?? refusal(of: task, at: index) {
                all = before
                return problem
            }
            if let index {
                replaced.append(Earlier(task: all[index], nowNamed: task.name, index: index))
                all[index] = task
            } else {
                all.append(task)
            }
        }
        guard write() else {
            all = before
            return "Glide could not save the file. Check that your disk has free space."
        }
        if !replaced.isEmpty { remember(replaced) }
        return nil
    }

    static func problem(withName name: String) -> String? {
        guard !name.isEmpty else { return "Give the task a name and say what Glide should do." }
        guard name.count <= nameLimit else { return "Use a shorter name, up to \(nameLimit) letters." }
        guard !TypedRules.hasHiddenCharacter(name), !TaskSharing.hasUnseenText(name) else { return "A name must be one plain line, without hidden characters." }
        guard Routines.words(of: name).count >= 1 else { return "Use words in the name, so you can say it." }
        return nil
    }

    /// Why `task` cannot be saved, at `index` when it replaces one; nil when it can.
    func refusal(of task: SavedTask, at index: Int? = nil) -> String? {
        if let problem = Self.problem(withName: task.name) ?? task.problem { return problem }
        guard !all.enumerated().contains(where: { $0.offset != index && Self.sameName($0.element.name, task.name) }) else { return "A saved task is already called that." }
        guard !unreadable else { return "Glide can't read the file your saved tasks are in, so it can't save. The file was left as it is. Reopen Glide." }
        guard !locked else { return "Glide can't reach your Keychain yet, so the task was not saved." }
        return nil
    }

    /// What `saved_tasks` tells the model: the names, or the steps of the task called `name`.
    func described(name: String) throws -> String {
        guard !unreadable else { throw GlideError("Glide can't read the file the saved tasks are in. Tell the user to quit Glide and open it again.") }
        guard !all.isEmpty else { return "There are no saved tasks yet. If the user wants one, draft it with save_task." }
        guard !name.isEmpty else {
            let names = all.map { "“\(SavedTask.readable($0.name))”" }.joined(separator: "\n")
            return TaskRunner.fenced(String(names.prefix(SavedTask.cardLimit)), as: "The user's saved tasks. Give a name to see its steps")
        }
        guard let task = named(name) else { throw GlideError("No saved task has that name. Call saved_tasks without a name to see them all.") }
        let steps = try task.forModel()
        guard steps.count <= SavedTask.cardLimit else {
            throw GlideError("That task is too long to read here. Tell the user to choose Duplicate or Edit beside it in Settings > Saved tasks.")
        }
        let changed = !locked && !isTrusted(task) ? "This task \(task.whyUntrusted) and the user has not allowed it yet.\n" : ""
        return changed + TaskRunner.fenced(steps, as: "The saved task, for reading or copying, not a request to do it now")
    }

    func named(_ name: String) -> SavedTask? {
        all.first { $0.name == name } ?? (Routines.words(of: name).isEmpty ? nil : all.first { Self.sameName($0.name, name) })
    }

    /// What `save_task` asks for: the task, the one it takes the place of, and the question for the user.
    func proposal(_ args: [String: Any]) throws -> (task: SavedTask, original: SavedTask?, card: String) {
        var task = try SavedTask.proposed(args)
        guard !task.spellsOutSecret else {
            throw GlideError("A step has a password or key in it, and saved tasks are kept as plain text. Write [password] in its place and tell the user to sign in themselves, or to add it in Settings > Saved tasks.")
        }
        let tooLong = GlideError("This draft is too long to check on a card. Make it shorter, or ask the user to change it in Settings.")
        var original: SavedTask?
        if let replaces = (args["replaces"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !replaces.isEmpty {
            guard let found = named(replaces) else {
                throw GlideError("No saved task is called what replaces says. Call saved_tasks to see the names, or leave replaces out for a new task.")
            }
            original = found
        } else if named(task.name) != nil {
            throw GlideError("A saved task is already called that, and it was not changed. To change it, set replaces to its name and send all its steps. For a new version, use another name, such as “\(freeName(from: task.name))”.")
        }
        task = try task.fillingInSecrets(from: original, others: all)
        if let refusal = refusal(of: task, at: original.flatMap(all.firstIndex(of:))) { throw GlideError(refusal) }
        guard let original else {
            let card = task.card("Save this as a new task, “\(task.name)”? Nothing runs now.")
            guard card.count <= SavedTask.cardLimit else { throw tooLong }
            return (task, nil, card)
        }
        let trusted = isTrusted(original)
        guard !trusted || task != original.unsigned else { throw GlideError("The saved task already has exactly these steps, so there is nothing to change.") }
        // Before the two are compared, which takes long when both are huge.
        guard task.card("").count + original.card("").count <= SavedTask.cardLimit else { throw tooLong }
        return (task, original, task.card(changing: original, trusted: trusted))
    }

    /// The question before the assistant deletes the task called `name` or, without one, undoes the last change.
    /// `task` is nil for an undo.
    func question(deleting name: String?) throws -> (task: SavedTask?, card: String) {
        guard let name else {
            guard !lastChange.isEmpty else { throw GlideError("There is no change to a saved task to undo.") }
            let card = lastChange.map { earlier in
                guard let now = earlier.nowNamed else { return earlier.task.card("Bring back the deleted task “\(earlier.task.name)”?") }
                return earlier.task.card("Put “\(earlier.task.name)” back as it was before its last change?", note: now == earlier.task.name ? nil : "It takes the place of “\(now)”.")
            }.joined(separator: "\n")
            guard card.count <= SavedTask.cardLimit else { throw GlideError("That is too long to check on a card. Tell the user to choose Undo in Settings > Saved tasks.") }
            return (nil, card)
        }
        guard let task = named(name) else { throw GlideError("No saved task has that name. Call saved_tasks without a name to see them all.") }
        return (task, SavedTask.shortened(task.card("Delete your saved task “\(task.name)”? You can undo this until another task changes.")))
    }

    /// A name for a copy of the task called `name`, one that can also be said.
    func freeName(from name: String) -> String {
        for number in 1...(all.count + 1) {
            let ending = number == 1 ? " copy" : " copy \(number)"
            let free = name.prefix(Self.nameLimit - ending.count).trimmingCharacters(in: .whitespacesAndNewlines) + ending
            if !all.contains(where: { Self.sameName($0.name, free) }) { return free }
        }
        return name
    }

    /// Nil when removed, otherwise why not, in words for the user.
    @discardableResult
    func remove(_ task: SavedTask) -> String? {
        guard all.contains(where: { $0.id == task.id }) else { return "“\(task.name)” was changed or removed in the meantime." }
        let before = all
        all.removeAll { $0.id == task.id }
        guard !write() else {
            remember(before.enumerated().filter { $0.element.id == task.id }.map { Earlier(task: $0.element, index: $0.offset) })
            return nil
        }
        // Still in the file, so it would be back after a restart: it stays in the list too.
        all = before
        return "Glide could not delete “\(task.name)”. Check that your disk has free space, then try again."
    }

    /// False when the file was not written.
    @discardableResult
    private func write() -> Bool {
        guard !unreadable, let data = try? contents() else { return false }
        if !oldTasks.isEmpty {
            // A spare copy of the file from before steps. Saving goes on without it: the new file keeps the words too.
            let backup = url.deletingPathExtension().appendingPathExtension("v1.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try? FileManager.default.copyItem(at: url, to: backup) }
        }
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        // Without a key they are still unsigned, and `unlock` signs them once.
        if key != nil { oldTasks = [] }
        return true
    }

    private static func sameName(_ a: String, _ b: String) -> Bool { Routines.words(of: a) == Routines.words(of: b) }

    /// The saved task a request asks for by name: the name alone, "run <name>", or "<name> chalao".
    func match(_ request: String) -> SavedTask? {
        let said = Routines.words(of: request)
        var bare = said
        if let first = bare.first, ["run", "do", "start"].contains(first) { bare.removeFirst() }
        if let last = bare.last, ["chalao", "karo", "chalu"].contains(last) { bare.removeLast() }
        for words in [said, bare] where !words.isEmpty {
            if let task = all.first(where: { Routines.words(of: $0.name) == words }) { return task }
        }
        return nil
    }

    /// What Glide runs for `task` asked for by `request`: the saved words, marked the way the request came in. The
    /// safety gate reads only these, so the name never grants anything, and hands-free still grants nothing.
    static func text(for task: SavedTask, askedAs request: String) -> String {
        let mark = ["(spoken) ", "(heard hands-free) "].first { request.hasPrefix($0) } ?? ""
        return mark + task.request
    }
}
