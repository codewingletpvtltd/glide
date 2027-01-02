import CoreGraphics
import Foundation
import Testing
@testable import Glide

struct MemoryRuleTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private func at(_ s: TimeInterval) -> Date { start.addingTimeInterval(s) }

    @Test func aWarningOnlyMakesItLean() {
        var rule = MemoryRule()
        #expect(rule.advice(.normal, at: at(0)) == .go)
        #expect(rule.advice(.warning, at: at(1)) == .lean)
        #expect(rule.advice(.normal, at: at(2)) == .go)
    }

    @Test func itGoesOnOnlyAfterThirtyCalmSeconds() {
        var rule = MemoryRule()
        #expect(rule.advice(.critical, at: at(0)) == .pause)
        #expect(rule.advice(.normal, at: at(10)) == .pause)
        #expect(rule.advice(.warning, at: at(35)) == .pause)
        #expect(rule.advice(.normal, at: at(36)) == .pause)
        #expect(rule.advice(.normal, at: at(65)) == .pause)
        #expect(rule.advice(.normal, at: at(66)) == .go)
        #expect(rule.advice(.normal, at: at(67)) == .go)
    }

    @Test func aPauseEndsBeforeTheAIGivesUpOnTheCall() {
        var rule = MemoryRule()
        #expect(MemoryRule.longestPause < 600)
        #expect(rule.advice(.critical, at: at(0)) == .pause)
        #expect(rule.advice(.critical, at: at(MemoryRule.longestPause - 1)) == .pause)
        #expect(rule.advice(.critical, at: at(MemoryRule.longestPause)) == .stop)
    }
}

struct WindowRuleTests {
    private func window(_ id: CGWindowID, _ frame: CGRect = CGRect(x: 0, y: 0, width: 600, height: 400), onScreen: Bool = true) -> WindowMover.Listed {
        .init(id: id, frame: frame, onScreen: onScreen)
    }

    @Test func onlyOneNewWindowIsTaken() {
        let fresh = { WindowMover.fresh($0, before: [1, 2], startedApp: false).map(\.id) }
        #expect(fresh([window(1), window(2), window(3)]) == [3])
        #expect(fresh([window(1), window(3), window(4)]) == [])
        #expect(fresh([window(1), window(3, onScreen: false)]) == [])
        #expect(fresh([window(1)]) == [])
    }

    @Test func allWindowsOfAnAppGlideStartedAreItsOwn() {
        #expect(WindowMover.fresh([window(3), window(4)], before: [], startedApp: true).map(\.id) == [3, 4])
    }

    @Test func aWindowTheUserOpensThereIsAStray() {
        let screen = CGRect(x: 1280, y: 832, width: 1440, height: 900)
        let there = CGRect(x: 1400, y: 900, width: 600, height: 400), corner = CGRect(x: 800, y: 600, width: 600, height: 400)
        let strays = WindowMover.strays(on: screen, in: [(1, window(1, there)), (2, window(2, there)), (3, window(3, corner)), (4, window(4, there, onScreen: false))], kept: [1])
        #expect(strays.map(\.window.id) == [2])
    }

    /// Its display was unplugged meanwhile: out there nobody could find it.
    @Test func aHomeOnADisplayThatIsGoneBecomesTheMainOne() {
        let main = CGRect(x: 0, y: 0, width: 1280, height: 832), other = CGRect(x: 1280, y: 0, width: 1920, height: 1080)
        let there = CGRect(x: 1500, y: 100, width: 1800, height: 900), here = CGRect(x: 100, y: 100, width: 600, height: 400)
        #expect(WindowMover.reachable(there, displays: [main, other], main: main) == there)
        #expect(WindowMover.reachable(here, displays: [main], main: main) == here)
        #expect(main.contains(WindowMover.reachable(there, displays: [main], main: main)))
        #expect(WindowMover.reachable(there, displays: [], main: .zero) == there)
    }

    @Test func onlyAClickOnItOrCommandTabCountsAsGoingThere() {
        #expect(UsersPlace.cameByHand(sinceClick: 0.2, sinceCommandTab: 60, clickedApp: true))
        #expect(!UsersPlace.cameByHand(sinceClick: 0.2, sinceCommandTab: 60, clickedApp: false))
        #expect(!UsersPlace.cameByHand(sinceClick: 5, sinceCommandTab: 60, clickedApp: true))
        #expect(UsersPlace.cameByHand(sinceClick: 60, sinceCommandTab: 0.3, clickedApp: false))
    }

    @Test func windowsFitOnTheScreen() {
        let screen = CGRect(origin: CGPoint(x: 1280, y: 832), size: SecondScreen.size)
        #expect(screen.contains(SecondScreenDesktop.room(on: screen)))
    }
}

struct WindowKeeperTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-keeper-\(UUID().uuidString)/second-screen.json")
    private func window(_ id: CGWindowID, borrowed: Bool = false) -> KeptWindow {
        // No process has this number, so nothing on this Mac is moved.
        KeptWindow(pid: 99_999_999, launched: nil, id: id, app: "Test", home: CGRect(x: 1, y: 2, width: 300, height: 200), borrowed: borrowed)
    }
    private var saved: [KeptWindow]? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([KeptWindow].self, from: $0) } }

    @Test func whatItHoldsIsOnDiskBeforeAnythingMoves() throws {
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let keeper = WindowKeeper(file: file)
        try keeper.keep(window(1))
        try keeper.keep(window(2, borrowed: true))
        try keeper.keep(window(1))
        #expect(saved == [window(1), window(2, borrowed: true)])
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        keeper.forget(window(1))
        #expect(saved == [window(2, borrowed: true)])
    }

    @Test func nothingIsLeftOnceAllIsGivenBack() async throws {
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let keeper = WindowKeeper(file: file)
        try keeper.keep(window(1))
        #expect(await keeper.giveBack() == [])
        #expect(keeper.windows.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aWindowThatCannotBeNotedIsNotTaken() throws {
        let keeper = WindowKeeper(file: URL(fileURLWithPath: "/dev/null/second-screen.json"))
        #expect(throws: (any Error).self) { try keeper.keep(window(1)) }
        #expect(keeper.windows.isEmpty)
    }

    @Test(arguments: [0.0, 7200.0]) func repairClearsTheNoteAlsoWhenItIsOld(age: Double) async throws {
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try WindowKeeper(file: file).keep(window(1))
        let next = WindowKeeper(file: file)
        await next.repair(now: Date().addingTimeInterval(age))
        #expect(next.windows.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aBrokenNoteIsRemoved() async throws {
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        await WindowKeeper(file: file).repair()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

struct OpenRequestTests {
    private static let hasChrome = NeverTouch.isInstalled(OpenRequest.chrome)

    @Test func appsAndFilesAreToldApart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glide-open-\(UUID().uuidString).txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try OpenRequest("Finder", app: nil).app.lastPathComponent == "Finder.app")
        #expect(try OpenRequest("TextEdit", app: nil) == OpenRequest("/System/Applications/TextEdit.app", app: nil))
        guard case let .file(opened, app) = try OpenRequest(file.path, app: "TextEdit") else { Issue.record("not a file"); return }
        #expect(opened.path == file.path && app.lastPathComponent == "TextEdit.app")
    }

    @Test(arguments: ["mailto:a@example.com", "x-apple.systempreferences:com.apple.preference", "javascript:alert(1)", "file:///nothing/here.txt", "No Such App 123", ""])
    func whatHasNoWindowOfItsOwnIsRefused(target: String) {
        #expect(throws: GlideError.self) { try OpenRequest(target, app: nil) }
    }

    @Test(.enabled(if: hasChrome)) func pagesGoToChromeOnly() throws {
        guard case let .page(url, _) = try OpenRequest("https://example.com/a", app: nil) else { Issue.record("not a page"); return }
        #expect(url.absoluteString == "https://example.com/a")
        #expect(throws: GlideError.self) { try OpenRequest("https://example.com", app: "TextEdit") }
    }

    @Test func aProgramIsNotRun() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("glide-open-\(UUID().uuidString).command")
        try "x".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        #expect(throws: GlideError.self) { try OpenRequest(script.path, app: nil) }
    }

    @Test func chromeOpensInTheProfileUsedLast() {
        let state = Data(#"{"profile":{"last_used":"Profile 2"}}"#.utf8)
        #expect(OpenRequest.lastProfile(in: state) == "Profile 2")
        #expect(OpenRequest.lastProfile(in: Data("{}".utf8)) == nil && OpenRequest.lastProfile(in: nil) == nil)
        #expect(OpenRequest.chromeArguments(profile: "Profile 2", page: URL(string: "https://example.com")) == ["--profile-directory=Profile 2", "--new-window", "https://example.com"])
        #expect(OpenRequest.chromeArguments(profile: nil, page: nil) == ["--new-window"])
    }
}

private final class NamedDesktop: Desktop {
    let name: String, isBesideUser: Bool
    private(set) var done = 0
    init(_ name: String, beside: Bool) { (self.name, isBesideUser) = (name, beside) }
    func frame() async throws -> Data { Data(name.utf8) }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { Data() }
    func perform(_ action: Action) async throws { done += 1 }
    func settle() async {}
    func context() async -> String { "Frontmost app: \(name)" }
}

struct TaskPlaceTests {
    @Test func theModeDecidesForANewTaskAndAnAnswerStays() {
        #expect(TaskPlace.choose(secondScreen: true, answering: false, last: .yourScreen) == .secondScreen)
        #expect(TaskPlace.choose(secondScreen: false, answering: false, last: .secondScreen) == .yourScreen)
        #expect(TaskPlace.choose(secondScreen: false, answering: true, last: .secondScreen) == .secondScreen)
        #expect(TaskPlace.choose(secondScreen: true, answering: true, last: .yourScreen) == .yourScreen)
    }

    @Test func everythingGoesToTheTasksOwnScreen() async throws {
        let users = NamedDesktop("theirs", beside: false), second = NamedDesktop("glide", beside: true)
        let desktop = TaskDesktop(users: users, second: second, glance: { Data([1]) })
        #expect(!desktop.isBesideUser && desktop.place == .yourScreen)
        #expect(await desktop.usersScreen() == nil)
        desktop.begin(.secondScreen)
        try await desktop.perform(.wait(0))
        #expect(users.done == 0 && second.done == 1)
        #expect(try await desktop.frame() == Data("glide".utf8))
        #expect(await CarefulDesktop(desktop).context() == "Frontmost app: glide")
        #expect(CarefulDesktop(desktop).isBesideUser)
        desktop.begin(.yourScreen)
        try await desktop.perform(.wait(0))
        #expect(users.done == 1 && second.done == 1)
    }

    @Test func aTaskOnTheUsersScreenWaitsUntilTheLastOneIsTidiedUp() async throws {
        let users = NamedDesktop("theirs", beside: false)
        let desktop = TaskDesktop(users: users, second: NamedDesktop("glide", beside: true))
        let gate = AsyncStream<Void>.makeStream()
        desktop.begin(.yourScreen, after: Task { for await _ in gate.stream { return } })
        let step = Task { try await desktop.perform(.wait(0)) }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(users.done == 0)
        gate.continuation.yield()
        try await step.value
        #expect(users.done == 1)
    }

    /// "Press return", said after a task: a Send button on the user's screen has to be seen by the gate.
    @Test func onceATaskHasEndedTheGateLooksAtTheUsersScreen() {
        let second = SecondScreenDesktop(keeper: WindowKeeper(file: URL(fileURLWithPath: "/dev/null/x")))
        let desktop = TaskDesktop(users: NamedDesktop("theirs", beside: false), second: second, hasEnded: { second.hasEnded })
        #expect(!desktop.isAtWorkBesideUser)
        desktop.begin(.secondScreen)
        second.begin()
        #expect(desktop.isAtWorkBesideUser)
        second.end()
        #expect(!desktop.isAtWorkBesideUser && desktop.place == .secondScreen)
        #expect(AppDelegate().taskDesktop.isAtWorkBesideUser == false)
    }

    @Test func theUsersScreenIsShownOncePerTask() async {
        let desktop = TaskDesktop(users: NamedDesktop("theirs", beside: false), second: NamedDesktop("glide", beside: true), glance: { Data([1]) })
        desktop.begin(.secondScreen)
        #expect(await CarefulDesktop(desktop).usersScreen() == Data([1]))
        #expect(await desktop.usersScreen() == nil)
        desktop.begin(.secondScreen, answering: true)
        #expect(await desktop.usersScreen() == nil)
    }
}

struct SecondScreenDesktopTests {
    /// Nothing here may reach the real Mac: each step is refused before the screen is made.
    @Test func onlyOpeningAndWaitingAreAllowed() async {
        let desktop = SecondScreenDesktop(keeper: WindowKeeper(file: URL(fileURLWithPath: "/dev/null/x")))
        let refused: [Action] = [.click(x: 1, y: 1, button: "left", count: 1, modifiers: []), .move(x: 1, y: 1), .drag(x: 1, y: 1, toX: 2, toY: 2),
                                 .scroll(x: 1, y: 1, dx: 0, dy: 1), .type("x"), .key("return", times: 1), .window(.minimized, app: nil), .moveWindow(display: 1, app: nil)]
        for action in refused {
            #expect(await desktop.refusal(for: action) != nil)
            await #expect(throws: GlideError.self) { try await desktop.perform(action) }
        }
        await #expect(throws: GlideError.self) { try await desktop.menu(["File", "New"]) { _, _ in } }
        await #expect(throws: GlideError.self) { try await desktop.select(NSRange(location: 0, length: 1), in: 1) }
        await #expect(throws: GlideError.self) { try await desktop.use(display: 1) }
        #expect(await desktop.refusal(for: .wait(1)) == nil)
        #expect(!desktop.isThere && desktop.frameBounds() == nil)
        #expect(Tools.front(in: await desktop.context()).title == "")
    }

    @Test func aLockedMacGetsNoScreen() async {
        let desktop = SecondScreenDesktop(keeper: WindowKeeper(file: URL(fileURLWithPath: "/dev/null/x")))
        desktop.sessionUsable = { false }
        await #expect(throws: GlideError.self) { try await desktop.frame() }
        #expect(!desktop.isThere)
    }

    /// The first picture of a request is not cancelled by a stop, and could otherwise bring the screen up later.
    @Test func nothingBringsTheScreenUpOnceTheTaskHasEnded() async {
        let desktop = SecondScreenDesktop(keeper: WindowKeeper(file: URL(fileURLWithPath: "/dev/null/x")))
        desktop.sessionUsable = { true }
        desktop.begin()
        desktop.end()
        await #expect(throws: CancellationError.self) { try await desktop.frame() }
        #expect(!desktop.isThere)
    }

    @Test func aStopEndsAPauseForMemoryAndSaysSo() async {
        let desktop = SecondScreenDesktop(keeper: WindowKeeper(file: URL(fileURLWithPath: "/dev/null/x")))
        desktop.sessionUsable = { true }
        desktop.memoryLevel = { .critical }
        let said = Said()
        desktop.onLowMemory = { said.add($0) }
        let task = Task { _ = try await desktop.frame() }
        while said.all.isEmpty { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(said.all == [true, false] && !desktop.isThere)
    }

    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var said: [Bool] = []
        var all: [Bool] { lock.withLock { said } }
        func add(_ v: Bool) { lock.withLock { said.append(v) } }
    }

    @Test func toolsForTheUsersScreenAreNotUsedThere() {
        #expect([NativeAction.setVolume(percent: 1), .mute(true), .darkMode(nil), .findFiles(query: "x")].allSatisfy { $0.fitsBesideUser })
        #expect(![NativeAction.open(target: "x"), .settingsPane("wifi"), .lockScreen, .sleepDisplay, .screenshot(selection: false), .openTrashFolder, .scroll(dy: 1), .key(combo: "cmd+s")].contains { $0.fitsBesideUser })
    }

    @Test func aCaretDoesNotCountAsMovement() {
        let still = [UInt8](repeating: 90, count: 400)
        var caret = still, page = still
        caret[7] = 200
        for i in 0..<40 { page[i] = 200 }
        #expect(ScreenPicture.isSame(still, caret))
        #expect(!ScreenPicture.isSame(still, page))
        #expect(!ScreenPicture.isSame([], still))
    }
}
