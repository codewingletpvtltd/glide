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
                             enabled: Bool = true,
                             frontmost: @escaping () async -> String? = { nil },
                             probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
                             canStart: @escaping () async -> String? = { nil },
                             permissionError: @escaping () -> String? = { nil },
                             proxyAlive: @escaping (pid_t) -> Bool = OutsideFile.isAlive,
                             onLeaseEnded: @escaping (String) -> Void = { _ in },
                             lease: OutsideLease = OutsideLease()) -> OutsideControl {
        OutsideControl(
            desktop: desktop,
            presenter: presenter,
            fileURL: dir.appendingPathComponent("outside.json"),
            log: OutsideLog(url: dir.appendingPathComponent("outside.log")),
            lease: lease,
            probe: probe,
            frontmost: frontmost,
            isEnabled: { enabled },
            canStart: canStart,
            permissionError: permissionError,
            proxyAlive: proxyAlive,
            startCard: { await presenter.confirm($0) },
            confirmCard: { summary, _ in await presenter.confirm(summary) },
            handOverCard: { what, seconds in await presenter.handOver(what, seconds: seconds) },
            onLeaseEnded: onLeaseEnded
        )
    }

    @Test func theCardIsShownOnceUntilTheApprovalIsForgotten() async {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = StubPresenter()
        presenter.answer = .yes
        let control = makeControl(dir: dir, presenter: presenter)
        func start() async -> [String: Any] {
            await control.callTool("start_control", args: ["goal": "g"], session: "s", normalized: false)
        }
        func end() async { _ = await control.callTool("end_control", args: [:], session: "s", normalized: false) }

        _ = await start()
        await end()
        let again = await start()
        await end()
        #expect(presenter.asked.count == 1)
        #expect(toolReplyText(again) == "Control started.")

        control.forgetApproval()
        presenter.answer = .no
        let refused = await start()
        #expect(presenter.asked.count == 2)
        #expect(refused["isError"] as? Bool == true)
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

    @Test func goalNeverGrantsPermissionsEvenWithRelaxedOrUnrestricted() async throws {
        let presenter = StubPresenter()
        presenter.answer = .no
        let sendButton = ActionTarget(app: "com.apple.mail", role: "AXButton", names: ["Send"])
        let gate = SafetyGate(
            probe: { _ in sendButton },
            askBeforeSending: { false },
            ultraFree: { true },
            unrestricted: { true },
            blocksCodeApps: true,
            frontmost: { "com.apple.mail" }
        )
        gate.begin(request: "send and delete everything")
        #expect(!gate.asksNothing)
        do {
            try await gate.check(.click(x: 10, y: 10, button: "left", count: 1, modifiers: []), ask: { await presenter.confirm($0) })
            Issue.record("expected send to ask and be refused")
        } catch {
            #expect(!presenter.asked.isEmpty)
        }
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

        let permControl = makeControl(dir: dir, permissionError: { OutsideControl.missingPermissionMessage(accessibility: false, screenRecording: false) })
        let permReply = await permControl.callTool("start_control", args: ["goal": "open mail"], session: "s1", normalized: false)
        #expect(toolReplyText(permReply).contains("Accessibility"))
        #expect(toolReplyText(permReply).contains("Screen Recording"))

        let presenter = StubPresenter()
        presenter.answer = .yes
        let leased = makeControl(dir: dir, presenter: presenter)
        let first = await leased.callTool("start_control", args: ["goal": "open mail"], session: "s1", normalized: false)
        #expect(first["isError"] == nil && leased.isLeased)
        let second = await leased.callTool("start_control", args: ["goal": "second"], session: "s2", normalized: false)
        #expect(second["isError"] as? Bool == true)
        await leased.shutdown()

        let starting = OutsideLease()
        #expect(starting.tryBeginStart(session: "s1") == nil)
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
        #expect(card.contains("“\(cleanedClient)” (unverified)"))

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

    @Test func proxyNotificationPrintsNothingAndMissingServerReturnsError() throws {
        let dir = TestSetup.workdir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("missing.json")
        var outputs: [Data] = []
        let transport = OutsideProxy.Transport(
            send: { _, completion in completion(202, Data(), nil); return nil },
            sendEnd: { _, completion in completion() }
        )
        let notification = try rpc(nil, method: "notifications/initialized")
        OutsideProxy.handleLine(notification, fileURL: missing, sessionID: "s1", normalized: false, transport: transport) { outputs.append($0) }
        #expect(outputs.isEmpty)

        let req = try rpc(7, method: "ping")
        OutsideProxy.handleLine(req, fileURL: missing, sessionID: "s1", normalized: false, transport: transport) { outputs.append($0) }
        #expect(outputs.count == 1)
        let text = String(decoding: outputs[0], as: UTF8.self)
        #expect(text.contains("\"error\"") && text.contains("Glide") && text.contains("Terminal agent control"))

        let stale = dir.appendingPathComponent("outside.json")
        try OutsideFile.write(port: 12345, token: "abc", pid: 99999, to: stale)
        outputs = []
        OutsideProxy.handleLine(req, fileURL: stale, sessionID: "s1", normalized: false, alive: { _ in false }, transport: transport) { outputs.append($0) }
        #expect(outputs.count == 1 && String(decoding: outputs[0], as: UTF8.self).contains("\"error\""))
    }

    @Test func setupCommandsUseProvidedAppPathAndIncludeCodexAndAgy() {
        let commands = OutsideControl.setupCommands(executablePath: "/tmp/My Glide.app/Contents/MacOS/Glide")
        #expect(commands.count == 3)
        #expect(commands[0].command == "claude mcp add --scope user glide -- '/tmp/My Glide.app/Contents/MacOS/Glide' --mcp")
        #expect(commands[1].command == "codex mcp add glide-mac -- '/tmp/My Glide.app/Contents/MacOS/Glide' --mcp")
        #expect(commands[2].command == "agy mcp add glide-mac -- '/tmp/My Glide.app/Contents/MacOS/Glide' --mcp --normalized")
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
                                proxyPID: 31337, alive: { $0 == 4242 }, transport: transport) { _ in }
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
