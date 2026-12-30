import Foundation
import Testing
@testable import Glide

/// Real commands that end by themselves within a minute, should a run die before it ends them.
struct CommandLedgerTests {
    private let ledger = CommandLedger(folder: TestSetup.workdir().appendingPathComponent("commands"))

    private var noted: [UUID: CommandLedger.Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ledger.folder.path)) ?? []
        return names.reduce(into: [:]) { found, name in
            guard let id = UUID(uuidString: (name as NSString).deletingPathExtension),
                  let data = try? Data(contentsOf: ledger.folder.appendingPathComponent(name)) else { return }
            found[id] = try? JSONDecoder().decode(CommandLedger.Entry.self, from: data)
        }
    }

    /// Changes the note of the only command, as time and a crash would.
    private func change(_ edit: (inout [String: Any]) -> Void) throws {
        let file = ledger.folder.appendingPathComponent("\(try #require(noted.keys.first).uuidString).json")
        var note = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        edit(&note)
        try JSONSerialization.data(withJSONObject: note).write(to: file)
    }

    private func ownerIsGone(_ note: inout [String: Any]) { note["ownerStarted"] = 1 }

    private func start(_ command: String, leftovers: TaskRunner.Leftovers = .stay, outputCap: UInt64 = 1_000_000) -> Task<TaskRunner.Finished, Never> {
        let commands = TaskRunner.Commands(ledger: ledger)
        return Task { await TaskRunner.execute("/bin/zsh", ["-c", command], in: "/", seconds: 60, outputCap: outputCap, commands: commands, leftovers: leftovers) }
    }

    @Test func theNextLaunchEndsWhatACrashLeftBehind() async throws {
        let task = start("sleep 60 & sleep 60")
        #expect(await TestSetup.until(20) { !noted.isEmpty })
        let entry = try #require(noted.values.first)
        await ledger.cleanUp()
        #expect(killpg(entry.pid, 0) == 0 && noted.count == 1, "the Glide that started it still runs")
        try change(ownerIsGone)
        await ledger.cleanUp()
        #expect(await TestSetup.until(5) { killpg(entry.pid, 0) != 0 })
        #expect(noted.isEmpty && !FileManager.default.fileExists(atPath: entry.log))
        _ = await task.value
    }

    /// `server &`: the shell is gone, and only its log tells whose the server is.
    @Test func aServerWhoseShellEndedIsEndedToo() async throws {
        let task = start("sleep 60 &", leftovers: .follow)
        #expect(await TestSetup.until(20) { noted.values.contains { CommandLedger.startTime(of: $0.pid) == nil } })
        let entry = try #require(noted.values.first)
        #expect(killpg(entry.pid, 0) == 0)
        try change(ownerIsGone)
        await ledger.cleanUp()
        #expect(await TestSetup.until(5) { killpg(entry.pid, 0) != 0 })
        _ = await task.value
    }

    @Test func aProcessThatOnlyHasTheSameIdIsLeftAlone() async throws {
        let task = start("sleep 60")
        #expect(await TestSetup.until(20) { !noted.isEmpty })
        let entry = try #require(noted.values.first)
        try change {
            ownerIsGone(&$0)
            $0["started"] = 1
        }
        await ledger.cleanUp()
        #expect(killpg(entry.pid, 0) == 0 && noted.isEmpty)
        task.cancel()
        _ = await task.value
    }

    @Test func whatASavedTaskLeavesBehindStillHasAnOutputLimit() async throws {
        let finished = await start("(for i in {1..600}; do printf '%01000d' 0; sleep 0.05; done) &", outputCap: 20_000).value
        #expect(finished.status == 0 && !finished.printedTooMuch)
        let entry = try #require(noted.values.first)
        #expect(entry.stays && FileManager.default.fileExists(atPath: entry.log))
        #expect(await TestSetup.until(15) { killpg(entry.pid, 0) != 0 && noted.isEmpty })
        #expect(!FileManager.default.fileExists(atPath: entry.log))
    }

    /// It may go on without Glide, so the next launch only takes over its limit.
    @Test func theNextLaunchLeavesABackgroundProgramOfASavedTaskRunning() async throws {
        _ = await start("sleep 5 &").value
        let entry = try #require(noted.values.first)
        try change(ownerIsGone)
        await ledger.cleanUp()
        #expect(killpg(entry.pid, 0) == 0)
        #expect(await TestSetup.until(15) { noted.isEmpty && !FileManager.default.fileExists(atPath: entry.log) })
    }

    @Test func aFinishedCommandLeavesNoNote() async {
        #expect(await start("true").value.status == 0)
        #expect(noted.isEmpty)
    }

    @Test func onlyTheHomesOfDeadTestRunsAreRemoved() throws {
        let folder = TestSetup.workdir()
        let mine = folder.appendingPathComponent("glide-test-home-\(getpid())"), dead = folder.appendingPathComponent("glide-test-home-999999")
        let other = folder.appendingPathComponent("notes-999999")
        for home in [mine, dead, other] { try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true) }
        Journal.removeTemporaryHomes(in: folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == [mine.lastPathComponent, other.lastPathComponent])
        #expect(!Journal.home.path.hasSuffix("/.glide") && Diagnostics.folder.path.hasPrefix(Journal.home.path))
        #expect(CommandJobs.logFolder.path.hasPrefix(Journal.home.path) && UpdateLog.file.path.hasPrefix(Journal.home.path))
    }
}
