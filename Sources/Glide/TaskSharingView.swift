import AppKit
import SwiftUI

@MainActor extension TaskSheets {
    /// Asks first when a step holds what looks like a key or password.
    func export(_ tasks: [SavedTask]) {
        guard !isSharing else { return }
        isSharing = true
        Task {
            // Off the main thread: a long script takes a while to scan.
            let secret = await Task.detached { TaskSharing.withSecrets(tasks) }.value
            isSharing = false
            if secret.isEmpty { write(tasks) } else { withSecrets = Export(tasks: tasks, names: secret) }
        }
    }

    func write(_ tasks: [SavedTask]) {
        guard !isSharing else { return }
        isSharing = true
        Task {
            defer { isSharing = false }
            do {
                let data = try await Task.detached { try TaskSharing.data(for: tasks) }.value
                let panel = NSSavePanel()
                panel.allowedContentTypes = [TaskSharing.type]
                panel.nameFieldStringValue = "\(TaskSharing.fileName(for: tasks)).\(TaskSharing.fileExtension)"
                panel.message = "Anyone who gets this file can read every step in it. Check for passwords and private names first."
                panel.prompt = "Export"
                // Not `runModal`: inside a task it would hold back everything else that waits for the main thread.
                guard await panel.begin() == .OK, let url = panel.url else { return }
                let written = await SavedSpeech.firstAnswer(within: 30) { (finish: @escaping @Sendable (Result<Void, Error>) -> Void) in
                    Task.detached { finish(Result { try data.write(to: url, options: .atomic) }) }
                    return {}
                }
                guard let written else { throw GlideError("The disk you chose does not answer. Export to this Mac instead.") }
                try written.get()
            } catch {
                problem = Problem(title: "The tasks were not exported", text: error.localizedDescription)
            }
        }
    }

    func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [TaskSharing.type]
        panel.message = "Choose a file of Glide tasks. You see every step before anything is added."
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url)
    }

    func read(_ url: URL) {
        guard !isSharing else { return NSSound.beep() }
        isSharing = true
        Task {
            let found = await SavedSpeech.firstAnswer(within: 40) { (finish: @escaping @Sendable (Result<[TaskSharing.Incoming], Error>) -> Void) in
                Task.detached { finish(Result { try TaskSharing.read(url) }) }
                return {}
            }
            isSharing = false
            switch found {
            case .success(let tasks): incoming = Received(file: url.lastPathComponent, tasks: tasks)
            case .failure(let error): problem = Problem(title: "Nothing was imported", text: error.localizedDescription)
            case nil: problem = Problem(title: "Nothing was imported", text: "The disk that file is on does not answer. Copy the file to this Mac, then try again.")
            }
        }
    }
}

/// The row that sends all tasks to a file or adds the ones from a file.
struct TaskSharingRow: View {
    @ObservedObject var store: SavedTasks
    @ObservedObject var sheets: TaskSheets

    var body: some View {
        SettingsRow("Share tasks", detail: "As a file, to send to someone or to add theirs.",
                    more: "**Export all…** puts every task in one file; the arrow beside a task exports only that one. Passwords and keys Glide recognises are left out.\n\n**Import…** shows every step of the tasks in a file before you add them, and Glide asks you to allow each task before its first run. You can also drop a file here.",
                    detailLines: 2) {
            HStack(spacing: DS.Space.s) {
                BusyButton("Import…", busy: sheets.isSharing) { sheets.chooseImport() }
                Button("Export all…") { sheets.export(store.all) }
                    .disabled(store.all.isEmpty || sheets.isSharing)
                    .help(store.all.isEmpty ? "There are no tasks to export yet." : "")
            }
        }
    }
}

/// What is in a file of tasks, for the user to read and pick from.
struct TaskImportSheet: View {
    enum Choice: Hashable { case add, replace, skip }

    let store: SavedTasks
    let received: TaskSheets.Received
    var height = TaskEditor.size.height
    @State private var choices: [UUID: Choice] = [:]
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var picked: [TaskSharing.Incoming] { received.tasks.filter { choice(for: $0) != .skip } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Space.xl) {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text("Import tasks").font(DS.Font.title).foregroundStyle(DS.text).accessibilityAddTraits(.isHeader)
                        Text("From \(SavedTask.readable(received.file))").font(DS.Font.label).foregroundStyle(DS.secondary)
                            .lineLimit(1).truncationMode(.middle).help(received.file)
                    }
                    .padding(.horizontal, DS.Space.m)
                    Label("Add only what you understand and trust. Glide shows you every step again and asks before a task runs for the first time.", systemImage: "exclamationmark.triangle.fill")
                        .font(DS.Font.label).foregroundStyle(DS.warn)
                        .padding(DS.Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DS.warnFill, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    ForEach(received.tasks) { card(for: $0) }
                }
                .padding(DS.Space.xl)
            }
            .overlayScrollbar()
            Rectangle().fill(DS.stroke).frame(height: 1)
            HStack(spacing: DS.Space.s) {
                Text(problem ?? " ").font(DS.Font.caption).foregroundStyle(DS.error).lineLimit(2)
                    .help(problem ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(picked.count == 1 ? "Add 1 task" : "Add \(picked.count) tasks", action: add)
                    .buttonStyle(.glidePrimary(minWidth: 112))
                    .disabled(picked.isEmpty)
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 56)
        }
        .buttonStyle(.glideSecondary)
        .frame(width: TaskEditor.size.width, height: height)
        .background(DS.window)
        .onChange(of: problem) { if let problem { StateAnnouncer.post(problem) } }
        .onChange(of: choices) { problem = nil }
    }

    private func choice(for incoming: TaskSharing.Incoming) -> Choice {
        incoming.refusal != nil ? .skip : choices[incoming.id] ?? .add
    }

    private func card(for incoming: TaskSharing.Incoming) -> some View {
        let task = incoming.task, isTaken = store.named(task.name) != nil
        return SettingsCard {
            SettingsRow(task.name, detail: incoming.refusal != nil ? "This task can't be added." : isTaken ? "You already have a task with this name." : task.steps.count == 1 ? "1 step" : "\(task.steps.count) steps") {
                Picker("What to do with \(task.name)", selection: Binding(get: { choice(for: incoming) }, set: { choices[incoming.id] = $0 })) {
                    Text(isTaken ? "Keep both" : "Add").tag(Choice.add)
                    if isTaken { Text("Replace mine").tag(Choice.replace) }
                    Text("Don't add").tag(Choice.skip)
                }
                .menuWidth(140)
                .disabled(incoming.refusal != nil)
            }
            if incoming.refusal != nil || !incoming.warnings.isEmpty {
                CardDivider()
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    if let refusal = incoming.refusal {
                        Label(refusal, systemImage: "xmark.octagon.fill").foregroundStyle(DS.error)
                    }
                    ForEach(incoming.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(DS.warn) }
                }
                .font(DS.Font.label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(DS.Space.m)
            }
            CardDivider()
            VStack(alignment: .leading, spacing: DS.Space.s) {
                ForEach(Array(Self.shown(task).enumerated()), id: \.offset) { index, text in
                    Text(text)
                        .font(task.steps[index].kind == .command ? .system(size: 12, design: .monospaced) : DS.Font.label)
                        .foregroundStyle(DS.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if Self.isCut(task) {
                    Text("This task is too long to show in full. Choose Edit after adding it to read all of it.")
                        .font(DS.Font.label).foregroundStyle(DS.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.m)
        }
    }

    /// Characters of one task that are drawn; more would hold up the window.
    private static let drawn = 10_000

    private static func isCut(_ task: SavedTask) -> Bool { task.steps.reduce(0) { $0 + $1.described.count } > drawn }

    /// The steps in words, as far as there is room for them.
    private static func shown(_ task: SavedTask) -> [String] {
        var room = drawn, lines = [String]()
        for (index, step) in task.steps.enumerated() where room > 0 {
            let text = step.described
            lines.append("\(index + 1). " + SavedTask.readable(String(text.prefix(room))) + (text.count > room ? "…" : ""))
            room -= text.count
        }
        return lines
    }

    private func add() {
        problem = store.add(imported: picked.map { ($0.task, choice(for: $0) == .replace ? store.named($0.task.name) : nil) })
        if problem == nil { dismiss() }
    }
}
