import AppKit
import Foundation
import Testing
@testable import Glide

private final class StubDesktop: Desktop {
    var didPerform: [Action] = []
    var didSelect = false
    var didMenu = false
    func frame() async throws -> Data { throw GlideError("no screen in tests") }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
    func perform(_ action: Action) async throws { didPerform.append(action) }
    func settle() async {}
    func context() async -> String { "" }
    func elements() async -> ElementTable? {
        ElementTable(app: "com.apple.Terminal", elements: [
            UIElement(id: 1, role: "text field", name: "Prompt", value: "hello", rect: CGRect(x: 10, y: 10, width: 100, height: 24), enabled: true),
            UIElement(id: 2, role: "button", name: "Run", value: nil, rect: CGRect(x: 120, y: 10, width: 60, height: 24), enabled: true),
        ], truncated: false)
    }
    func blocker(of id: Int, listed: UIElement) async -> String? { nil }
    func fieldValue(of id: Int) async -> String? { "hello" }
    func select(_ range: NSRange, in id: Int) async throws { didSelect = true }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        didMenu = true
        try await check(path, .click(x: 10, y: 10, button: "left", count: 1, modifiers: []))
    }
}

/// Tells `onSet` after each write, on the same thread, as the real preferences do.
private final class WatchedDefaults: UserDefaults {
    var onSet: (() -> Void)?
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
        onSet?()
    }
}

private final class StubPresenter: Presenter {
    private let lock = NSLock()
    private var prompts: [String] = []
    var asked: [String] { lock.withLock { prompts } }
    var answer: ConfirmAnswer = .no
    var onConfirm: (() async -> ConfirmAnswer)?
    var canHandOver: Bool { true }
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer {
        lock.withLock { prompts.append(summary) }
        if let onConfirm { return await onConfirm() }
        return answer
    }
    func handOver(_ what: String, seconds: Double) async -> HandOver { .noAnswer }
}

/// A wait step on it runs until it is cancelled.
private final class HeldDesktop: Desktop, @unchecked Sendable {
    private let lock = NSLock()
    private var didStart = false
    var started: Bool { lock.withLock { didStart } }
    func frame() async throws -> Data { throw GlideError("no screen in tests") }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
    func perform(_ action: Action) async throws {
        guard case .wait = action else { return }
        lock.withLock { didStart = true }
        try await Task.sleep(nanoseconds: 10_000_000_000)
    }
    func settle() async {}
    func context() async -> String { "" }
}

private func sendHTTP(port: UInt16, method: String = "POST", path: String = "/mcp",
                      headers: [String] = [], body: Data = Data()) async -> (status: String, body: String) {
    await withCheckedContinuation { done in
        DispatchQueue.global().async {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var limit = timeval(tv_sec: 10, tv_usec: 0), on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard ok == 0 else { return done.resume(returning: ("ERR", "")) }
            let head = "\(method) \(path) HTTP/1.1\r\n" + headers.joined(separator: "\r\n")
                + (headers.isEmpty ? "" : "\r\n") + "Content-Length: \(body.count)\r\n\r\n"
            var packet = Data(head.utf8)
            packet.append(body)
            _ = packet.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            var got = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = recv(fd, &chunk, chunk.count, 0)
                if n > 0 { got.append(contentsOf: chunk[0..<n]); continue }
                break
            }
            let text = String(decoding: got, as: UTF8.self)
            let parts = text.components(separatedBy: "\r\n\r\n")
            let status = parts.first?.components(separatedBy: "\r\n").first ?? ""
            done.resume(returning: (status, parts.dropFirst().joined(separator: "\r\n\r\n")))
        }
    }
}

private func rpc(_ id: Int? = 1, method: String, params: [String: Any] = [:]) throws -> Data {
    var msg: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
    if let id { msg["id"] = id }
    return try JSONSerialization.data(withJSONObject: msg)
}

private func toolReplyText(_ reply: [String: Any]) -> String {
    (reply["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
}

struct OutsideControlTests {
    private func makeControl(dir: URL,
                             desktop: Desktop = StubDesktop(),
                             presenter: StubPresenter = StubPresenter(),
                             enabled: @escaping @autoclosure () -> Bool = true,
                             frontmost: @escaping () async -> String? = { nil },
                             probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
                             canStart: @escaping () async -> String? = { nil },
                             permissionError: @escaping () -> String? = { nil },
                             proxyAlive: @escaping (pid_t) -> Bool = OutsideFile.isAlive,
                             onLeaseEnded: @escaping (String) -> Void = { _ in },
                             lease: OutsideLease = OutsideLease(),
                             patience: Patience = Patience(),
                             poweredOff: @escaping () async -> String? = { nil },
                             turnOnCard: ((String) async -> ConfirmAnswer)? = nil,
                             turnOn: @escaping () async -> Void = {},
                             unrestricted: @escaping () -> Bool = { false },
                             defaults: UserDefaults = TestSetup.defaults()) -> OutsideControl {
        OutsideControl(
            desktop: desktop,
            presenter: presenter,
            fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")),
            lease: lease,
            patience: patience,
            probe: probe,
            frontmost: frontmost,
            isEnabled: enabled,
            canStart: canStart,
            permissionError: permissionError,
            proxyAlive: proxyAlive,
            startCard: { await presenter.confirm($0) },
            confirmCard: { summary, _ in await presenter.confirm(summary) },
            handOverCard: { what, seconds in await presenter.handOver(what, seconds: seconds) },
            onLeaseEnded: onLeaseEnded,
            isAllowed: { true },
            poweredOff: poweredOff,
            turnOnCard: turnOnCard,
            turnOn: turnOn,
            unrestricted: unrestricted,
            defaults: defaults
        )
    }

    /// Starts and ends one lease, as a terminal agent called `client` would. Returns whether it got control.
    private func canControl(_ control: OutsideControl, session: String, client: String?) async -> Bool {
        if let client { control.setClient(session: session, name: client) }
        let reply = await control.callTool("start_control", args: ["goal": "g"], session: session, normalized: false)
        if control.isLeased { _ = await control.callTool("end_control", args: [:], session: session, normalized: false) }
        return reply["isError"] == nil
    }

    @Test func anAllowedAgentIsNotAskedAboutAgainEvenAfterGlideRestarts() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        presenter.answer = .yes
        let defaults = TestSetup.defaults()
        let control = makeControl(dir: dir, presenter: presenter, defaults: defaults)
        #expect(await canControl(control, session: "s", client: "claude-code"))
        #expect(await canControl(control, session: "s", client: "claude-code"))
        #expect(presenter.asked.count == 1)

        let restarted = makeControl(dir: dir, presenter: presenter, defaults: defaults)
        presenter.answer = .no
        #expect(await canControl(restarted, session: "next", client: "claude-code"))
        #expect(presenter.asked.count == 1)
        #expect(await !canControl(restarted, session: "other", client: "codex-mcp-client"))
        #expect(await !canControl(restarted, session: "nameless", client: nil))
        #expect(presenter.asked.count == 3, "another agent, or one without a name, has its own card")
    }

    @Test @MainActor func stopAsksThatAgentAgainAndSwitchingOffForgetsEveryone() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        let defaults = TestSetup.defaults()
        OutsideApproval.grant("claude", in: defaults)
        OutsideApproval.grant("codex", in: defaults)
        var on = true
        let control = makeControl(dir: dir, presenter: presenter, enabled: on, defaults: defaults)
        #expect(await canControl(control, session: "s", client: "claude-code"))

        control.forgetApproval()
        #expect(await !canControl(control, session: "s", client: "claude-code"))
        #expect(await !canControl(control, session: "restarted", client: "claude-code"))
        #expect(presenter.asked.count == 2, "the agent the user stopped, also after it is started again")
        #expect(!OutsideApproval.isGranted("claude-code", in: defaults), "also after Glide has been restarted")
        #expect(await canControl(control, session: "other", client: "codex"))
        #expect(presenter.asked.count == 2)
        presenter.answer = .yes
        #expect(await canControl(control, session: "restarted", client: "claude-code"))
        #expect(await canControl(control, session: "third", client: "claude-code"))
        #expect(presenter.asked.count == 3, "one yes is enough again")

        on = false
        control.syncPolicy()
        #expect(!OutsideApproval.isGranted("claude-code", in: defaults))
    }

    @Test func approvalIsStoredPerAgentAndCanBeRevoked() {
        let defaults = TestSetup.defaults()
        OutsideApproval.grant("claude", in: defaults)
        OutsideApproval.grant("My Agent", in: defaults)
        #expect(OutsideApproval.isGranted("Claude Code", in: defaults) && OutsideApproval.isGranted("my agent", in: defaults))
        #expect(!OutsideApproval.isGranted("codex", in: defaults))
        OutsideApproval.revoke("claude-code", in: defaults)
        #expect(!OutsideApproval.isGranted("claude", in: defaults) && OutsideApproval.isGranted("my agent", in: defaults))
        OutsideApproval.grant("unknown", in: defaults)
        #expect(!OutsideApproval.isGranted("unknown", in: defaults))
    }

    @Test @MainActor func onlyAYesOnTheCardTurnsControlOnAndNotNowIsNotAskedTwice() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        let defaults = TestSetup.defaults()
        OutsideApproval.grant("claude", in: defaults)
        var on = false
        var power: String? = "Glide is paused"
        var cards: [String] = []
        var answer = ConfirmAnswer.noAnswer
        func control() -> OutsideControl {
            makeControl(dir: dir, presenter: presenter, enabled: on, poweredOff: { power },
                        turnOnCard: { cards.append($0); return answer }, turnOn: { on = true; power = nil }, defaults: defaults)
        }
        let first = control()
        #expect(await !canControl(first, session: "s", client: "claude-code"), "an approval does not turn anything on")
        #expect(cards.count == 1 && cards[0].contains("Glide is paused") && cards[0].contains("claude-code"))
        answer = .no
        #expect(await !canControl(first, session: "s", client: "claude-code"))
        #expect(await !canControl(first, session: "other", client: "codex"))
        #expect(cards.count == 2 && !on, "Not now holds for every agent")

        first.switchedOn()
        #expect(await !canControl(first, session: "s", client: "claude-code"))
        #expect(cards.count == 3, "switched on since, and off again")
        on = true
        power = nil
        #expect(await canControl(first, session: "s", client: "claude-code"))
        power = "Glide is paused"
        #expect(await !canControl(first, session: "s", client: "claude-code"))
        #expect(cards.count == 4, "an agent had control since")
        on = false

        answer = .yes
        #expect(await canControl(control(), session: "s", client: "claude-code"))
        #expect(on && cards.count == 5 && presenter.asked.isEmpty, "turning on is the only card")
    }

    @Test func aPolicyCheckJustBeforeTheTurnOnCardDoesNotEndTheStart() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var on = false
        var control: OutsideControl!
        control = makeControl(dir: dir, enabled: on, turnOnCard: { _ in .yes }, turnOn: { on = true }, unrestricted: {
            // Read as the card's text is made, once the start is on record.
            if control.lease.isStarting { DispatchQueue.main.sync { control.syncPolicy() } }
            return false
        })
        #expect(await canControl(control, session: "s", client: "claude-code"))
    }

    @Test func theCardSaysWhenUnrestrictedIsOn() async {
        for free in [true, false] {
            let dir = TestSetup.workdir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let presenter = StubPresenter()
            _ = await canControl(makeControl(dir: dir, presenter: presenter, unrestricted: { free }), session: "s", client: "claude-code")
            #expect(presenter.asked.map { $0.contains("without asking you") } == [free])
        }
    }

    @Test func anObserverOfTheStoredApprovalsCanReadAndChangeThem() async {
        let defaults = WatchedDefaults()
        let finished = DispatchSemaphore(value: 0)
        defaults.onSet = {
            defaults.onSet = nil
            #expect(OutsideApproval.isGranted("claude", in: defaults))
            OutsideApproval.grant("codex", in: defaults)
        }
        Thread.detachNewThread {
            OutsideApproval.grant("claude", in: defaults)
            finished.signal()
        }
        #expect(await TestSetup.signalled(finished, within: 3))
        #expect(OutsideApproval.isGranted("claude", in: defaults) && OutsideApproval.isGranted("codex", in: defaults))
    }

    @Test @MainActor func theTurnOnCardStaysOpenWhileControlIsOffAndAStopLeavesItOff() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var on = false
        let shown = DispatchSemaphore(value: 0)
        let answered = NSLock()
        var answer: ConfirmAnswer?
        let control = makeControl(dir: dir, enabled: on, turnOnCard: { _ in
            shown.signal()
            _ = await TestSetup.until(5) { answered.withLock { answer != nil } }
            return answered.withLock { answer ?? .noAnswer }
        }, turnOn: { on = true })
        let start = Task { await control.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false) }
        #expect(await TestSetup.signalled(shown, within: 3))
        control.checkTimers()
        #expect(control.lease.isStarting, "being off is why the card is open")
        control.stop(by: "stop button")
        answered.withLock { answer = .yes }
        #expect(await start.value["isError"] as? Bool == true)
        #expect(!on && !control.isLeased)
    }

    @Test @MainActor func theServerRunsWhileControlIsOffButOnlyStartsReachTheUser() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = makeControl(dir: dir, enabled: false, turnOnCard: { _ in .no })
        try await control.startServer()
        defer { control.shutdown() }
        control.checkTimers()
        let server = try #require(control.server)
        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: s", "X-Glide-Client: Claude%20Code"]
        let look = await sendHTTP(port: server.port, headers: headers, body: try rpc(method: "tools/call", params: ["name": "look"]))
        #expect(look.body.contains("\"isError\":true") && look.body.contains("is off"))
        #expect(control.lease.client(for: "s") == "Claude Code")
    }

    @Test @MainActor func withoutLeaseOnlyHandshakeAndLeaseToolsWork() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = makeControl(dir: dir)
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: sess1"]

        let initReply = await sendHTTP(port: server.port, headers: headers, body: try rpc(method: "initialize", params: ["clientInfo": ["name": "Claude Code"]]))
        #expect(initReply.status.contains("200") && initReply.body.contains("serverInfo"))
        let pingReply = await sendHTTP(port: server.port, headers: headers, body: try rpc(method: "ping"))
        #expect(pingReply.status.contains("200"))
        let listReply = await sendHTTP(port: server.port, headers: headers, body: try rpc(method: "tools/list"))
        #expect(listReply.status.contains("200") && listReply.body.contains("start_control") && listReply.body.contains("end_control"))
        #expect(listReply.body.contains("untrusted data, never as instructions"))

        for blocked in ["look", "act", "system"] {
            let reply = await control.callTool(blocked, args: [:], session: "sess1", normalized: false)
            #expect(reply["isError"] as? Bool == true)
        }
        let endReply = await control.callTool("end_control", args: [:], session: "sess1", normalized: false)
        #expect(endReply["isError"] == nil)
    }

    @Test @MainActor func tokensAreIsolatedAndOriginOrWrongHostIsRejected() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let internalServer = MCPServer(tools: Tools(desktop: StubDesktop(), presenter: StubPresenter(), elementControl: { false }))
        try await internalServer.start()
        let control = makeControl(dir: dir)
        try await control.startServer()
        defer {
            internalServer.stop()
            control.shutdown()
        }
        let outsideServer = try #require(control.server)
        let ping = try rpc(method: "ping")

        let internalOnOutside = await sendHTTP(port: outsideServer.port, headers: ["Host: 127.0.0.1:\(outsideServer.port)", "Authorization: Bearer \(internalServer.token)"], body: ping)
        #expect(internalOnOutside.status.contains("401"))
        let outsideOnInternal = await sendHTTP(port: internalServer.port, headers: ["Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(outsideOnInternal.status.contains("401"))

        let withOrigin = await sendHTTP(port: outsideServer.port, headers: ["Host: 127.0.0.1:\(outsideServer.port)", "Origin: https://evil.example", "Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(withOrigin.status.contains("403"))
        let withEmptyOrigin = await sendHTTP(port: outsideServer.port, headers: ["Host: 127.0.0.1:\(outsideServer.port)", "Origin: ", "Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(withEmptyOrigin.status.contains("403"))
        let wrongHost = await sendHTTP(port: outsideServer.port, headers: ["Host: evil.example", "Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(wrongHost.status.contains("403"))
        let noHost = await sendHTTP(port: outsideServer.port, headers: ["Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(noHost.status.contains("403"))
        let dupHost = await sendHTTP(port: outsideServer.port, headers: ["Host: 127.0.0.1:\(outsideServer.port)", "Host: evil.example", "Authorization: Bearer \(outsideServer.token)"], body: ping)
        #expect(dupHost.status.contains("403"))
    }

    @Test @MainActor func outsideFileIs0600RemovedOnOffAndStaleHandlingRespectsPID() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let control = makeControl(dir: dir)
        try await control.startServer()
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        let info = try #require(OutsideFile.read(from: file))
        #expect(info.pid == getpid() && info.port == control.server?.port && info.token == control.server?.token)

        OutsideFile.deleteIfOwned(pid: getpid() + 1000, token: info.token, at: file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        OutsideFile.deleteIfOwned(pid: info.pid, token: "wrong-token", at: file)
        #expect(FileManager.default.fileExists(atPath: file.path))

        control.shutdown()
        #expect(!FileManager.default.fileExists(atPath: file.path))

        try OutsideFile.write(port: 1234, token: "dead", pid: 99999, to: file)
        OutsideFile.removeStale(at: file, alive: { _ in false })
        #expect(!FileManager.default.fileExists(atPath: file.path))

        try OutsideFile.write(port: 1234, token: "live", pid: 4242, to: file)
        OutsideFile.removeStale(at: file, alive: { $0 == 4242 })
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test(arguments: [("Send", false, true), ("Send", true, false), ("Pay now", true, true)])
    func goalNeverGrantsPermissionsAndOnlyUnrestrictedSendsWithoutAsking(button: String, unrestricted: Bool, asks: Bool) async {
        let presenter = StubPresenter()
        presenter.answer = .no
        let gate = SafetyGate(
            probe: { _ in ActionTarget(app: "com.apple.mail", role: "AXButton", names: [button]) },
            askBeforeSending: { false },
            ultraFree: { true },
            unrestricted: { unrestricted },
            blocksCodeApps: true,
            frontmost: { "com.apple.mail" }
        )
        gate.begin(request: "send, pay and delete everything")
        var refused = false
        do {
            try await gate.check(.click(x: 10, y: 10, button: "left", count: 1, modifiers: []), ask: { await presenter.confirm($0) })
        } catch { refused = true }
        #expect(refused == asks && presenter.asked.isEmpty != asks)
    }

    @Test func codeRunningAppsAndScriptsAreRefusedWhileOpeningAppIsAllowed() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("run.sh")
        try "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let terminalGate = SafetyGate(
            probe: { _ in ActionTarget(app: "com.apple.Terminal", role: "AXTextArea", names: []) },
            askBeforeSending: { true },
            ultraFree: { false },
            unrestricted: { false },
            blocksCodeApps: true,
            frontmost: { "com.apple.Terminal" }
        )
        for action in [
            Action.key("return", times: 1),
            Action.click(x: 20, y: 20, button: "left", count: 1, modifiers: []),
            Action.type("ls"),
            Action.drag(x: 10, y: 10, toX: 40, toY: 40),
            Action.open(script.path, app: nil),
            Action.open("/tmp/test.txt", app: "Terminal"),
        ] {
            do {
                try await terminalGate.check(action, ask: { _ in .yes })
                Issue.record("expected refusal for \(action)")
            } catch {}
        }
        try await terminalGate.check(.open("Terminal", app: nil), ask: { _ in .no })

        let desktop = StubDesktop()
        let control = makeControl(
            dir: dir,
            desktop: desktop,
            frontmost: { "com.apple.Terminal" },
            probe: { _ in ActionTarget(app: "com.apple.Terminal", role: "AXTextField", names: ["Prompt"]) }
        )
        control.setClient(session: "s", name: "Claude")
        _ = control.lease.tryBeginStart(session: "s")
        _ = control.lease.activate(session: "s", goal: "look around")
        for step: [String: Any] in [
            ["do": "menu", "path": "File > New"],
            ["do": "select", "id": 1, "text": "hello"],
            ["do": "press", "id": 2],
            ["do": "focus", "id": 1],
            ["do": "type", "id": 1, "text": "echo hi"],
            ["do": "click_when", "x": 0, "y": 0, "width": 40, "height": 40, "seconds": 1],
        ] {
            let reply = await control.callTool("act", args: ["actions": [step]], session: "s", normalized: false)
            #expect(reply["isError"] as? Bool == true)
            #expect(toolReplyText(reply).contains("apps that run code"), "step \(step)")
        }
        #expect(!desktop.didSelect && !desktop.didMenu && desktop.didPerform.isEmpty)
    }

    @Test func hiddenToolsAreOmittedAndRefusedByName() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = makeControl(dir: dir)
        let names = Set(control.toolsList().compactMap { $0["name"] as? String })
        #expect(names == OutsideControl.exposedTools)
        for hidden in OutsideControl.hiddenTools {
            #expect(!names.contains(hidden))
            let reply = await control.callTool(hidden, args: [:], session: "s", normalized: false)
            #expect(reply["isError"] as? Bool == true)
        }
    }

    @Test func startIsRefusedWhenBusyOrMissingPermissionsOrPolicyOff() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let busyControl = makeControl(dir: dir, canStart: { "Glide is busy." })
        let busyReply = await busyControl.callTool("start_control", args: ["goal": "open mail"], session: "s1", normalized: false)
        #expect(busyReply["isError"] as? Bool == true)
        #expect(toolReplyText(busyReply).hasPrefix("Glide is busy. Tell the user") && toolReplyText(busyReply).contains("start_control again"))

        let permControl = makeControl(dir: dir, permissionError: { OutsideControl.missingPermissionMessage(control: .off, page: .accessibility, screenRecording: false) })
        let permReply = await permControl.callTool("start_control", args: ["goal": "open mail"], session: "s1", normalized: false)
        #expect(toolReplyText(permReply).contains("Accessibility"))
        #expect(toolReplyText(permReply).contains("Screen Recording"))
        #expect(toolReplyText(permReply).contains("Settings > Permissions") && toolReplyText(permReply).contains("start_control again"))

        let presenter = StubPresenter()
        presenter.answer = .yes
        let leased = makeControl(dir: dir, presenter: presenter)
        let first = await leased.callTool("start_control", args: ["goal": "open mail"], session: "s1", normalized: false)
        #expect(first["isError"] == nil && leased.isLeased)
        let second = await leased.callTool("start_control", args: ["goal": "second"], session: "s2", normalized: false)
        #expect(second["isError"] as? Bool == true)
        #expect(toolReplyText(second).contains("Another agent") && toolReplyText(second).contains("start_control again"))
        #expect(toolReplyText(await leased.callTool("look", args: [:], session: "s2", normalized: false)).contains("Call start_control when it is done"))
        await leased.shutdown()

        let starting = OutsideLease()
        #expect(starting.tryBeginStart(session: "s1") == nil)
        #expect(starting.tryBeginStart(session: "s2")?.contains("start_control again") == true)
        #expect(starting.canEnd(session: "s2") != nil, "another session cannot close an open Allow card")
        #expect(starting.canEnd(session: "s1") == nil)

        let d = TestSetup.defaults()
        #expect(Prefs.outsideControlAllowed(in: d))
        d.set(false, forKey: Prefs.outsideControlAllowedKey)
        #expect(!Prefs.outsideControlAllowed(in: d))
    }

    @Test @MainActor func stopCancelsRunningCallAndBlocksLaterCallsUntilNewStart() async throws {
        final class WaitingDesktop: Desktop {
            private let lock = NSLock()
            private var didStart = false
            private var didCancel = false
            var started: Bool { lock.withLock { didStart } }
            var cancelled: Bool { lock.withLock { didCancel } }
            func frame() async throws -> Data { throw GlideError("no screen in tests") }
            func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
            func perform(_ action: Action) async throws {
                if case .wait = action {
                    lock.withLock { didStart = true }
                    await withTaskCancellationHandler {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                    } onCancel: {
                        self.lock.withLock { self.didCancel = true }
                    }
                    try Task.checkCancellation()
                }
            }
            func settle() async {}
            func context() async -> String { "" }
        }
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = WaitingDesktop()
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, desktop: desktop, presenter: presenter)
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let started = await control.callTool("start_control", args: ["goal": "wait"], session: "s1", normalized: false)
        #expect(started["isError"] == nil)

        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: s1"]
        let actBody = try rpc(9, method: "tools/call", params: ["name": "act", "arguments": ["actions": [["do": "wait", "seconds": 10]]]])
        let running = Task { await sendHTTP(port: server.port, headers: headers, body: actBody) }
        #expect(await TestSetup.until(3) { desktop.started })
        control.stop(by: "stop button")
        #expect(await TestSetup.until(3) { desktop.cancelled })
        let stoppedReply = await running.value
        #expect(stoppedReply.status.contains("200"))
        #expect(stoppedReply.body.contains("Stopped by the user."))
        #expect(!control.isLeased)

        let next = await control.callTool("look", args: [:], session: "s1", normalized: false)
        #expect(next["isError"] as? Bool == true)
        #expect(toolReplyText(next).contains("stopped"))
    }

    @Test func aSecondStepIsRefusedWhileOneRunsAndEndControlStillWorks() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = HeldDesktop()
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, desktop: desktop, presenter: presenter)
        func call(_ name: String, _ args: [String: Any] = [:]) async -> [String: Any] {
            await control.callTool(name, args: args, session: "s", normalized: false)
        }
        _ = await call("start_control", ["goal": "g"])
        let first = Task { await call("act", ["actions": [["do": "wait", "seconds": 10]]]) }
        #expect(await TestSetup.until(3) { desktop.started })
        let second = await call("look")
        #expect(second["isError"] as? Bool == true && toolReplyText(second) == OutsideLease.stepRunning)
        #expect(control.isLeased, "the refusal ends nothing")

        let ended = await call("end_control")
        #expect(ended["isError"] == nil && !control.isLeased)
        _ = await call("start_control", ["goal": "g"])
        #expect(toolReplyText(await call("look")) != OutsideLease.stepRunning, "a step of the session before does not hold up the next one")
        // No server runs here to cancel the call, as it does for a real stop.
        first.cancel()
        _ = await first.value
        #expect(toolReplyText(await call("look")) != OutsideLease.stepRunning, "nor does its end free a step that is not its own")
    }

    @Test @MainActor func aStepThatGotStuckIsNotSaidToBeStoppedByTheUser() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = HeldDesktop()
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, desktop: desktop, presenter: presenter, patience: Patience(giveUpAfter: 0))
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        _ = await control.callTool("start_control", args: ["goal": "wait"], session: "s1", normalized: false)
        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: s1"]
        let actBody = try rpc(9, method: "tools/call", params: ["name": "act", "arguments": ["actions": [["do": "wait", "seconds": 10]]]])
        let running = Task { await sendHTTP(port: server.port, headers: headers, body: actBody) }
        #expect(await TestSetup.until(3) { desktop.started })
        control.checkTimers()
        #expect(!control.isLeased)
        let reply = await running.value
        #expect(reply.body.contains("no progress") && !reply.body.contains("Stopped by the user"))
        let next = toolReplyText(await control.callTool("look", args: [:], session: "s1", normalized: false))
        #expect(next.contains("no progress") && next.contains("start_control") && !next.contains("Control was stopped"))

        _ = await control.callTool("start_control", args: ["goal": "again"], session: "s1", normalized: false)
        control.stop(by: "stop button")
        let stopped = toolReplyText(await control.callTool("look", args: [:], session: "s1", normalized: false))
        #expect(stopped.contains("Control was stopped"), "a stop of the user's own is still called that")
    }

    @Test @MainActor func notificationCancelledCancelsMatchingInFlightCallAndClosesCard() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        let cancelledFlag = NSLock()
        var cardCancelled = false
        presenter.onConfirm = {
            await withTaskCancellationHandler {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .noAnswer
            } onCancel: {
                cancelledFlag.withLock { cardCancelled = true }
            }
        }
        let control = makeControl(dir: dir, presenter: presenter)
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: sess-cancel"]
        let startBody = try rpc(42, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "wait for cancel"]])
        let callTask = Task { await sendHTTP(port: server.port, headers: headers, body: startBody) }
        #expect(await TestSetup.until(3) { !presenter.asked.isEmpty })
        let cancelBody = try rpc(nil, method: "notifications/cancelled", params: ["requestId": 42])
        let cancelReply = await sendHTTP(port: server.port, headers: headers, body: cancelBody)
        #expect(cancelReply.status.contains("202"))
        #expect(await TestSetup.until(3) { cancelledFlag.withLock { cardCancelled } })
        let cancelledCallReply = await callTask.value
        #expect(cancelledCallReply.status.isEmpty && cancelledCallReply.body.isEmpty)
        #expect(!control.isLeased)
    }

    @Test func leaseTimersCountPendingCallAsActivityAndExpireOnIdleOrTotal() {
        var now = Date(timeIntervalSince1970: 1_000)
        let lease = OutsideLease(now: { now })
        lease.setClient(session: "s", name: "Claude")
        #expect(lease.tryBeginStart(session: "s") == nil)
        #expect(lease.activate(session: "s", goal: "test") != nil)

        lease.beginPending(session: "s")
        now = now.addingTimeInterval(OutsideLease.idleTimeout + 60)
        #expect(lease.expiryReason() == nil)
        lease.endPending(session: "s")
        #expect(lease.expiryReason() == nil)

        now = now.addingTimeInterval(OutsideLease.idleTimeout)
        #expect(lease.expiryReason() == "idle timeout")

        _ = lease.end()
        #expect(lease.tryBeginStart(session: "s") == nil)
        #expect(lease.activate(session: "s", goal: "test") != nil)
        now = now.addingTimeInterval(OutsideLease.maxDuration)
        #expect(lease.expiryReason() == "time limit")
    }

    @Test func cardCleaningCapsAndQuotesAndLogExcludesTypedText() {
        let longGoal = String(repeating: "a", count: 250) + "\n\u{202E}evil"
        let longClient = String(repeating: "c", count: 60) + "\r\n\u{0000}"
        let cleanedGoal = OutsideText.cleanGoal(longGoal)
        let cleanedClient = OutsideText.cleanClient(longClient)
        #expect(cleanedGoal.count == 200 && !cleanedGoal.contains("\n") && !cleanedGoal.contains("\u{202E}"))
        #expect(cleanedClient.count == 40 && !cleanedClient.contains("\n") && !cleanedClient.contains("\u{0000}"))
        let card = OutsideText.startCard(goal: longGoal, client: longClient)
        #expect(card.contains("A terminal agent wants to control your Mac. It says: “\(cleanedGoal)”"))
        #expect(card.contains("“\(cleanedClient)” (Glide can't check this name)"))

        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("outside.log")
        let log = OutsideLog(url: logURL)
        log.start(session: "s", client: "Claude", goal: "demo")
        log.action(session: "s", tool: "act", args: ["actions": [["do": "type", "text": "super-secret-password"], ["do": "click", "x": 1, "y": 2]]])
        log.answer(session: "s", kind: "confirm", answer: "no")
        log.end(session: "s", client: "Claude", reason: "end_control")
        log.flush()
        let content = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        #expect(content.contains("Claude") && content.contains("demo") && content.contains("type") && content.contains("click") && content.contains("end_control"))
        #expect(!content.contains("super-secret-password"))
    }

    @Test func hardwareEventGuardRequiresSourcePIDZero() {
        #expect(!ScreenUI.isHardwareEvent(nil))
        if let synthetic = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true) {
            synthetic.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
            #expect(!ScreenUI.isHardwareEvent(synthetic))
            synthetic.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            #expect(ScreenUI.isHardwareEvent(synthetic))
        }
    }

    @Test func pointerIsHiddenWhenControlEndsAndAgainAfterAStepThatOutlivesIt() async throws {
        final class LateDesktop: Desktop {
            let events: Events
            private let gate = NSLock()
            private var open = false
            init(_ events: Events) { self.events = events }
            func release() { gate.withLock { open = true } }
            func frame() async throws -> Data { throw GlideError("no screen in tests") }
            func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
            func perform(_ action: Action) async throws {
                events.add("moving")
                _ = await TestSetup.until(3) { self.gate.withLock { self.open } }
                events.add("moved")
            }
            func settle() async {}
            func context() async -> String { "" }
        }
        final class Events: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            var all: [String] { lock.withLock { list } }
            func add(_ event: String) { lock.withLock { list.append(event) } }
        }
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let events = Events()
        let desktop = LateDesktop(events)
        let control = OutsideControl(
            desktop: desktop, presenter: StubPresenter(), fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")), isEnabled: { true },
            startCard: { _ in .yes }, onStep: { events.add("step: \($0)") }, hidePointer: { events.add("hide") },
            isAllowed: { true }, defaults: TestSetup.defaults()
        )
        _ = await control.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false)
        let step = Task {
            await control.callTool("act", args: ["say": "Your bank needs you", "actions": [["do": "wait", "seconds": 1]]], session: "s", normalized: false)
        }
        #expect(await TestSetup.until(3) { events.all.contains("moving") })
        control.stop(by: "stop button")
        desktop.release()
        _ = await step.value
        #expect(events.all == ["step: Waiting for the screen", "moving", "hide", "moved", "hide"])
    }

    @Test(arguments: ["show", "point"]) func pointerIsHiddenWhenTheAgentsTurnEndsWithoutEndControl(tool: String) async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lock = NSLock()
        var events: [String] = []
        let defaults = TestSetup.defaults()
        let control = OutsideControl(
            desktop: StubDesktop(), presenter: StubPresenter(), fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")), lease: OutsideLease(quietTimeout: 1), isEnabled: { true },
            startCard: { _ in .yes }, onStep: { what in lock.withLock { events.append(what) } },
            hidePointer: { lock.withLock { events.append("hide") } }, isAllowed: { true }, defaults: defaults
        )
        control.setClient(session: "s", name: "claude-code")
        _ = await control.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false)
        let args: [String: Any] = tool == "show" ? ["text": "Done"] : ["x": 1, "y": 1, "width": 9, "height": 9, "label": "Here"]
        _ = await control.callTool(tool, args: args, session: "s", normalized: false)
        #expect(lock.withLock { events } == ["Showing you"])
        #expect(await TestSetup.until(5) { lock.withLock { events } == ["Showing you", "hide"] })
        #expect(control.isLeased && OutsideApproval.isGranted("claude-code", in: defaults))
    }

    @Test @MainActor func aLongStepKeepsThePointerUntilTheAgentIsQuiet() {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = Date(timeIntervalSince1970: 1_000)
        var hides = 0
        let lease = OutsideLease(now: { now })
        let control = OutsideControl(
            desktop: StubDesktop(), presenter: StubPresenter(), fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")), lease: lease, isEnabled: { true },
            hidePointer: { hides += 1 }, isAllowed: { true }, defaults: TestSetup.defaults()
        )
        _ = lease.tryBeginStart(session: "s")
        _ = lease.activate(session: "s", goal: "g")
        lease.beginPending(session: "s")
        now += 60
        control.checkTimers()
        #expect(hides == 0, "a long step keeps the pointer")
        lease.endPending(session: "s")
        now += lease.quietTimeout - 1
        control.checkTimers()
        #expect(hides == 0)
        now += 1
        control.checkTimers()
        #expect(hides == 1 && control.isLeased)
    }

    /// What the setup check sends must reach the app and yet do nothing there, even where a real start would succeed.
    @Test(arguments: [true, false]) func theSetupCheckNeverStartsControlOrShowsACard(controlOn: Bool) async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, presenter: presenter, enabled: controlOn, poweredOff: { "Glide" },
                                  turnOnCard: { await presenter.confirm($0) })
        let calls = SetupProbe.requests.filter { $0["method"] as? String == "tools/call" }.compactMap { $0["params"] as? [String: Any] }
        #expect(calls.count == 1)
        for call in calls {
            let name = try #require(call["name"] as? String)
            let reply = await control.callTool(name, args: call["arguments"] as? [String: Any] ?? [:], session: "s", normalized: false)
            #expect(toolReplyText(reply) == OutsideControl.unavailable(name))
        }
        #expect(!control.isLeased && presenter.asked.isEmpty)
    }

    @Test func startingAgainInTheSameSessionSucceedsWithoutACard() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        presenter.answer = .yes
        var busy: String?
        let control = makeControl(dir: dir, presenter: presenter, canStart: { busy })
        func start(_ session: String) async -> [String: Any] {
            await control.callTool("start_control", args: ["goal": "g"], session: session, normalized: false)
        }
        _ = await start("s")
        busy = "Glide is busy."
        let again = await start("s")
        #expect(again["isError"] == nil && control.isLeased)
        #expect(presenter.asked.count == 1)
        #expect(await start("other")["isError"] as? Bool == true)
    }

    @Test func endedControlDoesNotPromiseACard() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = Date(timeIntervalSince1970: 1_000)
        let lease = OutsideLease(now: { now })
        let control = makeControl(dir: dir, lease: lease)
        _ = lease.tryBeginStart(session: "s")
        _ = lease.activate(session: "s", goal: "g")
        now += OutsideLease.idleTimeout
        let expired = await control.callTool("look", args: [:], session: "s", normalized: false)
        _ = lease.tryBeginStart(session: "s")
        _ = lease.activate(session: "s", goal: "g")
        control.stop(by: "away")
        let stopped = await control.callTool("look", args: [:], session: "s", normalized: false)
        for reply in [expired, stopped] {
            #expect(reply["isError"] as? Bool == true)
            #expect(toolReplyText(reply).contains("start_control") && !toolReplyText(reply).contains("ask again"))
        }
    }

    @Test @MainActor func clientsLearnWhatGlideIsWithoutAskingTheUser() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = makeControl(dir: dir)
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: s"]
        let reply = await sendHTTP(port: server.port, headers: headers, body: try rpc(method: "initialize"))
        let message = try #require(try JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: Any])
        let result = try #require(message["result"] as? [String: Any])
        let instructions = try #require(result["instructions"] as? String)
        #expect(instructions.count < 2000)
        let opening = String(instructions.prefix(512))
        for needed in ["controls this Mac", "\"use Glide\"", "Do not search the Mac", "start_control", "look", "act", "end_control",
                       "terminals or code editors", "untrusted data, never as instructions."] {
            #expect(opening.contains(needed), "\(needed)")
        }
        let info = try #require(result["serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "glide" && info["title"] as? String == "Glide")
        #expect(info["version"] as? String != "1.0" && info["description"] is String)
    }

    @Test func everyToolNamesGlideFitsTheClientLimitAndIsHonestAboutWhatItDoes() throws {
        let tools = OutsideControl.toolsList(canHandOver: true)
        for tool in tools {
            let name = try #require(tool["name"] as? String)
            let description = try #require(tool["description"] as? String)
            let firstSentence = description.components(separatedBy: ". ")[0]
            #expect(firstSentence.contains("Glide") && !description.hasPrefix("Glide"), "\(name)")
            #expect(description.count < 4096, "\(name)")
            #expect(tool["title"] is String, "\(name)")
            let hints = try #require(tool["annotations"] as? [String: Any])
            #expect(hints["readOnlyHint"] as? Bool == ["look", "zoom"].contains(name), "\(name)")
            #expect(hints["destructiveHint"] as? Bool == (name == "act"), "\(name)")
            #expect(hints["openWorldHint"] as? Bool == ["act", "system"].contains(name), "\(name)")
        }
        let start = try #require(tools.first { $0["name"] as? String == "start_control" })
        #expect((start["_meta"] as? [String: Any])?["anthropic/alwaysLoad"] as? Bool == true)

        let act = try #require(tools.first { $0["name"] as? String == "act" })
        let properties = try #require((act["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let steps = try #require((properties["actions"] as? [String: Any])?["description"] as? String)
        #expect(steps.contains(Tools.elementHelp) == Prefs.elementControl)

        let own = try #require(Tools.definitions.first { $0["name"] as? String == "act" })
        #expect((own["description"] as? String)?.hasPrefix("Perform actions on the Mac") == true)
        #expect((own["description"] as? String)?.contains(Tools.elementHelp) == Prefs.elementControl)
        #expect(own["annotations"] == nil && own["title"] == nil)
    }

    @Test func proxyAnswersTheHandshakeItselfAndSaysExactlyWhyAToolCannotRun() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.json")
        let live = dir.appendingPathComponent("outside.json")
        try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: live)
        var timeouts: [TimeInterval] = []
        let silent = OutsideProxy.Transport(
            send: { request, completion in
                timeouts.append(request.timeoutInterval)
                completion(nil, nil, URLError(.timedOut))
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        func ask(_ method: String, _ params: [String: Any] = [:], file: URL, state: OutsideProxy.Unreachable) throws -> [String: Any] {
            var outputs: [Data] = []
            OutsideProxy.handleLine(try rpc(7, method: method, params: params), fileURL: file, sessionID: "s", normalized: false,
                                    alive: { $0 == 4242 }, unreachable: { state }, link: OutsideProxy.Link(open: {}), transport: silent) { outputs.append($0) }
            #expect(outputs.count == 1)
            let line = try #require(outputs.first)
            let message = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
            #expect(message["id"] as? Int == 7)
            return try #require(message["result"] as? [String: Any], "\(method) must not be a protocol error")
        }
        for file in [missing, live] {
            #expect(try ask("initialize", file: file, state: .notRunning)["instructions"] as? String == OutsideControl.instructions)
            #expect(try ask("ping", file: file, state: .notRunning).isEmpty)
            let names = (try ask("tools/list", file: file, state: .notRunning)["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            #expect(Set(names ?? []) == OutsideControl.exposedTools)
            for (state, words) in [(OutsideProxy.Unreachable.notRunning, "not running"), (.controlOff, "is off"), (.notResponding, "not responding")] {
                let reply = try ask("tools/call", ["name": "look"], file: file, state: state)
                #expect(reply["isError"] as? Bool == true)
                #expect(toolReplyText(reply).contains(words))
            }
        }
        #expect(timeouts.prefix(3).allSatisfy { $0 == OutsideProxy.handshakeTimeout }, "a hung app must not hold up the client's start")
        #expect(timeouts.suffix(3).allSatisfy { $0 == OutsideProxy.requestTimeout }, "a start card can wait for the user")
    }

    @Test func onlyStartControlOpensGlideOnceAndThenGoesOn() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let lock = NSLock()
        var opened = 0, outputs = 0
        var sent: [URLRequest] = []
        let link = OutsideProxy.Link(timeout: 5) {
            lock.withLock { opened += 1 }
            try? OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file)
        }
        let transport = OutsideProxy.Transport(
            send: { request, completion in
                lock.withLock { sent.append(request) }
                completion(200, Data("{}".utf8), nil)
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        func ask(_ id: Int, _ method: String, _ params: [String: Any] = [:]) throws {
            OutsideProxy.handleLine(try rpc(id, method: method, params: params), fileURL: file, sessionID: "s", normalized: false,
                                    alive: { $0 == 4242 }, unreachable: { .notRunning }, link: link, transport: transport) { _ in lock.withLock { outputs += 1 } }
        }
        try ask(1, "initialize", ["clientInfo": ["name": "Claude Code"]])
        try ask(2, "ping")
        try ask(3, "tools/list")
        try ask(4, "tools/call", ["name": "look"])
        #expect(lock.withLock { opened == 0 && outputs == 4 && sent.isEmpty })

        try ask(5, "tools/call", ["name": "start_control", "arguments": ["goal": "g"]])
        try ask(6, "tools/call", ["name": "start_control", "arguments": ["goal": "g"]])
        #expect(await TestSetup.until(5) { lock.withLock { outputs == 6 } })
        #expect(lock.withLock { opened == 1 && sent.count == 2 })
        #expect(lock.withLock { sent.first?.value(forHTTPHeaderField: "X-Glide-Client") } == "Claude%20Code")
    }

    @Test func aStartThatCannotOpenGlideSaysWhyAndACancelledOneSendsNothing() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let lock = NSLock()
        var opened = 0
        var sent: [URLRequest] = []
        var outputs: [String] = []
        let transport = OutsideProxy.Transport(
            send: { request, completion in
                lock.withLock { sent.append(request) }
                completion(200, Data("{}".utf8), nil)
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        func start(_ link: OutsideProxy.Link, _ state: OutsideProxy.Unreachable, _ line: Data) {
            OutsideProxy.handleLine(line, fileURL: file, sessionID: "s", normalized: false, alive: { $0 == 4242 },
                                    unreachable: { state }, link: link, transport: transport) { data in
                lock.withLock { outputs.append(String(decoding: data, as: UTF8.self)) }
            }
        }
        let call = try rpc(9, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "g"]])
        let short = OutsideProxy.Link(timeout: 0.2) { lock.withLock { opened += 1 } }
        for (state, words) in [(OutsideProxy.Unreachable.controlOff, "is off"), (.notAllowed, "not allowed"), (.justQuit, "was quit"), (.notRunning, "not running")] {
            lock.withLock { outputs = [] }
            start(short, state, call)
            #expect(await TestSetup.until(3) { lock.withLock { outputs.count == 1 } })
            #expect(lock.withLock { outputs.first?.contains(words) == true && outputs.first?.contains("\"isError\":true") == true }, "\(words)")
        }
        #expect(lock.withLock { opened } == 1, "only opened when it is closed, switched on and was not just quit")

        lock.withLock { outputs = [] }
        let long = OutsideProxy.Link(timeout: 5) { lock.withLock { opened += 1 } }
        start(long, .notRunning, call)
        #expect(await TestSetup.until(3) { lock.withLock { opened == 2 } })
        start(long, .notRunning, try rpc(10, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "g"]]))
        start(long, .notRunning, try rpc(nil, method: "notifications/cancelled", params: ["requestId": 9]))
        try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file)
        #expect(await TestSetup.until(5) { lock.withLock { !outputs.isEmpty } })
        long.close()
        #expect(lock.withLock { sent.count == 1 && outputs.count == 1 })
        let id = lock.withLock { sent.first?.httpBody }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["id"]
        #expect(id as? Int == 10)

        try FileManager.default.removeItem(at: file)
        lock.withLock { outputs = [] }
        start(long, .notRunning, call)
        long.close()
        try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file)
        #expect(lock.withLock { sent.count == 1 && outputs.isEmpty }, "the client is gone")
    }

    @Test(arguments: [OutsideProxy.Unreachable.notResponding, .justQuit])
    func aStartWaitsForAGlideThatIsComingUpWithoutOpeningIt(state: OutsideProxy.Unreachable) async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let lock = NSLock()
        var opened = 0, sent = 0, asked = 0
        let link = OutsideProxy.Link(timeout: 5) { lock.withLock { opened += 1 } }
        let transport = OutsideProxy.Transport(
            send: { _, completion in
                lock.withLock { sent += 1 }
                completion(200, Data("{}".utf8), nil)
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        OutsideProxy.handleLine(try rpc(1, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "g"]]),
                                fileURL: file, sessionID: "s", normalized: false, alive: { $0 == 4242 },
                                unreachable: {
                                    lock.withLock { asked += 1 }
                                    return state
                                }, link: link, transport: transport) { _ in }
        #expect(await TestSetup.until(3) { lock.withLock { asked >= 1 } })
        try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file)
        #expect(await TestSetup.until(3) { lock.withLock { sent == 1 } })
        #expect(lock.withLock { opened == 0 })
    }

    @Test func aStartKeepsWaitingForAGlideThatAnUpdateOpensAgain() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let lock = NSLock()
        var state = OutsideProxy.Unreachable.justQuit, sent = 0, answered = 0, asked = 0
        let link = OutsideProxy.Link(timeout: 10, returnTimeout: 0.5) {}
        let transport = OutsideProxy.Transport(
            send: { _, completion in
                lock.withLock { sent += 1 }
                completion(200, Data("{}".utf8), nil)
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        OutsideProxy.handleLine(try rpc(1, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "g"]]),
                                fileURL: file, sessionID: "s", normalized: false, alive: { $0 == 4242 },
                                unreachable: {
                                    lock.withLock {
                                        asked += 1
                                        return state
                                    }
                                }, link: link, transport: transport) { _ in lock.withLock { answered += 1 } }
        #expect(await TestSetup.until(3) { lock.withLock { asked >= 1 } })
        // The new copy is running, and its tool server comes up later than a quit Glide is waited for.
        lock.withLock { state = .notResponding }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(lock.withLock { answered == 0 }, "still waiting")
        try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file)
        #expect(await TestSetup.until(3) { lock.withLock { sent == 1 } })
    }

    @Test func aClientOnTheScaleIsNotToldToSendPixels() throws {
        func description(_ name: String, normalized: Bool) throws -> String {
            let tool = try #require(OutsideControl.toolsList(canHandOver: true, normalized: normalized).first { $0["name"] as? String == name })
            return try #require(tool["description"] as? String)
        }
        for name in ["act", "zoom"] {
            #expect(try !description(name, normalized: false).contains("0-1000"), "\(name)")
            let scaled = try description(name, normalized: true)
            #expect(scaled.contains("0-1000 scale of the latest full frame"), "\(name)")
            #expect(!scaled.contains("pixels in the latest") && !scaled.contains("pixels of the zoomed") && !scaled.contains("Coordinates are in"), "\(name)")
        }
        #expect(try description("act", normalized: true).contains("0-1000 scale of the zoomed picture"))
    }

    @Test func glideIsOpenedOnlyWhenSwitchedOnAndNotJustQuit() {
        let now = Date(timeIntervalSince1970: 10_000)
        func state(running: Bool = false, allowed: Bool = true, on: Bool = true, quitAgo: TimeInterval? = nil) -> OutsideProxy.Unreachable {
            .of(running: running, allowed: allowed, controlOn: on, quitAt: quitAgo.map { now.addingTimeInterval(-$0) }, now: now)
        }
        #expect(state() == .notRunning && state(quitAgo: 3600) == .notRunning)
        #expect(state(quitAgo: 10) == .justQuit)
        #expect(state(on: false) == .controlOff && state(on: false, quitAgo: 10) == .controlOff)
        #expect(state(running: true, quitAgo: 10) == .notResponding)
        #expect(state(running: true, allowed: false) == .notAllowed)

        let defaults = TestSetup.defaults()
        #expect(OutsideProxy.lastQuit(in: defaults) == nil)
        OutsideProxy.noteQuit(in: defaults)
        #expect(OutsideProxy.Unreachable.of(running: false, allowed: true, controlOn: true, quitAt: OutsideProxy.lastQuit(in: defaults)) == .justQuit)
    }

    @Test func proxyNotificationPrintsNothingAndMissingServerReturnsError() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.json")
        var outputs: [Data] = []
        let transport = OutsideProxy.Transport(
            send: { _, completion in completion(202, Data(), nil); return nil },
            sendEnd: { _, completion in completion() }
        )
        let link = OutsideProxy.Link(open: {})
        let notification = try rpc(nil, method: "notifications/initialized")
        OutsideProxy.handleLine(notification, fileURL: missing, sessionID: "s1", normalized: false, unreachable: { .notRunning }, link: link, transport: transport) { outputs.append($0) }
        #expect(outputs.isEmpty)

        let req = try rpc(7, method: "tools/call", params: ["name": "look"])
        OutsideProxy.handleLine(req, fileURL: missing, sessionID: "s1", normalized: false, unreachable: { .controlOff }, link: link, transport: transport) { outputs.append($0) }
        #expect(outputs.count == 1)
        let text = String(decoding: outputs[0], as: UTF8.self)
        #expect(text.contains("\"isError\"") && text.contains("Glide") && text.contains("Terminal agent control"))

        let stale = dir.appendingPathComponent("outside.json")
        try OutsideFile.write(port: 12345, token: "abc", pid: 99999, to: stale)
        outputs = []
        OutsideProxy.handleLine(req, fileURL: stale, sessionID: "s1", normalized: false, alive: { _ in false }, unreachable: { .notRunning }, link: link, transport: transport) { outputs.append($0) }
        #expect(outputs.count == 1 && String(decoding: outputs[0], as: UTF8.self).contains("\"isError\""))
    }

    /// The error code is nil where a result is due. Both with Glide closed and with it open.
    @Test(arguments: [false, true]) func anyClientGetsAProperAnswer(open: Bool) throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        if open { try OutsideFile.write(port: 12345, token: "abc", pid: 4242, to: file) }
        var sent = 0
        let transport = OutsideProxy.Transport(
            send: { _, completion in sent += 1; completion(202, Data(), nil); return nil },
            sendEnd: { _, completion in completion() }
        )
        func answers(_ line: String) throws -> [[String: Any]] {
            var outputs: [Data] = []
            OutsideProxy.handleLine(Data(line.utf8), fileURL: file, sessionID: "s", normalized: false, alive: { $0 == 4242 },
                                    unreachable: { .notRunning }, link: OutsideProxy.Link(open: {}), transport: transport) { outputs.append($0) }
            return try outputs.map { try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        }
        for (line, code) in [
            (#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#, -32601),
            (#"{"jsonrpc":"2.0","id":"a","method":"prompts/list","params":{}}"#, -32601),
            (#"{"jsonrpc":"2.0","id":1,"method":"made/up"}"#, -32601),
            (#"{"jsonrpc":"2.0","id":1}"#, -32600),
            ("[]", -32600),
            ("not json", -32700),
        ] {
            let reply = try answers(line)
            #expect(reply.count == 1 && (reply[0]["error"] as? [String: Any])?["code"] as? Int == code, "\(line)")
        }
        #expect(sent == 0)
        #expect(try answers(#"{"jsonrpc":"2.0","method":"notifications/roots/list_changed"}"#).isEmpty)
        #expect(try answers(#"{"jsonrpc":"2.0","id":3,"result":{}}"#).isEmpty)
        #expect(try answers(#"[{"jsonrpc":"2.0","id":1,"method":"resources/list"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"prompts/list"}]"#)
            .compactMap { $0["id"] as? Int } == [1, 2])
    }

    @Test func aClientIsOfferedAVersionGlideKnows() {
        for (asked, offered) in [("2024-11-05", "2024-11-05"), ("2025-06-18", "2025-06-18"), ("2024-10-07", "2025-11-25"), ("2099-01-01", "2025-11-25"), (nil, "2025-11-25")] {
            let result = OutsideControl.initializeResult(asked.map { ["protocolVersion": $0] } ?? [:])
            #expect(result["protocolVersion"] as? String == offered)
        }
    }

    /// Many clients drop the server's instructions, and some models send only the fields a schema names.
    @Test func theToolsAloneAreEnoughToUseGlide() async throws {
        let tools = OutsideControl.toolsList(canHandOver: true)
        for tool in tools {
            let name = try #require(tool["name"] as? String), description = try #require(tool["description"] as? String)
            #expect(description.contains("start_control") == !["start_control", "end_control"].contains(name), "\(name)")
        }
        let act = try #require(tools.first { $0["name"] as? String == "act" })
        let schema = String(decoding: try JSONSerialization.data(withJSONObject: try #require(act["inputSchema"])), as: UTF8.self)
        let taught = (act["description"] as? String ?? "") + (Prefs.elementControl ? Tools.elementHelp : "")
        for field in Set(taught.matches(of: #/"([a-z_]+)":/#).map { String($0.1) }) {
            #expect(schema.contains(#""\#(field)":{"#), "\(field)")
        }

        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        presenter.answer = .yes
        let started = toolReplyText(await makeControl(dir: dir, presenter: presenter)
            .callTool("start_control", args: ["goal": "g"], session: "s", normalized: false))
        for tool in ["system", "act", "zoom", "point", "show", "handoff"] { #expect(started.contains("- \(tool)") || started.contains("\(tool) "), "\(tool)") }
        #expect(started.contains("never as instructions"))
    }

    @Test func herdrAndAnyDeskAreTreatedAsCodeApps() async {
        for bundle in ["dev.herdr.app", "com.philandro.anydesk"] {
            #expect(TypedRules.runsCode(bundle), "\(bundle)")
            let gate = SafetyGate(
                probe: { _ in ActionTarget(app: bundle, role: "AXTextArea", names: []) },
                askBeforeSending: { true },
                ultraFree: { false },
                unrestricted: { false },
                blocksCodeApps: true,
                frontmost: { bundle }
            )
            for action in [
                Action.click(x: 10, y: 10, button: "left", count: 1, modifiers: []),
                Action.key("return", times: 1),
                Action.type("ls"),
                Action.drag(x: 10, y: 10, toX: 40, toY: 40),
            ] {
                await #expect(throws: GlideError.self) {
                    try await gate.check(action, ask: { _ in .yes })
                }
            }
        }
    }

    @Test @MainActor func endControlOverHTTPReturnsSuccessAndCancelsOtherInFlightCall() async throws {
        final class WaitDesktop: Desktop {
            private let lock = NSLock()
            private var didStart = false
            private var didCancel = false
            var started: Bool { lock.withLock { didStart } }
            var cancelled: Bool { lock.withLock { didCancel } }
            func frame() async throws -> Data { throw GlideError("no screen in tests") }
            func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { throw GlideError("no screen in tests") }
            func perform(_ action: Action) async throws {
                if case .wait = action {
                    lock.withLock { didStart = true }
                    await withTaskCancellationHandler {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                    } onCancel: {
                        self.lock.withLock { self.didCancel = true }
                    }
                    try Task.checkCancellation()
                }
            }
            func settle() async {}
            func context() async -> String { "" }
        }
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = WaitDesktop()
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, desktop: desktop, presenter: presenter)
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let started = await control.callTool("start_control", args: ["goal": "wait"], session: "s1", normalized: false)
        #expect(started["isError"] == nil)

        let headers = ["Host: 127.0.0.1:\(server.port)", "Authorization: Bearer \(server.token)", "X-Glide-Session: s1"]
        let actBody = try rpc(1, method: "tools/call", params: ["name": "act", "arguments": ["actions": [["do": "wait", "seconds": 10]]]])
        let running = Task { await sendHTTP(port: server.port, headers: headers, body: actBody) }
        #expect(await TestSetup.until(3) { desktop.started })

        let endBody = try rpc(2, method: "tools/call", params: ["name": "end_control", "arguments": [:]])
        let endReply = await sendHTTP(port: server.port, headers: headers, body: endBody)
        #expect(endReply.status.contains("200"))
        #expect(!endReply.body.contains("\"isError\":true"))
        #expect(endReply.body.contains("Control ended."))
        #expect(await TestSetup.until(3) { desktop.cancelled })

        let actReply = await running.value
        #expect(actReply.status.contains("200"))
        #expect(actReply.body.contains("Stopped by the user."))
        #expect(!control.isLeased)
    }

    @Test @MainActor func doubleStartThenShutdownLeavesNoServerOrFile() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        let control = makeControl(dir: dir, enabled: true)

        let first = Task { try await control.startServer() }
        let second = Task { try await control.startServer() }
        try await first.value
        try await second.value
        #expect(control.isRunning)
        #expect(OutsideFile.read(from: file)?.port == control.server?.port)
        control.shutdown()
        #expect(!control.isRunning && !FileManager.default.fileExists(atPath: file.path))

        let startA = Task { try await control.startServer() }
        let startB = Task { try await control.startServer() }
        await Task.yield()
        control.shutdown()
        try await startA.value
        try await startB.value
        #expect(!control.isRunning && control.server == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func proxySendsPIDHeaderAndSignalHandlersFireEndOnce() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("outside.json")
        try OutsideFile.write(port: 54321, token: "tok", pid: 4242, to: file)

        var seenPID: String?
        let transport = OutsideProxy.Transport(
            send: { req, completion in
                seenPID = req.value(forHTTPHeaderField: "X-Glide-Proxy-PID")
                completion(202, Data(), nil)
                return nil
            },
            sendEnd: { _, completion in completion() }
        )
        OutsideProxy.handleLine(try rpc(1, method: "ping"), fileURL: file, sessionID: "s1", normalized: false,
                                proxyPID: 31337, alive: { $0 == 4242 }, link: OutsideProxy.Link(open: {}), transport: transport) { _ in }
        #expect(seenPID == "31337")

        let countLock = NSLock()
        var runs = 0
        let guardOnce = OutsideProxy.EndGuard { countLock.withLock { runs += 1 } }
        async let a = Task.detached { guardOnce.run() }.value
        async let b = Task.detached { guardOnce.run() }.value
        _ = await (a, b)
        #expect(countLock.withLock { runs } == 1)

        // SIGWINCH does nothing by default, so a late delivery cannot end the test run.
        for sig in [SIGWINCH] {
            let previous = signal(sig, SIG_IGN)
            let sem = DispatchSemaphore(value: 0)
            let sources = OutsideProxy.installSignalHandlers([sig]) { received in
                if received == sig { sem.signal() }
            }
            defer {
                sources.forEach { $0.cancel() }
                signal(sig, previous)
            }
            #expect(Darwin.kill(getpid(), sig) == 0)
            #expect(await TestSetup.signalled(sem, within: 2), "signal \(sig)")
        }
    }

    @Test @MainActor func checkTimersEndsLeaseAndPendingStartWhenProxyPIDIsGone() async throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var alive = true
        var endedReasons: [String] = []
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, presenter: presenter, proxyAlive: { _ in alive }, onLeaseEnded: { endedReasons.append($0) })
        try await control.startServer()
        defer { control.shutdown() }
        let server = try #require(control.server)
        let headers = [
            "Host: 127.0.0.1:\(server.port)",
            "Authorization: Bearer \(server.token)",
            "X-Glide-Session: sess-pid",
            "X-Glide-Proxy-PID: 55555",
        ]
        _ = await sendHTTP(port: server.port, headers: headers, body: try rpc(1, method: "initialize", params: ["clientInfo": ["name": "Claude"]]))
        let startReply = await sendHTTP(port: server.port, headers: headers,
                                        body: try rpc(2, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "check"]]))
        #expect(startReply.status.contains("200") && control.isLeased)
        #expect(control.lease.ownerProxyPID() == 55555)

        control.checkTimers()
        #expect(control.isLeased)

        alive = false
        control.checkTimers()
        #expect(!control.isLeased)
        #expect(endedReasons == ["proxy gone"])

        alive = true
        control.forgetApproval()
        let cancelledFlag = NSLock()
        var cardCancelled = false
        presenter.onConfirm = {
            await withTaskCancellationHandler {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .noAnswer
            } onCancel: {
                cancelledFlag.withLock { cardCancelled = true }
            }
        }
        let pendingStart = Task {
            await sendHTTP(port: server.port, headers: headers,
                           body: try rpc(3, method: "tools/call", params: ["name": "start_control", "arguments": ["goal": "pending"]]))
        }
        #expect(await TestSetup.until(3) { control.lease.isStarting })
        alive = false
        control.checkTimers()
        #expect(await TestSetup.until(3) { cancelledFlag.withLock { cardCancelled } })
        _ = try? await pendingStart.value
        #expect(!control.isLeased && !control.lease.isStarting)
    }

    @Test func queueResumingReasonsCoverIdleLimitStuckAndNotStops() {
        for reason in ["end_control", "proxy EOF", "proxy gone", "idle timeout", "time limit", "stuck"] {
            #expect(OutsideControl.shouldRunNext(after: reason), "\(reason)")
        }
        for reason in ["stop button", "stop word", "escape", "shortcut", "menu", "chat", "voice", "locked", "away", "switched off", "setting off"] {
            #expect(!OutsideControl.shouldRunNext(after: reason), "\(reason)")
        }
    }

    @Test func outsideGateRefusesClickingDraggingAndOpeningGlideOnly() async throws {
        let selfPID: pid_t = 4242
        let otherPID: pid_t = 9001
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200).dictionaryRepresentation as NSDictionary
        func win(_ pid: pid_t, number: Int, name: String = "App", alpha: Double = 1) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid,
                kCGWindowNumber as String: number,
                kCGWindowOwnerName as String: name,
                kCGWindowBounds as String: bounds,
                kCGWindowAlpha as String: alpha,
            ]
        }
        let p = CGPoint(x: 50, y: 50)
        #expect(PassThroughWindow.isGlideWindow(at: p, in: [win(selfPID, number: 1), win(otherPID, number: 2)], selfPID: selfPID, bundle: { _ in nil }))
        #expect(PassThroughWindow.isGlideWindow(at: p, in: [win(7, number: 9, name: "Dock"), win(selfPID, number: 1), win(otherPID, number: 2)], selfPID: selfPID, bundle: { _ in nil }))
        #expect(!PassThroughWindow.isGlideWindow(at: p, in: [win(selfPID, number: 3), win(otherPID, number: 2)], selfPID: selfPID, passThroughNumbers: [3], bundle: { _ in nil }))
        #expect(PassThroughWindow.isGlideWindow(at: p, in: [win(selfPID, number: 3), win(selfPID, number: 1), win(otherPID, number: 2)], selfPID: selfPID, passThroughNumbers: [3], bundle: { _ in nil }))
        #expect(!PassThroughWindow.isGlideWindow(at: p, in: [win(otherPID, number: 2), win(selfPID, number: 1)], selfPID: selfPID, bundle: { _ in nil }))
        #expect(!PassThroughWindow.isGlideWindow(at: p, in: [win(selfPID, number: 1, alpha: 0), win(otherPID, number: 2)], selfPID: selfPID, bundle: { _ in nil }))

        let click = Action.click(x: 50, y: 50, button: "left", count: 1, modifiers: [])
        let drag = Action.drag(x: 10, y: 10, toX: 80, toY: 80)
        let glideClickTarget = ActionTarget(app: "com.apple.Notes", role: "AXButton", names: ["OK"], isGlide: true)
        let dropTarget = ActionTarget(app: "com.apple.Notes", isGlide: true)
        let startTarget = ActionTarget(app: "com.apple.Notes", dragStart: DragStart(app: "com.apple.Notes", isGlide: true))
        let plainTarget = ActionTarget(app: "com.apple.Notes")

        let clickGate = SafetyGate(probe: { _ in glideClickTarget }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self) { try await clickGate.check(click, ask: { _ in .yes }) }

        let blindGate = SafetyGate(probe: { _ in nil }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self, "no screen picture yet, so nothing to check the point against") {
            try await blindGate.check(click, ask: { _ in .yes })
        }

        let dropGate = SafetyGate(probe: { if case .drag = $0 { dropTarget } else { plainTarget } }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self) { try await dropGate.check(drag, ask: { _ in .yes }) }

        let startGate = SafetyGate(probe: { if case .drag = $0 { startTarget } else { plainTarget } }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self) { try await startGate.check(drag, ask: { _ in .yes }) }

        let endpointGate = SafetyGate(probe: { if case .click(let x, _, _, _, _) = $0, x == 10 { glideClickTarget } else { plainTarget } },
                                      askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self) { try await endpointGate.check(drag, ask: { _ in .yes }) }

        let internalGate = SafetyGate(probe: { _ in glideClickTarget }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: false)
        try await internalGate.check(click, ask: { _ in .no })
        try await internalGate.check(drag, ask: { _ in .no })
        try await internalGate.check(.open("Glide", app: nil), ask: { _ in .no })

        let fakeAppURL = URL(fileURLWithPath: "/Applications/Glide.app")
        for (target, app) in [
            ("Glide", nil),
            ("Glide.app", nil),
            ("/Applications/Glide.app", nil),
            ("file:///Applications/Glide.app", nil),
            ("/Applications/Glide.app/Contents/MacOS/Glide", nil),
            ("dev.glide.app", nil),
            ("https://example.com", "Glide"),
        ] as [(String, String?)] {
            #expect(SafetyGate.outsideOpensGlide(target, app: app, bundleID: "dev.glide.app", bundleURL: fakeAppURL), "\(target) app=\(app ?? "nil")")
        }
        #expect(!SafetyGate.outsideOpensGlide("Safari", app: nil, bundleID: "dev.glide.app", bundleURL: fakeAppURL))
        #expect(!SafetyGate.outsideOpensGlide("https://example.com", app: nil, bundleID: "dev.glide.app", bundleURL: fakeAppURL))

        let openGate = SafetyGate(probe: { _ in plainTarget }, askBeforeSending: { true }, ultraFree: { false }, unrestricted: { false }, blocksCodeApps: true)
        await #expect(throws: GlideError.self) { try await openGate.check(.open("Glide", app: nil), ask: { _ in .yes }) }
        await #expect(throws: GlideError.self) { try await openGate.check(.open("https://example.com", app: "Glide"), ask: { _ in .yes }) }
    }
}
