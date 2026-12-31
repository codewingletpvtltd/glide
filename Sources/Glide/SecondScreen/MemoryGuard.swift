import Foundation

/// How short of memory the Mac is, as macOS sees it for all apps together.
enum MemoryLevel: Int32, Comparable {
    case normal = 1, warning = 2, critical = 4

    static func < (a: MemoryLevel, b: MemoryLevel) -> Bool { a.rawValue < b.rawValue }

    /// Normal where macOS does not say: a task must not be held up by an unreadable number.
    static func now() -> MemoryLevel {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return MemoryLevel(rawValue: level) ?? .normal
    }
}

/// What a task on the second screen may do at the present memory level.
struct MemoryRule {
    enum Advice: Equatable {
        case go
        /// Fewer pictures, nothing kept that can be made again, no further app.
        case lean
        /// The step in hand ends, and no other begins.
        case pause
        /// Paused too long: the task ends and its windows are put back.
        case stop
    }

    static let calmFor: TimeInterval = 30
    /// Below the ten minutes after which the AI gives up on a tool call.
    static let longestPause: TimeInterval = 540

    private var pausedAt: Date?
    private var normalSince: Date?

    mutating func advice(_ level: MemoryLevel, at now: Date) -> Advice {
        guard let since = pausedAt else {
            guard level == .critical else { return level == .warning ? .lean : .go }
            pausedAt = now
            return .pause
        }
        guard level == .normal else {
            normalSince = nil
            return now.timeIntervalSince(since) >= Self.longestPause ? .stop : .pause
        }
        let calm = normalSince ?? now
        normalSince = calm
        // Memory often frees up for a second and is gone again as soon as work goes on.
        guard now.timeIntervalSince(calm) >= Self.calmFor else { return .pause }
        self = MemoryRule()
        return .go
    }
}
