import Foundation
import Testing
@testable import Glide

struct ConnectorLinkTests {
    private static let binary = "/Applications/Glide.app/Contents/MacOS/Glide"

    private func link(_ agent: TerminalAgent, _ settings: String?, exists: Bool = false) -> ConnectorLink {
        .of(agent, settings: settings.map { Data($0.utf8) }, binary: Self.binary) { _ in exists }
    }

    private func isStale(_ link: ConnectorLink) -> Bool { if case .stale = link { true } else { false } }

    @Test(arguments: TerminalAgent.allCases)
    func aMissingFileOrOneWithoutGlideIsNotConnected(_ agent: TerminalAgent) {
        #expect(link(agent, nil) == .none)
        #expect(link(agent, agent == .codex ? "model = \"x\"\n[mcp_servers.other]\ncommand = \"\(Self.binary)\"\n" : #"{"mcpServers":{"other":{}}}"#) == .none)
    }

    /// What each command does with an empty file: only Claude Code refuses it.
    @Test func anEmptyFileIsBrokenOnlyForClaudeCode() {
        #expect(link(.claude, "") == .unreadable)
        #expect(link(.codex, "") == .none)
        #expect(link(.antigravity, "") == .none)
    }

    @Test func aBrokenFileIsNotTakenForAnEmptyOne() {
        for text in ["{bad", "[]", #"{"mcpServers":[]}"#] {
            #expect(link(.claude, text) == .unreadable)
            #expect(link(.antigravity, text) == .unreadable)
        }
        #expect(ConnectorLink.of(.codex, settings: Data([0xFF, 0xFE, 0x00]), binary: Self.binary) == .unreadable)
        #expect(isStale(link(.claude, #"{"mcpServers":{"glide":"x"}}"#)))
    }

    @Test func anEntryForThisCopyIsConnected() {
        #expect(link(.claude, #"{"mcpServers":{"glide":{"command":"\#(Self.binary)","args":["--mcp"]}}}"#) == .connected)
        #expect(link(.antigravity, #"{"mcpServers":{"glide-mac":{"command":"\#(Self.binary)","args":["--mcp","--normalized"],"disabled":false}}}"#) == .connected)
        #expect(link(.codex, "[mcp_servers.glide-mac]\ncommand = \"\(Self.binary)\"\nargs = [\"--mcp\"]\ntool_timeout_sec = 660\n") == .connected)
        let byHand = "[ mcp_servers.\"glide-mac\" ] # mine\r\ncommand = '\(Self.binary)' # here\r\nargs = [ # for terminals\r\n  \"--mcp\", # it\r\n]\r\ntool_timeout_sec = 1_000.0\r\n[tui]\r\nenabled = false\r\n"
        #expect(link(.codex, byHand) == .connected)
    }

    @Test func anEntryThatCannotWorkNeedsRepair() {
        let old = #"{"mcpServers":{"glide":{"command":"/Old/Glide","args":["--mcp"]}}}"#
        #expect(link(.claude, old) == .stale("It looks for Glide where it no longer is."))
        #expect(link(.claude, old, exists: true) == .stale("It opens another copy of Glide."))
        // Without --normalized every click of Antigravity would land in the wrong place.
        #expect(isStale(link(.antigravity, #"{"mcpServers":{"glide-mac":{"command":"\#(Self.binary)","args":["--mcp"]}}}"#)))
        #expect(isStale(link(.antigravity, #"{"mcpServers":{"glide-mac":{"command":"\#(Self.binary)","args":["--mcp","--normalized"],"disabled":true}}}"#)))
        let codex = "[mcp_servers.glide-mac]\ncommand = \"\(Self.binary)\"\nargs = [\"--mcp\"]\n"
        #expect(isStale(link(.codex, codex)))
        #expect(isStale(link(.codex, codex + "tool_timeout_sec = 660\nenabled = false\n")))
    }

    @Test func onlyTheTimeoutOfGlidesTableChanges() {
        let other = "[mcp_servers.other]\ntool_timeout_sec = 5\n"
        let table = "[mcp_servers.glide-mac]\n"
        #expect(CodexSettings.withTimeout("glide-mac", in: other + table + "command = \"x\"\n\n[tui]\n")
            == other + table + "tool_timeout_sec = 660\ncommand = \"x\"\n\n[tui]\n")
        #expect(CodexSettings.withTimeout("glide-mac", in: table + "tool_timeout_sec = 60\n" + other) == table + "tool_timeout_sec = 660\n" + other)
        #expect(CodexSettings.withTimeout("glide-mac", in: other) == nil)
    }
}

struct ConnectorsTests {
    /// Stands in for the three commands: it notes each call and edits the settings below its own home, as they do.
    private final class FakeCommands: @unchecked Sendable {
        let home = TestSetup.workdir()
        private let lock = NSLock()
        private var noted: [[String]] = []
        var answer: Connectors.Output?
        var calls: [[String]] { lock.withLock { noted } }

        var connectors: Connectors {
            Connectors(home: home, binary: "/My Apps/Glide", environment: { [:] }, find: { "/fake/\($0)" }, run: { self.run($0, $1) })
        }

        private func run(_ path: String, _ arguments: [String]) -> Connectors.Output? {
            lock.withLock { noted.append([path] + arguments) }
            if let answer { return answer }
            let codex = path.hasSuffix("codex"), claude = path.hasSuffix("claude")
            let file = home.appendingPathComponent(codex ? ".codex/config.toml" : claude ? ".claude.json" : ".gemini/config/mcp_config.json")
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let adding = arguments[1] == "add"
            if claude, adding, let old = try? String(contentsOf: file, encoding: .utf8), old.contains("\"glide\"") {
                return ("MCP server glide already exists in user config", 1)
            }
            var text = codex ? "" : #"{"mcpServers":{}}"#
            if adding, let split = arguments.firstIndex(of: "--") {
                let name = arguments[split - 1], command = arguments[split + 1], rest = arguments[(split + 2)...].map { "\"\($0)\"" }.joined(separator: ",")
                text = codex ? "[mcp_servers.\(name)]\ncommand = \"\(command)\"\nargs = [\(rest)]\n"
                    : #"{"mcpServers":{"\#(name)":{"command":"\#(command)","args":[\#(rest)]}}}"#
            }
            try? Data(text.utf8).write(to: file)
            return ("", 0)
        }

        func skill(_ folder: String) -> URL { home.appendingPathComponent("\(folder)/skills/\(ConnectorSkill.name)/SKILL.md") }
        func has(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
        deinit { try? FileManager.default.removeItem(at: home) }
    }

    @Test func theCopiedCommandQuotesThePath() {
        let path = "/tmp/My Glide.app/Contents/MacOS/Glide"
        #expect(TerminalAgent.claude.shellCommand(path) == "claude mcp add --transport stdio --scope user glide -- '\(path)' --mcp")
        #expect(TerminalAgent.codex.shellCommand(path) == "codex mcp add glide-mac -- '\(path)' --mcp")
        #expect(TerminalAgent.antigravity.shellCommand(path) == "agy mcp add glide-mac -- '\(path)' --mcp --normalized")
    }

    @Test func theSetupForOtherAgentsIsAnEntryGlideItselfAccepts() {
        let path = "/tmp/My \"Glide\".app/Contents/MacOS/Glide"
        let setup = OutsideControl.setup(path)
        #expect(ConnectorLink.of(.claude, settings: Data(setup.utf8), binary: path) == .connected)
        #expect(!setup.contains(#"\/"#))
    }

    @Test(arguments: TerminalAgent.allCases)
    func connectingThenRemovingLeavesNothingBehind(_ agent: TerminalAgent) throws {
        let fake = FakeCommands()
        try fake.connectors.connect(agent)
        #expect(fake.calls == [["/fake/\(agent.command)"] + agent.addArguments("/My Apps/Glide")])
        #expect(fake.connectors.status(agent) == .link(.connected))
        let skill = fake.skill(agent == .claude ? ".claude" : ".agents")
        #expect(fake.has(skill))
        try fake.connectors.remove(agent)
        #expect(fake.connectors.status(agent) == .link(.none))
        #expect(!fake.has(skill.deletingLastPathComponent()))
    }

    @Test func repairingClaudeCodeRemovesTheOldEntryFirst() throws {
        let fake = FakeCommands()
        try Data(#"{"mcpServers":{"glide":{"command":"/Old/Glide","args":["--mcp"]}}}"#.utf8).write(to: fake.home.appendingPathComponent(".claude.json"))
        try fake.connectors.connect(.claude)
        #expect(fake.calls.map { $0[2] } == ["remove", "add"])
        #expect(fake.connectors.status(.claude) == .link(.connected))
    }

    @Test func aBrokenSettingsFileIsLeftAlone() throws {
        let fake = FakeCommands()
        try Data("{bad".utf8).write(to: fake.home.appendingPathComponent(".claude.json"))
        #expect(throws: Connectors.Failure(message: "~/.claude.json can't be read. Open that file and fix it, then come back.")) {
            try fake.connectors.connect(.claude)
        }
        #expect(fake.calls.isEmpty)
    }

    @Test func aCommandThatFailsSaysWhyAndAddsNoGuide() {
        let fake = FakeCommands()
        fake.answer = ("\nError: no space left\nmore", 1)
        #expect(throws: Connectors.Failure(message: "Click the copy icon next to Codex, paste into Terminal and press Return. Codex refused: Error: no space left")) {
            try fake.connectors.connect(.codex)
        }
        // It ended well but changed nothing.
        fake.answer = ("", 0)
        #expect(throws: Connectors.Failure.self) { try fake.connectors.connect(.antigravity) }
        #expect(!fake.has(fake.skill(".agents")))
    }

    @Test func aConnectionWithoutTheGuideIsRepaired() throws {
        let fake = FakeCommands()
        try fake.connectors.connect(.antigravity)
        ConnectorSkill.remove(from: fake.home.appendingPathComponent(".agents/skills"))
        #expect(fake.connectors.status(.antigravity) == .link(.stale("Its guide to Glide is missing.")))
        try fake.connectors.connect(.antigravity)
        #expect(fake.connectors.status(.antigravity) == .link(.connected))
    }

    @Test(arguments: TerminalAgent.allCases)
    func launchAddsWhatAnUpdateLeftMissingWithoutRunningTheAgent(_ agent: TerminalAgent) throws {
        let fake = FakeCommands()
        try fake.connectors.connect(agent)
        ConnectorSkill.remove(from: fake.connectors.skillsFolder(agent))
        #expect(fake.connectors.status(agent) != .link(.connected))
        #expect(fake.connectors.repairAtLaunch().isEmpty)
        #expect(fake.connectors.status(agent) == .link(.connected))
        #expect(fake.calls.count == 1, "only the connecting ran the agent's command")
    }

    @Test func launchSetsTheTimeoutAnOlderGlideDidNotWrite() throws {
        let fake = FakeCommands()
        try fake.connectors.connect(.codex)
        let file = fake.home.appendingPathComponent(".codex/config.toml")
        let table = "[mcp_servers.glide-mac]\n", entry = "command = \"/My Apps/Glide\"\nargs = [\"--mcp\"]\nenv = { MINE = \"1\" }\n"
        try Data((table + entry).utf8).write(to: file)
        // An older Glide wrote no guide either.
        ConnectorSkill.remove(from: fake.connectors.skillsFolder(.codex))
        #expect(fake.connectors.status(.codex) == .link(.stale("It would cut off Glide's longer steps.")))
        #expect(fake.connectors.repairAtLaunch().isEmpty)
        #expect(fake.connectors.status(.codex) == .link(.connected))
        #expect(try String(contentsOf: file, encoding: .utf8) == table + "tool_timeout_sec = 660\n" + entry, "what the user added to the entry stays")
        let byHand = table + entry + "tool_timeout_sec = 120\n"
        try Data(byHand.utf8).write(to: file)
        #expect(fake.connectors.repairAtLaunch() == [.codex])
        #expect(try String(contentsOf: file, encoding: .utf8) == byHand, "a timeout the user chose is not raised unasked")
        #expect(fake.calls.count == 1, "only the connecting ran Codex's command")
    }

    @Test func launchLeavesAConnectionTheUserDidNotMakeToThisCopyAndSaysSoOnce() throws {
        let fake = FakeCommands()
        let file = fake.home.appendingPathComponent(".claude.json")
        for entry in [#"{"command":"/Old/Glide","args":["--mcp"]}"#, #"{"command":"/My Apps/Glide","args":["--mcp"],"disabled":true}"#] {
            let settings = Data(#"{"mcpServers":{"glide":\#(entry)}}"#.utf8)
            try settings.write(to: file)
            #expect(fake.connectors.repairAtLaunch() == [.claude])
            #expect(try Data(contentsOf: file) == settings && fake.calls.isEmpty && !fake.has(fake.skill(".claude")))
        }
        let defaults = TestSetup.defaults()
        #expect(Connectors.repairNotice([.claude, .codex], defaults: defaults)
            == "Glide's connection to Claude Code and Codex needs repair. Open Settings > Connectors and click Repair.")
        #expect(Connectors.repairNotice([.claude, .codex], defaults: defaults) == nil, "not at every launch")
        #expect(Connectors.repairNotice([], defaults: defaults) == nil)
        #expect(Connectors.repairNotice([.claude], defaults: defaults) != nil, "it broke again after it was repaired")
    }

    @MainActor @Test func aFailureIsForgottenOnceTheSettingsChange() async throws {
        let fake = FakeCommands()
        let model = ConnectorsModel(connectors: fake.connectors)
        fake.answer = ("no", 1)
        model.connect(.codex) {}
        #expect(await TestSetup.until(10) { model.busy == nil })
        #expect(model.outcome[.codex] == .failed("Click the copy icon next to Codex, paste into Terminal and press Return. Codex refused: no"))
        fake.answer = nil
        try fake.connectors.connect(.codex)
        model.refresh()
        #expect(await TestSetup.until(10) { model.outcome[.codex] == nil })
    }

    @Test func onlyAnAgentsOwnNameCountsAsIt() {
        for (name, agent) in [("Claude Code", TerminalAgent.claude), ("claude-code", .claude), ("codex-mcp-client", .codex), ("antigravity-client", .antigravity)] {
            #expect(TerminalAgent.allCases.filter { $0.isClient(name) } == [agent])
        }
        let defaults = TestSetup.defaults()
        TerminalAgent.allCases.forEach { OutsideApproval.grant($0.rawValue, in: defaults) }
        #expect(OutsideApproval.isGranted("claude-code", in: defaults))
        for name in ["not-claude-code", "claude-code-helper", "my codex", "gemini"] { #expect(!OutsideApproval.isGranted(name, in: defaults), "\(name)") }
    }

    @MainActor @Test(arguments: [true, false])
    func removingTakesThePermissionBackEvenWhenTheAgentCannotHelp(installed: Bool) async throws {
        let fake = FakeCommands(), defaults = TestSetup.defaults()
        try fake.connectors.connect(.codex)
        OutsideApproval.grant("codex", in: defaults)
        fake.answer = ("no", 1)
        var connectors = fake.connectors
        if !installed { connectors.find = { _ in nil } }
        let model = ConnectorsModel(connectors: connectors)
        model.remove(.codex, defaults: defaults)
        #expect(!OutsideApproval.isGranted("codex-mcp-client", in: defaults))
        #expect(await TestSetup.until(10) { model.busy == nil })
        #expect(model.outcome[.codex] == (installed ? .failed("Try again, or remove Glide in Codex's own settings. Codex refused: no") : .removed))
    }

    @Test func theSharedGuideStaysWhileTheOtherAgentUsesIt() throws {
        let fake = FakeCommands()
        try fake.connectors.connect(.codex)
        try fake.connectors.connect(.antigravity)
        try fake.connectors.remove(.codex)
        #expect(fake.has(fake.skill(".agents")))
        try fake.connectors.remove(.antigravity)
        #expect(!fake.has(fake.skill(".agents")))
    }

    @Test func aGuideTheUserWroteOrChangedIsNeverTouched() throws {
        let skills = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: skills) }
        let file = skills.appendingPathComponent("\(ConnectorSkill.name)/SKILL.md")
        try ConnectorSkill.install(in: skills)
        let changed = ConnectorSkill.text.replacingOccurrences(of: "short `goal`", with: "long `goal`")
        try Data(changed.utf8).write(to: file)
        try ConnectorSkill.install(in: skills)
        ConnectorSkill.remove(from: skills)
        #expect(try String(contentsOf: file, encoding: .utf8) == changed)
    }

    @Test func settingsMovedByTheShellProfileAreFollowed() {
        let moved = Connectors(environment: { ["CODEX_HOME": "/x/codex", "CLAUDE_CONFIG_DIR": "/x/claude"] })
        #expect(moved.settingsFile(.codex).path == "/x/codex/config.toml")
        #expect(moved.settingsFile(.claude).path == "/x/claude/.claude.json")
        #expect(moved.skillsFolder(.claude).path == "/x/claude/skills")
    }
}

struct ConnectorStateTests {
    private func state(_ status: Connectors.Status?, busy: Bool = false, outcome: ConnectorsModel.Outcome? = nil, inUse: Bool = false,
                       controlOn: Bool = true, startsAlone: Bool = false, allowed: Bool = true, temporaryCopy: Bool = false) -> ConnectorState {
        .of(.codex, status: status, busy: busy, outcome: outcome, inUse: inUse, controlOn: controlOn, startsAlone: startsAlone,
            allowed: allowed, temporaryCopy: temporaryCopy)
    }

    @Test func aConnectedRowSaysWhetherTheAgentAsksFirst() {
        #expect(state(.link(.connected), startsAlone: true).detail.contains("without asking"))
        #expect(state(.link(.connected)).detail.contains("Asks you"))
        #expect(state(.notInstalled, startsAlone: true).removeBlocked == nil, "a permission left behind can be taken back")
    }

    @Test func eachStateOffersWhatCanBeDone() {
        #expect(state(.link(.none)).connectBlocked == nil && state(.link(.none)).removeBlocked != nil)
        #expect(state(.link(.connected)).connectBlocked != nil && state(.link(.connected)).removeBlocked == nil)
        let stale = state(.link(.stale("Old.")))
        #expect(stale.action == "Repair" && stale.detail == "Old." && stale.connectBlocked == nil && stale.removeBlocked == nil)
        for blocked in [state(nil), state(.notInstalled), state(.link(.unreadable)), state(.link(.connected), inUse: true)] {
            #expect(blocked.connectBlocked != nil && blocked.removeBlocked != nil)
        }
    }

    @Test func aSwitchedOffControlIsNotCalledReady() {
        #expect(state(.link(.connected), controlOn: false).detail.contains("Turn on"))
        #expect(state(.link(.connected), controlOn: false).connectBlocked?.contains("Turn on") == true, "the tooltip says what to do, not only that it is connected")
        #expect(state(.link(.connected), controlOn: false).chip == .warn)
        #expect(state(.link(.none), allowed: false).connectBlocked?.contains("manages") == true)
        #expect(state(.link(.none), temporaryCopy: true).detail.contains("Applications folder"))
    }

    @Test func theRowSaysWhatToDoAfterConnectingAndWhyItFailed() {
        #expect(state(.link(.connected), outcome: .connected).detail == "Start a new terminal session to use Glide.")
        #expect(state(.link(.none), outcome: .failed("Because.")).detail == "Because.")
        #expect(state(.link(.none), busy: true, outcome: .failed("Because.")).chip == .busy)
    }
}
