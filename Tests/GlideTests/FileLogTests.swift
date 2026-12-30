import Foundation
import Testing
@testable import Glide

private final class QuietDesktop: Desktop {
    func frame() async throws -> Data { Data() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { Data() }
    func perform(_ action: Action) async throws {}
    func settle() async {}
    func context() async -> String { "" }
}

private final class Cards: Presenter {
    var asked: [String] = []
    var answer = ConfirmAnswer.no
    var canHandOver: Bool { true }
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer {
        asked.append(summary)
        return answer
    }
    func handOver(_ what: String, seconds: Double) async -> HandOver { .done }
}

/// In a folder of its own, with a folder in it standing in for the Trash.
struct FileLogTests {
    private final class Place {
        let root: String
        let log: FileLog
        var open: String { root + "/Documents" }
        var trash: String { root + "/bin" }
        var folders: [String] { [open] }

        init(seconds: Double = 10, delay: UInt32 = 0, mostKept: Int = FileLog.mostKept) throws {
            let dir = TestSetup.workdir()
            root = try #require(RealPath.of(dir.path))
            for name in ["Documents", "bin"] { try FileManager.default.createDirectory(atPath: root + "/" + name, withIntermediateDirectories: true) }
            let bin = root + "/bin"
            log = FileLog(url: URL(fileURLWithPath: root + "/files.json"), seconds: seconds, mostKept: mostKept) { url in
                usleep(delay)
                let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: to)
                return to
            }
        }
        deinit { try? FileManager.default.removeItem(atPath: root) }

        @discardableResult
        func make(_ name: String, _ words: String = "text") throws -> String {
            let path = open + "/" + name
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try words.write(toFile: path, atomically: true, encoding: .utf8)
            return path
        }
        func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
        /// As after a restart.
        func reopened() -> FileLog { FileLog(url: URL(fileURLWithPath: root + "/files.json")) { _ in throw GlideError("not in this test") } }
    }

    @Test func aTrashedFileComesBackAlsoAfterARestart() async throws {
        let place = try Place()
        let path = try place.make("Taxes/2026.pdf")
        place.log.begin(request: "(spoken) clean up, my password is hunter2")
        try await place.log.trash(path, folders: place.folders)
        #expect(!place.has(path))
        let log = place.reopened()
        let group = try #require(try await log.recent().first)
        #expect(group.items.map(\.standing) == [.canPutBack])
        #expect(!group.request.contains("hunter2") && group.request.hasPrefix("clean up"))
        // The folder it was in is gone by now.
        try FileManager.default.removeItem(atPath: place.open + "/Taxes")
        try await log.putBack(group.items[0].id)
        #expect(place.read(path) == "text")
        #expect(try await log.recent().first?.items.map(\.standing) == [.back])
        await #expect(throws: GlideError.self) { try await log.putBack(group.items[0].id) }
        #expect(place.read(path) == "text")
    }

    @Test func aDiskThatDoesNotAnswerIsWaitedForOnceAndNotRead() async throws {
        let place = try Place()
        for name in ["a.txt", "b.txt"] { try await place.log.trash(try place.make(name), folders: place.folders) }
        var asked = 0
        let log = FileLog(url: URL(fileURLWithPath: place.root + "/files.json"), answers: { _ in
            asked += 1
            return false
        })
        let standings = try await log.recent().flatMap(\.items).map(\.standing)
        #expect(standings == [.unsure, .unsure] && asked == 1)
    }

    @Test func aListThatCouldNotBePutAsideIsNotWrittenOver() async throws {
        let place = try Place(), url = URL(fileURLWithPath: place.root + "/files.json"), newer = Data("from a newer Glide".utf8)
        try newer.write(to: url)
        let path = try place.make("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.root)
        await #expect(throws: GlideError.self) { try await place.log.trash(path, folders: place.folders) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.root)
        try await place.log.trash(path, folders: place.folders)
        #expect(try DamagedFile.copies(of: url).map { try Data(contentsOf: $0) } == [newer])
    }

    @Test func puttingBackNeverWritesOverAnotherFile()async throws {
        let place = try Place()
        let path = try place.make("report.pdf", "old")
        try await place.log.trash(path, folders: place.folders)
        try place.make("report.pdf", "new")
        let id = try #require(try await place.log.recent().first?.items.first?.id)
        try await place.log.putBack(id)
        #expect(place.read(path) == "new")
        #expect(place.read(place.open + "/report (put back).pdf") == "old")
    }

    @Test func aFileThatIsGoneOrReplacedIsNotOffered() async throws {
        let place = try Place()
        for name in ["a", "b"] { try await place.log.trash(try place.make(name), folders: place.folders) }
        let changes = try await place.log.recent()[0].items.map(\.change)
        try FileManager.default.removeItem(atPath: changes[0].to)
        // Moved away, so that the number of the file is not used again for the one that takes its name.
        try FileManager.default.moveItem(atPath: changes[1].to, toPath: place.root + "/elsewhere")
        try "another".write(toFile: changes[1].to, atomically: true, encoding: .utf8)
        #expect(try await place.log.recent()[0].items.map(\.standing) == [.gone, .replaced])
        await #expect(throws: GlideError.self) { try await place.log.putBack(changes[1].id) }
        #expect(!place.has(changes[1].from))
    }

    @Test func aMoveNeverWritesOverAFileAndComesBack() async throws {
        let place = try Place()
        let a = try place.make("a.txt", "mine")
        try place.make("Done/a.txt", "other")
        await #expect(throws: GlideError.self) { try await place.log.move(a, to: place.open + "/Done", folders: place.folders) }
        #expect(place.read(a) == "mine" && place.read(place.open + "/Done/a.txt") == "other")
        try await place.log.move(a, to: place.open + "/New/Deep", folders: place.folders)
        #expect(place.read(place.open + "/New/Deep/a.txt") == "mine")
        let items = try await place.log.recent()[0].items
        #expect(items.count == 1, "the refused one is not listed")
        try await place.log.putBack(items[0].id)
        #expect(place.read(a) == "mine")
    }

    /// The first of two moves can only be undone after the second, so it is not yet offered when the list is read.
    @MainActor @Test func putAllBackSaysWhyAFileThatBecameReadyStayed() async throws {
        let place = try Place()
        let from = place.open + "/From"
        try await place.log.move(try place.make("From/a.txt"), to: place.open + "/B", folders: place.folders)
        try await place.log.move(place.open + "/B/a.txt", to: place.open + "/C", folders: place.folders)
        try FileManager.default.removeItem(atPath: from)
        try FileManager.default.createSymbolicLink(atPath: from, withDestinationPath: place.trash)
        let items = try await place.log.recent()[0].items
        #expect(items.map(\.standing) == [.canPutBack, .gone])
        var problems: [UUID: String] = [:]
        await MovedFilesCard.putBack(items, from: place.log) { problems[$0] = $1 }
        #expect(Set(problems.keys) == [items[1].id])
    }

    @Test func onlyFilesInsideTheOpenFoldersAreTouched() async throws {
        let place = try Place()
        let fm = FileManager.default
        try "secret".write(toFile: place.root + "/outside.txt", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: place.open + "/way-out", withDestinationPath: place.root)
        try fm.createSymbolicLink(atPath: place.open + "/link.txt", withDestinationPath: place.root + "/outside.txt")
        let hidden = try place.make(".git/config")
        let file = try place.make("file")
        for path in [place.open, place.open + "/", place.open + "/../outside.txt", place.root + "/outside.txt", place.open + "/way-out/outside.txt", hidden,
                     place.open + "/missing", "file", ""] {
            await #expect(throws: GlideError.self, Comment(rawValue: path)) { try await place.log.trash(path, folders: place.folders) }
        }
        for folder in [place.root, place.open + "/way-out", place.open + "/way-out/new", place.open + "/.hidden", place.open, file] {
            await #expect(throws: (any Error).self, Comment(rawValue: folder)) { try await place.log.move(file, to: folder, folders: place.folders) }
        }
        #expect(place.has(file) && !place.has(place.root + "/new"))
        try place.make("Work/plan.txt")
        await #expect(throws: GlideError.self) { try await place.log.trash(place.open + "/Work", folders: place.folders + [place.open + "/Work"]) }
        // The link goes, and what it leads to stays.
        try await place.log.trash(place.open + "/link.txt", folders: place.folders)
        #expect(place.read(place.root + "/outside.txt") == "secret")
    }

    @Test func nothingMovesWhenItsPlaceCannotBeNoted() async throws {
        let place = try Place()
        let path = try place.make("a")
        try FileManager.default.createDirectory(atPath: place.root + "/files.json/x", withIntermediateDirectories: true)
        await #expect(throws: GlideError.self) { try await place.log.trash(path, folders: place.folders) }
        #expect(place.has(path))
    }

    @Test func aSlowDiskStopsTheCallAndStartsNothingLater() async throws {
        let place = try Place(seconds: 0.3, delay: 900_000)
        let paths = try ["a", "b", "c"].map { try place.make($0) }
        let start = Date()
        let call = try FilesTool(["do": "trash", "paths": paths])
        await #expect(throws: GlideError.self) { try await call.run(in: place.log, folders: place.folders) }
        await #expect(throws: GlideError.self) { try await place.log.trash(paths[1], folders: place.folders) }
        #expect(Date().timeIntervalSince(start) < 0.9)
        try await Task.sleep(for: .seconds(1.2))
        #expect(paths.map(place.has) == [false, true, true])
        #expect(try await place.log.recent()[0].items.map(\.standing) == [.canPutBack], "it did move in the end")
        place.log.forget()
        #expect(try await place.log.recent().isEmpty)
    }

    @Test func aCommandIsListedOnceForEachRequest() async throws {
        let place = try Place()
        place.log.begin(request: "one")
        place.log.ranCommand()
        place.log.ranCommand()
        place.log.begin(request: "two")
        place.log.ranCommand()
        let groups = try await place.log.recent()
        #expect(groups.map(\.request) == ["two", "one"] && groups.allSatisfy { $0.items.map(\.standing) == [.command] })
    }

    // MARK: The tool

    private func tools(_ place: Place, _ cards: Cards, request: String, unrestricted: Bool = false, outside: Bool = false) -> Tools {
        let gate = SafetyGate(askBeforeSending: { false }, ultraFree: { false }, unrestricted: { unrestricted }, blocksCodeApps: outside)
        gate.begin(request: request)
        let tools = Tools(desktop: QuietDesktop(), presenter: cards, gate: gate, elementControl: { false }, files: place.log)
        tools.openFolders = { place.folders }
        tools.usesFiles = { true }
        return tools
    }

    @Test func everyFileARequestMovedCanBePutBack() async throws {
        let place = try Place(mostKept: 3)
        place.log.begin(request: "older")
        try await place.log.trash(place.make("old"), folders: place.folders)
        place.log.begin(request: "clean up")
        for name in ["a", "b", "c"] { try await place.log.trash(place.make(name), folders: place.folders) }
        let d = try place.make("d")
        await #expect(throws: GlideError.self) { try await place.log.trash(d, folders: place.folders) }
        #expect(place.has(d))
        let kept = try await place.reopened().recent()
        #expect(kept.count == 1 && kept[0].items.count == 3)
        place.log.begin(request: "next")
        try await place.log.trash(d, folders: place.folders)
        #expect(!place.has(d))
    }

    @Test func manyFilesAtOnceAreAskedAboutOnce() async throws {
        let place = try Place(), cards = Cards()
        let paths = try (0...FilesTool.mostUnasked).map { try place.make("\($0)") }
        cards.answer = .yes
        _ = await tools(place, cards, request: "delete them").call(FilesTool.name, ["do": "trash", "paths": Array(paths.dropFirst())])
        #expect(cards.asked.isEmpty)
        for (i, path) in paths.enumerated() where !place.has(path) { try place.make("\(i)") }
        _ = await tools(place, cards, request: "delete them").call(FilesTool.name, ["do": "trash", "paths": paths])
        #expect(cards.asked.count == 1 && !paths.contains(where: place.has))
    }

    @Test func theTrashFollowsTheRuleForDeletes() async throws {
        let place = try Place(), cards = Cards()
        let paths = try ["a", "b"].map { try place.make($0) }
        func trash(_ tools: Tools, _ paths: [String]) async -> Bool {
            await tools.call(FilesTool.name, ["do": "trash", "paths": paths])["isError"] as? Bool != true
        }
        #expect(await !trash(tools(place, cards, request: "tidy my documents"), paths))
        #expect(cards.asked == ["Move 2 files to the Trash? You can put them back."])
        #expect(paths.allSatisfy(place.has), "the answer was no")
        #expect(await !trash(tools(place, cards, request: "(heard hands-free) delete a and b"), paths))
        #expect(cards.asked.count == 2)
        let deletes = tools(place, cards, request: "delete a and b")
        #expect(await trash(deletes, [paths[0]]))
        #expect(deletes.planner.riskTakenThisTurn, "it must not be repeated after a usage limit")
        #expect(await !trash(deletes, [paths[1]]), "the request allowed one")
        #expect(cards.asked.count == 3)
        #expect(await trash(tools(place, cards, request: "tidy my documents", unrestricted: true), [paths[1]]))
        #expect(cards.asked.count == 3)
        let c = try place.make("c")
        let moved = await tools(place, cards, request: "tidy").call(FilesTool.name, ["do": "move", "paths": [c, place.open + "/no"], "to": place.open + "/Old"])
        #expect(moved["isError"] as? Bool != true && place.has(place.open + "/Old/c"))
        #expect(cards.asked.count == 3)
        let heard = tools(place, cards, request: "(heard hands-free) tidy", unrestricted: true)
        #expect(await heard.call(FilesTool.name, ["do": "move", "paths": [place.open + "/Old/c"], "to": place.open + "/New"])["isError"] as? Bool == true)
        #expect(cards.asked.last == "Move “c” to “New”? You can put it back." && place.has(place.open + "/Old/c"))
    }

    @Test func theToolIsOfferedOnlyWhereGlideMayUseFiles() throws {
        let place = try Place()
        func offered(_ tools: Tools, uses: Bool) -> Bool {
            tools.usesFiles = { uses }
            return tools.available.contains { $0["name"] as? String == FilesTool.name }
        }
        #expect(offered(tools(place, Cards(), request: "x"), uses: true))
        #expect(!offered(tools(place, Cards(), request: "x"), uses: false))
        #expect(offered(tools(place, Cards(), request: "x", unrestricted: true), uses: false), "commands reach files there anyway")
        #expect(!offered(tools(place, Cards(), request: "x", outside: true), uses: true))
        #expect(!OutsideControl.exposedTools.contains(FilesTool.name))
    }
}
