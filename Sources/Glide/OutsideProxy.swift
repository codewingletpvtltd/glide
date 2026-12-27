import Foundation

/// Stdio-to-localhost MCP proxy started by `Glide --mcp [--normalized]` before NSApplication exists.
enum OutsideProxy {
    static let requestTimeout: TimeInterval = 660
    static let endTimeout: TimeInterval = 2
    private static let maxLineBytes = 16_000_000
    static let unavailableMessage = "Open Glide and turn on \(OutsideText.toggleLabel) in Settings."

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

        let endGuard = EndGuard {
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
                               transport: transport, output: writeStdout)
                }
                continue
            }
            if n < 0 && errno == EINTR { continue }
            break
        }
        if !buffer.isEmpty {
            handleLine(buffer, fileURL: fileURL, sessionID: sessionID, normalized: normalized,
                       transport: transport, output: writeStdout)
        }

        if !endGuard.run() { endGuard.wait(timeout: endTimeout + 0.5) }
        signalSources.forEach { $0.cancel() }
        return 0
    }

    static func handleLine(_ rawLine: Data, fileURL: URL, sessionID: String, normalized: Bool,
                           proxyPID: pid_t = getpid(),
                           alive: (pid_t) -> Bool = OutsideFile.isAlive,
                           transport: Transport, output: @escaping (Data) -> Void) {
        let trimmed = rawLine.trimmingWhitespace()
        guard !trimmed.isEmpty else { return }
        guard let obj = try? JSONSerialization.jsonObject(with: trimmed) as? [String: Any] else { return }
        let requestID = obj["id"]
        let isRequest = requestID != nil
        guard let info = OutsideFile.read(from: fileURL), alive(info.pid) else {
            if isRequest, let error = jsonRPCError(id: requestID, code: -32001, message: unavailableMessage) {
                output(error)
            }
            return
        }
        let path = normalized ? "/mcp/normalized" : "/mcp"
        guard let url = URL(string: "http://127.0.0.1:\(info.port)\(path)") else {
            if isRequest, let error = jsonRPCError(id: requestID, code: -32001, message: unavailableMessage) {
                output(error)
            }
            return
        }
        var req = URLRequest(url: url, timeoutInterval: requestTimeout)
        req.httpMethod = "POST"
        req.httpBody = trimmed
        req.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
        req.setValue("127.0.0.1:\(info.port)", forHTTPHeaderField: "Host")
        req.setValue(sessionID, forHTTPHeaderField: "X-Glide-Session")
        req.setValue("\(proxyPID)", forHTTPHeaderField: "X-Glide-Proxy-PID")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = transport.send(req) { status, data, error in
            guard isRequest else { return }
            if let error {
                let ns = error as NSError
                let message = ns.code == NSURLErrorCannotConnectToHost || ns.code == NSURLErrorNetworkConnectionLost
                    ? unavailableMessage : "Glide did not respond: \(error.localizedDescription)"
                if let payload = jsonRPCError(id: requestID, code: -32001, message: message) { output(payload) }
                return
            }
            guard let status else {
                if let payload = jsonRPCError(id: requestID, code: -32001, message: unavailableMessage) { output(payload) }
                return
            }
            if status == 401 || status == 403 || status == 404 {
                if let payload = jsonRPCError(id: requestID, code: -32001, message: unavailableMessage) { output(payload) }
                return
            }
            guard status == 200, let data, !data.isEmpty,
                  (try? JSONSerialization.jsonObject(with: data)) != nil
            else {
                if let payload = jsonRPCError(id: requestID, code: -32001, message: "Glide returned an invalid response.") {
                    output(payload)
                }
                return
            }
            output(data)
        }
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
