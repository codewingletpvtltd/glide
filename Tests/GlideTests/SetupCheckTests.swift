import Foundation
import Testing
@testable import Glide

struct SetupProbeTests {
    private static let greeting = #"{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"glide"}}}"#
    private static let tools = #"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"look"},{"name":"start_control"}]}}"#

    private static func called(_ text: String) -> String {
        #"{"jsonrpc":"2.0","id":3,"result":{"isError":true,"content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    /// `Glide --mcp` played by a script.
    private func probe(_ script: String, within seconds: Double = 10) throws -> SetupProbe.Answer {
        TestSetup.ignoreBrokenPipes()
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("Glide").path
        try TestSetup.command(at: path, script)
        return SetupProbe.run(path, ["--mcp"], within: seconds)
    }

    private func reply(_ lines: String...) -> String { lines.map { "echo '\($0)'\n" }.joined() }

    @Test func anAnswerFromTheAppItselfCountsAsWorking() throws {
        let app = Self.called(OutsideControl.unavailable(SetupProbe.tool).replacingOccurrences(of: "'", with: "'\\''"))
        // Like the proxy it answers in any order, and not at all once its input has ended.
        let script = "exec 3<&0\nread a; read b; read c; read d || exit 1\n(cat <&3 > /dev/null; touch \"$0.ended\") &\nsleep 0.3\n[ -e \"$0.ended\" ] && exit 1\n"
        #expect(try probe(script + reply(app, Self.tools, Self.greeting) + "wait\n") == .works)
    }

    @Test func aCommandThatOnlyAnswersForItselfIsCutOff() throws {
        let alone = reply(Self.greeting, Self.tools, Self.called(OutsideProxy.Unreachable.notRunning.message))
        #expect(try probe(alone) == .cutOff)
        #expect(try probe(reply(Self.greeting, Self.tools)) == .cutOff)
    }

    @Test func aCommandThatDoesNotSpeakIsSilent() throws {
        #expect(try probe("echo hello; exit 1\n") == .silent)
        #expect(try probe(reply(Self.greeting, #"{"jsonrpc":"2.0","id":2,"result":{"tools":[]}}"#)) == .silent)
        #expect(SetupProbe.run("/nowhere/Glide", ["--mcp"]) == .silent)
    }

    @Test func aHungCommandIsGivenUpAndEnded() throws {
        let started = Date()
        #expect(try probe("trap '' TERM\nfor i in 1 2 3 4 5 6 7 8 9; do sleep 2; done\n", within: 0.5) == .silent)
        #expect(Date().timeIntervalSince(started) < 8)
    }
}

struct SetupCheckTests {
    private func problems(_ link: ConnectorLink = .connected, _ probe: SetupProbe.Answer? = .works, _ mac: SetupCheck.Mac = .init()) -> [SetupCheck.Problem] {
        SetupCheck.problems(.link(link), probe: probe, mac: mac)
    }

    @Test func eachBrokenPartIsNamedWithItsFix() {
        #expect(problems().isEmpty)
        #expect(problems(.stale("Old."), nil).map(\.fix) == [.repair])
        #expect(problems(.connected, .silent).count == 1)
        #expect(problems(.connected, .cutOff).count == 1)
        #expect(problems(.connected, .works, .init(controlFailed: true)).map(\.fix) == [.turnOn])
        #expect(problems(.connected, .works, .init(missing: ["Accessibility", "Screen Recording"])).map(\.fix)
            == [.allow("Accessibility"), .allow("Screen Recording")])
        #expect(problems(.unreadable, nil).map(\.fix) == [nil])
    }

    /// The app does not listen while control is off, so that is one problem, not two.
    @Test func aSwitchedOffControlIsNotAlsoCalledUnanswered() {
        #expect(problems(.connected, .cutOff, .init(controlOn: false)).map(\.fix) == [.turnOn])
        #expect(problems(.connected, .cutOff, .init(allowed: false, controlOn: false)).map(\.fix) == [nil], "only whoever manages the Mac can change it")
    }

    private func state(_ problems: [SetupCheck.Problem]?, inUse: Bool = false, checking: Bool = false, startsAlone: Bool = false,
                       status: Connectors.Status = .link(.connected)) -> ConnectorState {
        .of(.codex, status: status, busy: false, outcome: nil, inUse: inUse, controlOn: true, startsAlone: startsAlone, allowed: true,
            temporaryCopy: false, checking: checking, problems: problems)
    }

    @Test func theRowShowsTheResultAndItsButtonFixesIt() {
        #expect(state([]).status == "Works" && state([]).connectBlocked != nil)
        #expect(state([]).detail.contains("Asks you") && state([], startsAlone: true).detail.contains("without asking"))
        let broken = state([.init(text: "First.", fix: .turnOn), .init(text: "Second.")])
        #expect(broken.status == "2 to fix" && broken.detail == "First." && broken.fix == .turnOn && broken.action == "Turn on" && broken.connectBlocked == nil)
        #expect(state([.init(text: "No button.")]).connectBlocked != nil)
        #expect(state([.init(text: "First.", fix: .turnOn)], inUse: true).connectBlocked != nil)
        #expect(state(nil, checking: true).chip == .busy)
        #expect(state(nil, checking: true, status: .link(.none)).status == "Not connected", "only connected agents are checked")
    }

    /// Settings of two agents in a home of their own: Claude Code connected, Codex with an old entry, Antigravity not connected.
    private func connectors(in home: URL, probe: @escaping @Sendable (String, [String]) -> SetupProbe.Answer) throws -> Connectors {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try Data(OutsideControl.setup("/Glide").utf8).write(to: home.appendingPathComponent(".claude.json"))
        try Data("[mcp_servers.glide-mac]\ncommand = \"/Old/Glide\"\n".utf8).write(to: home.appendingPathComponent(".codex/config.toml"))
        try ConnectorSkill.install(in: home.appendingPathComponent(".claude/skills"))
        return Connectors(home: home, binary: "/Glide", environment: { [:] }, find: { $0 }, run: { _, _ in Issue.record("a check runs no agent"); return nil },
                          probe: probe)
    }

    @MainActor @Test func aCheckAsksOnlyForConnectedAgentsAndLocksTheRowsMeanwhile() async throws {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        let gate = DispatchSemaphore(value: 0), lock = NSLock()
        nonisolated(unsafe) var asked: [[String]] = []
        nonisolated(unsafe) var onMain = false
        let model = ConnectorsModel(connectors: try connectors(in: home) { binary, arguments in
            lock.withLock {
                asked.append([binary] + arguments)
                onMain = Thread.isMainThread
            }
            _ = gate.wait(timeout: .now() + 10)
            return .works
        }, mac: { .init() })
        model.check()
        #expect(model.checking && model.problems(.claude) == nil)
        model.connect(.antigravity) {}
        #expect(model.busy == nil, "no change while checking")
        gate.signal()
        #expect(await TestSetup.until(10) { !model.checking })
        #expect(lock.withLock { asked } == [["/Glide", "--mcp"]] && !lock.withLock { onMain })
        #expect(model.problems(.claude) == [])
        #expect(model.problems(.codex)?.map(\.fix) == [.repair])
        #expect(model.problems(.antigravity) == nil)
    }

    @MainActor @Test func aResultIsDroppedWhenTheSettingsChangeAndFollowsThePermissions() async throws {
        let home = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: home) }
        var mac = SetupCheck.Mac(missing: ["Accessibility"])
        let model = ConnectorsModel(connectors: try connectors(in: home) { _, _ in .works }, mac: { mac })
        model.check()
        #expect(await TestSetup.until(10) { !model.checking })
        #expect(model.problems(.claude)?.map(\.fix) == [.allow("Accessibility")])
        mac.missing = []
        #expect(model.problems(.claude) == [])
        mac.controlOn = false
        #expect(model.problems(.claude) == nil, "what was heard before control was switched no longer holds")
        mac.controlOn = true
        try Data("{}".utf8).write(to: home.appendingPathComponent(".claude.json"))
        model.refresh()
        #expect(await TestSetup.until(10) { model.answers == nil })
    }
}
