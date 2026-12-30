import AppKit

// Settings > Connectors > Check my terminal setup: whether each connected agent can reach Glide, and what to fix.

/// Talks to `Glide --mcp` as an agent does, up to the running app, without starting control.
enum SetupProbe {
    enum Answer: Equatable {
        case works
        /// The command itself gave no usable answer.
        case silent
        /// The command answers, but its messages do not get through to the running app.
        case cutOff
    }

    /// No such tool exists. The proxy answers a handshake by itself, so only a tool call shows that the app is reached,
    /// and the app refuses an unknown name before it looks at control, permission or cards.
    static let tool = "setup_check"

    static let requests: [[String: Any]] = [
        ["jsonrpc": "2.0", "id": 1, "method": "initialize",
         "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "glide-setup-check", "version": "1"]] as [String: Any]],
        ["jsonrpc": "2.0", "method": "notifications/initialized"],
        ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
        ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": tool, "arguments": [String: Any]()] as [String: Any]],
    ]

    static func answer(_ replies: [Int: [String: Any]]) -> Answer {
        let result = { (id: Int) in replies[id]?["result"] as? [String: Any] }
        let tools = (result(2)?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        guard result(1)?["serverInfo"] != nil, tools.contains("start_control") else { return .silent }
        let said = (result(3)?["content"] as? [[String: Any]])?.first?["text"] as? String
        return said == OutsideControl.unavailable(tool) ? .works : .cutOff
    }

    /// Waits for the command: never on the main thread.
    static func run(_ binary: String, _ arguments: [String], within seconds: Double = 10) -> Answer {
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = arguments
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return .silent }
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        for request in requests {
            guard let line = try? JSONSerialization.data(withJSONObject: request) else { continue }
            try? input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))
        }
        let replies = read(output.fileHandleForReading, until: deadline)
        // The end of its input ends the command, but only once the answers are in: it drops what is still on its way.
        try? input.fileHandleForWriting.close()
        end(p)
        return answer(replies)
    }

    private static func read(_ handle: FileHandle, until deadline: TimeInterval) -> [Int: [String: Any]] {
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var replies: [Int: [String: Any]] = [:], buffer = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        while replies.count < 3, buffer.count < 4_000_000 {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let woken = poll(&ready, 1, Int32(left * 1000) + 1)
            if woken < 0, errno != EINTR { break }
            guard woken > 0 else { continue }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n == 0 { break }
            guard n > 0 else {
                if errno == EAGAIN || errno == EINTR { continue }
                break
            }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let reply = (try? JSONSerialization.jsonObject(with: Data(buffer[..<newline]))) as? [String: Any]
                buffer.removeSubrange(...newline)
                if let reply, let id = reply["id"] as? Int, (1...3).contains(id) { replies[id] = reply }
            }
        }
        return replies
    }

    /// Gives it as long as the proxy needs to say goodbye to the app, then ends it.
    private static func end(_ p: Process) {
        let deadline = ProcessInfo.processInfo.systemUptime + OutsideProxy.endTimeout + 1
        while p.isRunning, ProcessInfo.processInfo.systemUptime < deadline { usleep(5_000) }
        guard p.isRunning else { return }
        killpg(p.processIdentifier, SIGKILL)
        kill(p.processIdentifier, SIGKILL)
    }
}

/// What stands between one connected agent and the Mac, the first thing to fix first.
enum SetupCheck {
    /// The part that is the same for every agent.
    struct Mac: Equatable {
        var allowed = true
        var controlOn = true
        var controlFailed = false
        /// Titles of `Permission`.
        var missing: [String] = []

        @MainActor static func current() -> Mac {
            Mac(allowed: Prefs.outsideControlAllowed(), controlOn: Prefs.outsideControl, controlFailed: AppDelegate.outsideControlFailed,
                missing: Permission.all.filter { ["Accessibility", "Screen Recording"].contains($0.title) && !$0.granted() }.map(\.title))
        }
    }

    enum Fix: Equatable {
        case repair, turnOn, allow(String)

        var title: String {
            switch self {
            case .repair: return "Repair"
            case .turnOn: return "Turn on"
            case .allow: return "Allow"
            }
        }

        /// In full, for the tooltip and VoiceOver.
        func label(_ agent: TerminalAgent) -> String {
            switch self {
            case .repair: return "\(title) \(agent.name)"
            case .turnOn: return "\(title) \(OutsideText.toggleLabel)"
            case let .allow(permission): return "\(title) \(Permission.name(permission))"
            }
        }
    }

    struct Problem: Equatable {
        let text: String
        var fix: Fix?
    }

    /// An agent that has an entry for Glide, working or not.
    static func covers(_ status: Connectors.Status?) -> Bool {
        switch status {
        case nil, .notInstalled?, .link(.none)?: return false
        case .link?: return true
        }
    }

    static func problems(_ status: Connectors.Status, probe: SetupProbe.Answer?, mac: Mac, page: ControlPage = .current, settingsPath: String? = nil) -> [Problem] {
        var found: [Problem] = []
        if !mac.allowed { found.append(Problem(text: "Whoever manages this Mac turned \(OutsideText.toggleLabel) off.")) }
        switch status {
        case let .link(.stale(why)): found.append(Problem(text: why, fix: .repair))
        case .link(.unreadable): found.append(Problem(text: Connectors.unreadable(settingsPath)))
        default: break
        }
        if mac.allowed, !mac.controlOn {
            found.append(Problem(text: "\(OutsideText.toggleLabel) is off.", fix: .turnOn))
        } else if mac.allowed, mac.controlFailed {
            found.append(Problem(text: "\(OutsideText.toggleLabel) could not start.", fix: .turnOn))
        } else if mac.allowed, probe == .cutOff {
            found.append(Problem(text: "Glide does not answer it. Reopen Glide."))
        }
        if probe == .silent { found.append(Problem(text: "Glide did not start for it. Check again. If that does not help, install Glide again.")) }
        found += mac.missing.map {
            let how = $0 == "Accessibility" && page == .protectionOverride ? "Add it with + (if listed, remove it first) and choose \(ControlPage.choice)." : "Turn it on in System Settings, then reopen Glide."
            return Problem(text: "Glide needs \(Permission.name($0, page)). \(how)", fix: .allow($0))
        }
        return found
    }

    static func summary(agents: Int, broken: Int) -> String {
        if broken == 0 { return agents == 1 ? "The connected agent works." : "All \(agents) connected agents work." }
        return broken == 1 ? "1 agent needs a fix. Its row says what to do." : "\(broken) agents need a fix. Their rows say what to do."
    }
}
