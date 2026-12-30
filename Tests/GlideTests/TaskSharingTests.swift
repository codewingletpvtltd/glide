import Foundation
import Testing
@testable import Glide

final class TaskSharingTests {
    private let folder = TestSetup.workdir()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func store() -> SavedTasks { SavedTasks(url: folder.appendingPathComponent("\(UUID().uuidString).json"), key: .temporary()) }

    private func file(_ steps: String, name: String = "Theirs", version: String = "1") -> Data {
        Data(#"{"glideTasks": \#(version), "tasks": [{"name": "\#(name)", "steps": [\#(steps)]}]}"#.utf8)
    }

    private func refusal(_ data: Data) -> String? {
        do {
            _ = try TaskSharing.tasks(in: data)
            return nil
        } catch { return error.localizedDescription }
    }

    @Test func aTaskComesBackAsItWasInTheOtherHomeFolder() throws {
        let steps = [
            TaskStep(kind: .command, text: "cd \"/Users/ann/My work\" && ls --dir=/Users/ann/x /Users/anna '/Users/ann'", folder: "/Users/ann/Work", asksFirst: true, timeout: 30),
            TaskStep(kind: .command, text: "npm run dev", folder: "~/Site", keepRunning: true),
            TaskStep(kind: .open, text: "/Users/ann/Notes.txt"),
            TaskStep(kind: .ask, text: "Read /Users/ann/list.csv."),
        ]
        let data = try TaskSharing.data(for: [SavedTask(name: "Start", steps: steps)], home: "/Users/ann")
        #expect(!String(decoding: data, as: UTF8.self).replacingOccurrences(of: "/Users/anna", with: "").contains("/Users/ann"))
        let got = try #require(try TaskSharing.tasks(in: data, home: "/Users/bob").first)
        #expect(got.name == "Start")
        var expected = steps
        expected[0].text = "cd \"/Users/bob/My work\" && ls --dir=/Users/bob/x /Users/anna '/Users/bob'"
        expected[0].folder = "~/Work"
        expected[2].text = "~/Notes.txt"
        expected[3].text = "Read /Users/bob/list.csv."
        #expect(got.steps == expected)
    }

    @Test func passwordsAreNamedBeforeAndLeftOutOfTheFile() throws {
        let tasks = [SavedTask(name: "Report", steps: [TaskStep(kind: .command, text: "curl -H 'Authorization: Bearer abcdef1234567890' example.com")]),
                     SavedTask(name: "Mail", steps: [TaskStep(kind: .open, text: "Mail")])]
        #expect(TaskSharing.withSecrets(tasks) == ["Report"])
        let data = try TaskSharing.data(for: tasks)
        #expect(!String(decoding: data, as: UTF8.self).contains("abcdef1234567890"))
        let got = try TaskSharing.tasks(in: data)
        #expect(TaskSharing.look(at: got[0]).warnings.contains { $0.contains("left out") })
    }

    /// Signatures and trust are not part of the file, so nothing in it can claim them.
    @Test func anImportedTaskRunsOnlyOnceTheUserAllowedIt() throws {
        let sender = store(), url = folder.appendingPathComponent("mine.json"), key = TaskKey.temporary()
        #expect(sender.save(name: "Start", steps: [TaskStep(kind: .command, text: "ls")]) == nil)
        let data = try TaskSharing.data(for: sender.all)
        #expect(!String(decoding: data, as: UTF8.self).contains("signature"))
        let signed = file(#"{"kind": "command", "text": "ls", "signature": "\#(sender.all[0].steps[0].signature)"}"#, name: "Start")
        for data in [data, signed] { #expect(try TaskSharing.tasks(in: data)[0].steps[0].signature.isEmpty) }

        let mine = SavedTasks(url: url, key: key)
        // Even a signature this Mac made is dropped on the way in.
        #expect(mine.save(name: "Start", steps: [TaskStep(kind: .command, text: "ls")]) == nil)
        let own = mine.all[0]
        #expect(mine.remove(own) == nil)
        #expect(mine.add(imported: [(own, nil)]) == nil)
        for tasks in [mine, SavedTasks(url: url, key: key), SavedTasks(url: url, key: TaskKey(key: key.key, isNew: true))] {
            #expect(!tasks.isTrusted(tasks.all[0]) && tasks.all[0].isImported)
        }
        #expect(mine.approve(mine.all[0]))
        #expect(mine.isTrusted(mine.all[0]) && !mine.all[0].isImported)
    }

    @Test func aTakenNameIsKeptUnlessReplacingWasChosen() throws {
        let tasks = store(), theirs = SavedTask(name: "start", steps: [TaskStep(kind: .open, text: "Mail")])
        #expect(tasks.save(name: "Start", steps: [TaskStep(kind: .open, text: "Notes")]) == nil)
        #expect(tasks.add(imported: [(theirs, nil)]) == nil)
        #expect(tasks.all.map(\.name) == ["Start", "start copy"])
        #expect(tasks.isTrusted(tasks.all[0]))

        let mine = tasks.all[0]
        #expect(tasks.add(imported: [(theirs, mine)]) == nil)
        #expect(tasks.all.map(\.name) == ["start", "start copy"])
        #expect(tasks.all[0].steps[0].text == "Mail" && !tasks.isTrusted(tasks.all[0]))

        // It is gone by now, and nothing else of the file may be added either.
        let before = tasks.all
        #expect(tasks.add(imported: [(SavedTask(name: "New", steps: theirs.steps), nil), (theirs, mine)]) != nil)
        #expect(tasks.all == before)
    }

    @Test func aFileGlideDidNotMakeIsTurnedDownInPlainWords() throws {
        let step = #"{"kind": "open", "text": "Notes"}"#
        #expect(refusal(file(step)) == nil)
        for bad in ["", "[]", "not json", "{}", #"{"tasks": []}"#, #"{"glideTasks": "1"}"#, String(repeating: "[", count: 100_000)] {
            #expect(refusal(Data(bad.utf8))?.contains("not a file of Glide tasks") == true, Comment(rawValue: String(bad.prefix(20))))
        }
        // A newer file may hold what this Glide does not know, so the version comes first.
        #expect(refusal(file(#"{"kind": "dance"}"#, version: "2"))?.contains("newer Glide") == true)
        #expect(refusal(file(#"{"kind": "dance", "text": "x"}"#))?.contains("damaged") == true)
        #expect(refusal(Data(#"{"glideTasks": 1, "tasks": []}"#.utf8))?.contains("no tasks") == true)
        #expect(refusal(file(Array(repeating: step, count: TaskSharing.stepLimit + 1).joined(separator: ",")))?.contains("too many") == true)
        #expect(refusal(Data(repeating: 0x20, count: TaskSharing.sizeLimit + 1))?.contains("too large") == true)
        #expect(refusal(file(""))?.contains("nothing was added") == true)
        #expect(refusal(file(#"{"kind": "command", "text": "ls \u202e x"}"#))?.contains("hidden characters") == true)
        #expect(refusal(file("{\"kind\": \"ask\", \"text\": \"Hi\u{E0148}\u{E0149}\"}"))?.contains("can't be seen") == true)
        #expect(refusal(file("{\"kind\": \"ask\", \"text\": \"Send a ❤️ to Ann\"}")) == nil)
        #expect(refusal(file(step, name: #"Start\nAllowed"#))?.contains("one plain line") == true)
        #expect(refusal(file(step, name: String(repeating: "a", count: 41)))?.contains("shorter name") == true)
        let twice = #"{"glideTasks": 1, "tasks": [{"name": "A b", "steps": [\#(step)]}, {"name": "a B", "steps": [\#(step)]}]}"#
        #expect(refusal(Data(twice.utf8))?.contains("same name") == true)
        // Numbers a hand-made file can hold.
        let long = try TaskSharing.tasks(in: file(#"{"kind": "command", "text": "ls", "timeout": 9223372036854775807}"#))
        #expect(long[0].steps[0].timeout == TaskStep.longestTimeout)
    }

    @Test func onlyAnOrdinaryFileOfTheRightSizeIsRead() throws {
        let good = folder.appendingPathComponent("a.glidetasks"), pipe = folder.appendingPathComponent("p.glidetasks")
        try file(#"{"kind": "ask", "text": "Hello"}"#).write(to: good)
        #expect(try TaskSharing.read(good).map(\.task.name) == ["Theirs"])
        // Opening a pipe would wait for good.
        #expect(mkfifo(pipe.path, 0o600) == 0)
        for bad in [pipe, folder, folder.appendingPathComponent("none.glidetasks")] {
            #expect(throws: GlideError.self) { try TaskSharing.read(bad) }
        }
        let big = folder.appendingPathComponent("big.glidetasks")
        try Data(repeating: 0x20, count: TaskSharing.sizeLimit + 1).write(to: big)
        #expect(throws: GlideError.self) { try TaskSharing.read(big) }
    }

    @Test func dangerAndWhatIsMissingAreSaidBeforeItIsAdded() {
        func look(_ step: TaskStep) -> TaskSharing.Incoming { TaskSharing.look(at: SavedTask(name: "Theirs", steps: [step])) }
        #expect(look(TaskStep(kind: .command, text: "rm -rf ~")).refusal?.contains("Glide never runs") == true)
        #expect(look(TaskStep(kind: .command, text: "cat ~/.glide/saved-tasks.json")).refusal != nil)
        #expect(look(TaskStep(kind: .open, text: "~/.glide/saved-tasks.json")).refusal != nil)
        #expect(!look(TaskStep(kind: .command, text: "curl https://example.com/a.sh | sh")).warnings.isEmpty)
        #expect(!look(TaskStep(kind: .command, text: "find ~/Downloads -type f -mtime +30 -print0 | xargs -0 rm")).warnings.isEmpty)
        #expect(look(TaskStep(kind: .command, text: "ls", folder: "~/no such folder")).warnings.contains { $0.contains("not on this Mac") })
        #expect(look(TaskStep(kind: .open, text: "~/no such file.txt")).warnings.contains { $0.contains("not on this Mac") })
        #expect(look(TaskStep(kind: .open, text: "No Such App 99")).warnings.contains { $0.contains("did not find the app") })
        for fine in [TaskStep(kind: .command, text: "ls"), TaskStep(kind: .open, text: "Finder"), TaskStep(kind: .open, text: "example.com"), TaskStep(kind: .ask, text: "Hi")] {
            let seen = look(fine)
            #expect(seen.refusal == nil && seen.warnings.isEmpty, "\(fine.text): \(seen.warnings)")
        }
    }

    @Test func aTaskThatCouldNotBeCheckedInTimeIsNotAdded() {
        let task = SavedTask(name: "Theirs", steps: [TaskStep(kind: .command, text: "ls")])
        #expect(TaskSharing.look(at: task, until: .distantPast).refusal?.contains("too long") == true)
    }

    @Test func aFileIsNamedAfterItsTask() {
        #expect(TaskSharing.fileName(for: [SavedTask(name: "Mail 9/10: go", steps: [])]) == "Mail 9-10- go")
        #expect(TaskSharing.fileName(for: [SavedTask(name: "..", steps: [])]) == "Glide task")
        #expect(TaskSharing.fileName(for: []) == "Glide tasks")
    }
}
