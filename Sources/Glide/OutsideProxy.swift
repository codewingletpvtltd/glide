import AppKit

/// Stdio-to-localhost MCP proxy started by `Glide --mcp [--normalized]` before NSApplication exists.
enum OutsideProxy {
    static let requestTimeout: TimeInterval = 660
    static let endTimeout: TimeInterval = 2
    /// Clients give up on a server that does not answer its first messages within seconds.
    static let handshakeTimeout: TimeInterval = 5
    private static let maxLineBytes = 16_000_000

    /// Why a tool call could not reach the app.
    enum Unreachable {
        case notRunning, justQuit, controlOff, notAllowed, notResponding

        var message: String {
            switch self {
            case .notRunning: return "Glide is not running. Call start_control to open it. If that does not work, ask the user to open Glide."
            case .justQuit: return "Glide was quit a moment ago. Ask the user before you use it again, and to open Glide."
            case .controlOff: return "Glide is not running and \(OutsideText.toggleLabel) is off. Ask the user to open Glide and turn it on in Settings > Connectors."
            case .notAllowed: return "\(OutsideText.toggleLabel) is not allowed on this Mac. Whoever manages it turned this off."
            case .notResponding: return "Glide is open but not responding. Ask the user to quit Glide and open it again, then try again."
            }
        }

        static func current() -> Unreachable {
            let id = Bundle.main.bundleIdentifier ?? "dev.glide.app"
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != getpid() }
            return of(running: running, allowed: Prefs.outsideControlAllowed(), controlOn: Prefs.outsideControl,
                      quitAt: lastQuit())
        }

        static func of(running: Bool, allowed: Bool, controlOn: Bool, quitAt: Date?, now: Date = Date()) -> Unreachable {
            if !allowed { return .notAllowed }
            if running { return .notResponding }
            if !controlOn { return .controlOff }
            if let quitAt, (0..<justQuitFor).contains(now.timeIntervalSince(quitAt)) { return .justQuit }
            return .notRunning
        }
    }

    private static let quitKey = "quitAt"
    private static let justQuitFor: TimeInterval = 120

    /// Called as the app quits, so that no terminal agent opens it again right away.
    static func noteQuit(in defaults: UserDefaults = .standard) {
        defaults.set(Date(), forKey: quitKey)
        defaults.synchronize()
    }

    static func lastQuit(in defaults: UserDefaults = .standard) -> Date? { defaults.object(forKey: quitKey) as? Date }

    /// What one proxy remembers between messages, and how it brings Glide up for a start_control.
    final class Link: @unchecked Sendable {
        static let openTimeout: TimeInterval = 30
        /// Long enough for an update to put the new version in place and start it.
        static let returnTimeout: TimeInterval = 5
        private let queue = DispatchQueue(label: "glide.proxy.open")
        private let lock = NSLock()
        private var waiting: Set<String> = []
        private var clientName: String?
        private let open: () -> Void
        private let timeout: TimeInterval
        private let returnTimeout: TimeInterval

        init(timeout: TimeInterval = openTimeout, returnTimeout: TimeInterval = Link.returnTimeout,
             open: @escaping () -> Void = Link.openInBackground) {
            self.timeout = timeout
            self.returnTimeout = returnTimeout
            self.open = open
        }

        var client: String? {
            get { lock.withLock { clientName } }
            set { lock.withLock { clientName = newValue } }
        }

        func cancel(_ request: String) {
            _ = lock.withLock { waiting.remove(request) }
        }

        /// Drops what still waits, so that nothing is sent on a connection that is about to close.
        func close() {
            lock.withLock { waiting.removeAll() }
            queue.sync {}
        }

        /// Waits off the reading thread until `isUp`, one request at a time so that Glide is opened once.
        /// `then` is not called for a request cancelled meanwhile.
        func bringUp(for request: String, why: @escaping () -> Unreachable, isUp: @escaping () -> Bool, then: @escaping () -> Void) {
            _ = lock.withLock { waiting.insert(request) }
            queue.async {
                self.wait(for: request, why: why, isUp: isUp)
                if self.lock.withLock({ self.waiting.remove(request) }) != nil { then() }
            }
        }

        private func wait(for request: String, why: () -> Unreachable, isUp: () -> Bool) {
            func isWaiting() -> Bool { lock.withLock { waiting.contains(request) } }
            let start = ProcessInfo.processInfo.systemUptime
            var opened = false, quitSeen: TimeInterval?
            // The reason is read anew each time: an update quits Glide and opens it again while this waits.
            while isWaiting(), !isUp() {
                let now = ProcessInfo.processInfo.systemUptime
                let deadline: TimeInterval
                switch why() {
                case .notRunning:
                    if !opened { open() }
                    opened = true
                    deadline = start + timeout
                // Glide may have been opened a moment ago and still be starting.
                case .notResponding: deadline = start + timeout
                case .justQuit:
                    quitSeen = quitSeen ?? now
                    deadline = min(start + timeout, (quitSeen ?? now) + returnTimeout)
                case .controlOff, .notAllowed: return
                }
                guard now < deadline else { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }

        /// The copy this proxy belongs to, without bringing it to the front.
        static func openInBackground() {
            let app = Bundle.main.bundleURL
            guard app.pathExtension == "app" else { return }
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-g", app.path]
            // Its output must not land among the messages to the client.
            opener.standardInput = FileHandle.nullDevice
            opener.standardOutput = FileHandle.nullDevice
            opener.standardError = FileHandle.nullDevice
            // If it cannot run, the wait ends with the reason.
            try? opener.run()
        }
    }

    final class NoRedirectDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    struct Transport {
        var send: (_ request: URLRequest, _ completion: @escaping (Int?, Data?, Error?) -> Void) -> URLSessionDataTask?
        var sendEnd: (_ request: URLRequest, _ completion: @escaping () -> Void) -> Void
    }

    /// Runs a cleanup block at most once, letting late callers wait briefly for the first run to finish.
    final class EndGuard: @unchecked Sendable {
        private let lock = NSLock()
        private let done = DispatchGroup()
        private var started = false
        private let action: () -> Void

        init(_ action: @escaping () -> Void) {
            self.action = action
            done.enter()
        }

        @discardableResult
        func run() -> Bool {
            let first = lock.withLock { () -> Bool in
                defer { started = true }
                return !started
            }
            guard first else { return false }
            defer { done.leave() }
            action()
            return true
        }

        func wait(timeout: TimeInterval) {
            _ = done.wait(timeout: .now() + timeout)
        }
    }

    static func installSignalHandlers(_ signals: [Int32] = [SIGTERM, SIGINT, SIGHUP],
                                      queue: DispatchQueue = DispatchQueue(label: "glide.proxy.signal"),
                                      onSignal: @escaping (Int32) -> Void) -> [DispatchSourceSignal] {
        signals.map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { onSignal(sig) }
            source.resume()
            return source
        }
    }

    static func run(arguments: [String], fileURL: URL = OutsideFile.defaultURL) -> Int32 {
        let normalized = arguments.dropFirst().contains("--normalized")
        let sessionID = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let outputLock = NSLock()
        let activeLock = NSLock()
        var activeTasks: [UUID: URLSessionDataTask] = [:]

        let writeStdout: (Data) -> Void = { payload in
            var frame = payload
            frame.append(0x0A)
            outputLock.withLock {
                _ = frame.withUnsafeBytes { raw -> Bool in
                    guard let base = raw.baseAddress else { return false }
                    var sent = 0
                    while sent < raw.count {
                        let n = Darwin.write(STDOUT_FILENO, base.advanced(by: sent), raw.count - sent)
                        if n > 0 { sent += n; continue }
                        if n < 0 && errno == EINTR { continue }
                        return false
                    }
                    return true
                }
            }
        }

        let transport = Transport(
            send: { req, completion in
                let taskID = UUID()
                let task = session.dataTask(with: req) { data, response, error in
                    activeLock.withLock { activeTasks[taskID] = nil }
                    let status = (response as? HTTPURLResponse)?.statusCode
                    completion(status, data, error)
                }
                activeLock.withLock { activeTasks[taskID] = task }
                task.resume()
                return task
            },
            sendEnd: { req, completion in
                var endReq = req
                endReq.timeoutInterval = endTimeout
                let task = session.dataTask(with: endReq) { _, _, _ in completion() }
                task.resume()
            }
        )

        let link = Link()
        let endGuard = EndGuard {
            link.close()
            let pending = activeLock.withLock { () -> [URLSessionDataTask] in
                let list = Array(activeTasks.values)
                activeTasks.removeAll()
                return list
            }
            pending.forEach { $0.cancel() }
            endSessionOnEOF(fileURL: fileURL, sessionID: sessionID, transport: transport)
            session.invalidateAndCancel()
        }
        let signalSources = installSignalHandlers { sig in
            if !endGuard.run() {
                endGuard.wait(timeout: endTimeout + 0.5)
            }
            Darwin._exit(128 + sig)
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                if buffer.count > maxLineBytes, !buffer.contains(0x0A) {
                    buffer.removeAll(keepingCapacity: false)
                    continue
                }
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    handleLine(line, fileURL: fileURL, sessionID: sessionID, normalized: normalized,
                               link: link, transport: transport, output: writeStdout)
                }
                continue
            }
            if n < 0 && errno == EINTR { continue }
            break
        }
        if !buffer.isEmpty {
            handleLine(buffer, fileURL: fileURL, sessionID: sessionID, normalized: normalized,
                       link: link, transport: transport, output: writeStdout)
        }

        if !endGuard.run() { endGuard.wait(timeout: endTimeout + 0.5) }
        signalSources.forEach { $0.cancel() }
        return 0
    }

    static func handleLine(_ rawLine: Data, fileURL: URL, sessionID: String, normalized: Bool,
                           proxyPID: pid_t = getpid(),
                           alive: @escaping (pid_t) -> Bool = OutsideFile.isAlive,
                           unreachable: @escaping () -> Unreachable = Unreachable.current,
                           link: Link,
                           transport: Transport, output: @escaping (Data) -> Void) {
        let trimmed = rawLine.trimmingWhitespace()
        guard !trimmed.isEmpty else { return }
        func refuse(_ id: Any?, _ code: Int, _ message: String) { if let reply = jsonRPCError(id: id, code: code, message: message) { output(reply) } }
        guard let message = try? JSONSerialization.jsonObject(with: trimmed) else { return refuse(nil, -32700, "Parse error") }
        // Older clients may send several messages at once; each is answered on its own line.
        if let batch = message as? [[String: Any]], !batch.isEmpty {
            for one in batch {
                guard let line = try? JSONSerialization.data(withJSONObject: one) else { continue }
                handleLine(line, fileURL: fileURL, sessionID: sessionID, normalized: normalized, proxyPID: proxyPID, alive: alive,
                           unreachable: unreachable, link: link, transport: transport, output: output)
            }
            return
        }
        guard let obj = message as? [String: Any] else { return refuse(nil, -32600, "Invalid request") }
        let requestID = obj["id"]
        let isRequest = requestID != nil
        guard let method = obj["method"] as? String else {
            // An answer to a request Glide never made needs none.
            return obj["result"] == nil && obj["error"] == nil ? refuse(requestID, -32600, "Invalid request") : ()
        }
        if isRequest, !["initialize", "ping", "tools/list", "tools/call"].contains(method) {
            return refuse(requestID, -32601, "Method not found")
        }
        let handshake = handshakeResult(method, obj["params"] as? [String: Any] ?? [:], normalized: normalized)
        let answerItself: (String?) -> Void = { message in
            guard isRequest else { return }
            let result = handshake ?? (method == "tools/call" ? OutsideControl.error(message ?? unreachable().message) : nil)
            let reply = result.flatMap { jsonRPCResult(id: requestID, $0) }
                ?? jsonRPCError(id: requestID, code: -32001, message: message ?? unreachable().message)
            if let reply { output(reply) }
        }
        let params = obj["params"] as? [String: Any] ?? [:]
        if method == "initialize" { link.client = (params["clientInfo"] as? [String: Any])?["name"] as? String }
        if method == "notifications/cancelled", let cancelled = MCPServer.requestIDKey(params["requestId"]) { link.cancel(cancelled) }
        let app: () -> OutsideFileInfo? = { OutsideFile.read(from: fileURL).flatMap { alive($0.pid) ? $0 : nil } }
        let forward = {
            guard let info = app() else { return answerItself(nil) }
            send(trimmed, to: info, normalized: normalized, sessionID: sessionID, proxyPID: proxyPID, client: link.client,
                 timeout: handshake == nil ? requestTimeout : handshakeTimeout, transport: transport) { status, data, error in
                guard isRequest else { return }
                guard error == nil, let status, ![401, 403, 404].contains(status) else { return answerItself(nil) }
                guard status == 200, let data, !data.isEmpty,
                      (try? JSONSerialization.jsonObject(with: data)) != nil
                else { return answerItself("Glide returned an invalid response.") }
                output(data)
            }
        }
        // Only a start_control opens Glide: a client asks for the tools each time it starts, whether they are used or not.
        if app() == nil, method == "tools/call", params["name"] as? String == "start_control", let key = MCPServer.requestIDKey(requestID) {
            return link.bringUp(for: key, why: unreachable, isUp: { app() != nil }, then: forward)
        }
        forward()
    }

    private static func send(_ body: Data, to info: OutsideFileInfo, normalized: Bool, sessionID: String, proxyPID: pid_t, client: String?,
                             timeout: TimeInterval, transport: Transport, completion: @escaping (Int?, Data?, Error?) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(info.port)\(normalized ? "/mcp/normalized" : "/mcp")") else {
            return completion(nil, nil, nil)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
        req.setValue("127.0.0.1:\(info.port)", forHTTPHeaderField: "Host")
        req.setValue(sessionID, forHTTPHeaderField: "X-Glide-Session")
        req.setValue("\(proxyPID)", forHTTPHeaderField: "X-Glide-Proxy-PID")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Glide may have started after the client said its name.
        if let client = client.map({ OutsideText.cleanClient($0) })?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            req.setValue(client, forHTTPHeaderField: "X-Glide-Client")
        }
        _ = transport.send(req, completion)
    }

    static func endSessionOnEOF(fileURL: URL, sessionID: String, alive: (pid_t) -> Bool = OutsideFile.isAlive,
                                transport: Transport) {
        guard let info = OutsideFile.read(from: fileURL), alive(info.pid),
              let url = URL(string: "http://127.0.0.1:\(info.port)/mcp/end")
        else { return }
        var req = URLRequest(url: url, timeoutInterval: endTimeout)
        req.httpMethod = "POST"
        req.httpBody = Data("{}".utf8)
        req.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
        req.setValue("127.0.0.1:\(info.port)", forHTTPHeaderField: "Host")
        req.setValue(sessionID, forHTTPHeaderField: "X-Glide-Session")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let done = DispatchSemaphore(value: 0)
        transport.sendEnd(req) { done.signal() }
        _ = done.wait(timeout: .now() + endTimeout + 0.5)
    }

    /// What needs no running app, so a client that starts before Glide still learns the tools.
    private static func handshakeResult(_ method: String, _ params: [String: Any], normalized: Bool) -> [String: Any]? {
        switch method {
        case "initialize": return OutsideControl.initializeResult(params)
        case "ping": return [:]
        case "tools/list": return ["tools": OutsideControl.toolsList(canHandOver: true, normalized: normalized)]
        default: return nil
        }
    }

    static func jsonRPCResult(id: Any?, _ result: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result] as [String: Any])
    }

    static func jsonRPCError(id: Any?, code: Int, message: String) -> Data? {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": ["code": code, "message": message] as [String: Any],
        ]
        return try? JSONSerialization.data(withJSONObject: payload)
    }
}

private extension Data {
    func trimmingWhitespace() -> Data {
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        var start = startIndex
        var end = endIndex
        while start < end, whitespace.contains(self[start]) { start = index(after: start) }
        while end > start, whitespace.contains(self[index(before: end)]) { end = index(before: end) }
        return Data(self[start..<end])
    }
}
