import Foundation
import Network
import os

/// The smallest MCP server Claude Code will talk to: JSON-RPC over HTTP POST on localhost, bearer token.
final class MCPServer {
    private struct ActiveCall {
        let task: Task<Void, Never>
        let connection: ObjectIdentifier
        let session: String
        let requestID: String?
        let isEndControl: Bool
        var suppressReply = false
    }

    let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    private(set) var port: UInt16 = 0
    private static let maxHeaders = 64 * 1024
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "glide.mcp")
    let tools: Tools
    private let outside: OutsideControl?
    private var calls: [UUID: ActiveCall] = [:]
    private let held = OSAllocatedUnfairLock(initialState: false)

    /// While the AI writes a summary of a long chat, every tool call is refused before it does anything.
    func holdTools(_ on: Bool) { held.withLock { $0 = on } }

    init(tools: Tools, outside: OutsideControl? = nil) {
        self.tools = tools
        self.outside = outside
    }

    deinit { listener?.cancel() }

    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.stateUpdateHandler = { [weak self, weak c] state in
                guard let self, let c else { return }
                switch state {
                case .failed, .cancelled:
                    self.cancelCalls(for: c)
                default: break
                }
            }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        port = try await withCheckedThrowingContinuation { cont in
            l.stateUpdateHandler = { [weak l] state in
                switch state {
                case .ready:
                    l?.stateUpdateHandler = nil
                    cont.resume(returning: l?.port?.rawValue ?? 0)
                // Left waiting, it may never be ready; the caller tries again.
                case .failed(let e), .waiting(let e):
                    l?.stateUpdateHandler = nil
                    l?.cancel()
                    cont.resume(throwing: e)
                default: break
                }
            }
            l.start(queue: queue)
        }
    }

    func cancelCalls() {
        tools.dropRecording()
        queue.async {
            for call in self.calls.values where !call.isEndControl {
                call.task.cancel()
            }
            // An act finishing its click just now may have started a recording after the first drop.
            self.tools.dropRecording()
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.calls.values.forEach { $0.task.cancel() }
            self.calls.removeAll()
        }
    }

    private func cancelCalls(for connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        for id in Array(calls.keys) where calls[id]?.connection == key {
            calls[id]?.suppressReply = true
            calls[id]?.task.cancel()
        }
    }

    private func cancelCall(session: String, requestID: String) {
        for id in Array(calls.keys) where calls[id]?.session == session && calls[id]?.requestID == requestID {
            calls[id]?.suppressReply = true
            calls[id]?.task.cancel()
        }
    }

    private static func validPID(_ raw: String?) -> pid_t? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 12,
              raw.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let value = Int32(raw), value > 0
        else { return nil }
        return pid_t(value)
    }

    static func requestIDKey(_ id: Any?) -> String? {
        guard let id, !(id is NSNull) else { return nil }
        if let s = id as? String { return "s:\(s)" }
        if let n = id as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "b:\(n.boolValue)" }
            return "n:\(n.stringValue)"
        }
        return nil
    }

    private static func validSession(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 128 else { return nil }
        let ok = raw.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
        return ok ? raw : nil
    }

    private func read(_ c: NWConnection, _ buffered: Data) {
        var buffer = buffered
        let end = buffer.range(of: Data("\r\n\r\n".utf8))
        // Any local program can connect, so what it sends before showing the token is limited.
        guard buffer.distance(from: buffer.startIndex, to: end?.lowerBound ?? buffer.endIndex) <= Self.maxHeaders else { c.cancel(); return }
        if let end {
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let lines = head.components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            var hostValues: [String] = []
            var originPresent = false
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "origin" { originPresent = true }
                if key == "host" { hostValues.append(value) }
                headers[key] = value
            }
            if outside != nil, !OutsideControl.allowsHTTPHeaders(originPresent: originPresent, hostValues: hostValues, port: port) {
                send(c, status: "403 Forbidden", body: Data(), close: true) { c.cancel() }
                return
            }
            guard headers["authorization"] == "Bearer \(token)" else {
                send(c, status: "401 Unauthorized", body: Data(), close: outside != nil) { c.cancel() }
                return
            }
            let length = Int(headers["content-length"] ?? "") ?? 0
            guard length >= 0, length < 16_000_000 else { c.cancel(); return }
            if buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length {
                let bodyEnd = buffer.index(end.upperBound, offsetBy: length)
                let body = Data(buffer[end.upperBound..<bodyEnd])
                let rest = Data(buffer[bodyEnd...])
                let requestLine = lines.first ?? ""
                guard requestLine.hasPrefix("POST ") else {
                    send(c, status: "405 Method Not Allowed", body: Data(), close: outside != nil) {
                        if self.outside != nil { c.cancel() } else { self.read(c, rest) }
                    }
                    return
                }
                let session = Self.validSession(headers["x-glide-session"]) ?? ""
                let proxyPID = Self.validPID(headers["x-glide-proxy-pid"])
                if let outside, let client = headers["x-glide-client"]?.removingPercentEncoding, !client.isEmpty {
                    outside.setClient(session: session, name: client)
                }
                if let outside, requestLine.hasPrefix("POST /mcp/end ") {
                    if !session.isEmpty { outside.sessionEnded(session) }
                    send(c, status: "200 OK", body: Data(#"{"ok":true}"#.utf8), close: true) { c.cancel() }
                    return
                }
                let normalized = requestLine.hasPrefix("POST /mcp/normalized ")
                if outside != nil, !normalized, !requestLine.hasPrefix("POST /mcp ") {
                    send(c, status: "404 Not Found", body: Data(), close: true) { c.cancel() }
                    return
                }
                let msgObj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                let msgID = msgObj.flatMap { Self.requestIDKey($0["id"]) }
                let isEndControl = outside != nil
                    && (msgObj?["method"] as? String) == "tools/call"
                    && ((msgObj?["params"] as? [String: Any])?["name"] as? String) == "end_control"
                let id = UUID()
                let connKey = ObjectIdentifier(c)
                let closeAfter = outside != nil
                let task = Task {
                    let reply = await self.handle(body, normalized: normalized, session: session, proxyPID: proxyPID)
                    self.queue.async {
                        guard let call = self.calls.removeValue(forKey: id) else {
                            if closeAfter { c.cancel() }
                            return
                        }
                        // A user's stop still gets a reply; a call the client cancelled does not.
                        guard !call.suppressReply else {
                            if closeAfter { c.cancel() }
                            return
                        }
                        self.send(c, status: reply == nil ? "202 Accepted" : "200 OK", body: reply ?? Data(), close: closeAfter) {
                            if closeAfter { c.cancel() } else { self.read(c, rest) }
                        }
                    }
                }
                calls[id] = ActiveCall(task: task, connection: connKey, session: session, requestID: msgID, isEndControl: isEndControl)
                if closeAfter { watchDisconnect(c, callID: id) }
                return
            }
        }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { buffer.append(data) }
            if error != nil || (done && data == nil) { c.cancel(); return }
            self.read(c, buffer)
        }
    }

    private func watchDisconnect(_ c: NWConnection, callID: UUID) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak c] data, _, done, error in
            guard let self, let c else { return }
            guard let call = self.calls[callID] else { return }
            if error != nil || (done && data == nil) {
                call.task.cancel()
                c.cancel()
            } else {
                self.watchDisconnect(c, callID: callID)
            }
        }
    }

    private func send(_ c: NWConnection, status: String, body: Data, close: Bool = false, then: @escaping () -> Void) {
        let connection = close ? "Connection: close\r\n" : ""
        var out = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n\(connection)Content-Length: \(body.count)\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { error in
            if error != nil { c.cancel() } else { then() }
        })
    }

    /// `normalized`: the client (Gemini through agy) gives coordinates on a 0-1000 scale; Tools converts them.
    private func handle(_ body: Data, normalized: Bool, session: String, proxyPID: pid_t?) async -> Data? {
        if let outside, let proxyPID, !session.isEmpty {
            outside.setProxyPID(session: session, pid: proxyPID)
        }
        guard let msg = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = msg["method"] as? String
        else { return nil }
        let params = msg["params"] as? [String: Any] ?? [:]
        guard let id = msg["id"] else {
            if outside != nil, method == "notifications/cancelled", let target = Self.requestIDKey(params["requestId"]) {
                queue.async { self.cancelCall(session: session, requestID: target) }
            }
            return nil
        }
        var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            if let outside, let client = (params["clientInfo"] as? [String: Any])?["name"] as? String {
                outside.setClient(session: session, name: client)
            }
            response["result"] = outside != nil ? OutsideControl.initializeResult(params) : [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "glide", "version": "1.0"],
            ] as [String: Any]
        case "ping":
            response["result"] = [String: Any]()
        case "tools/list":
            response["result"] = ["tools": outside?.toolsList(normalized: normalized) ?? tools.available]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            if let outside {
                response["result"] = await outside.callTool(name, args: args, session: session, normalized: normalized)
            } else if held.withLock({ $0 }) {
                response["result"] = ["content": [["type": "text", "text": "Not done: the task is paused while this conversation is summarised."]],
                                      "isError": true] as [String: Any]
            } else {
                response["result"] = await tools.call(name, args, normalized: normalized)
            }
        default:
            response["error"] = ["code": -32601, "message": "method not found"] as [String: Any]
        }
        return try? JSONSerialization.data(withJSONObject: response)
    }
}
