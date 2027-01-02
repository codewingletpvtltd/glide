import CoreGraphics
import Foundation

enum MascotMood: String, CaseIterable {
    case resting, working, asking, paused, done, problem

    /// Never told by colour alone: each has a face and a sign of its own.
    var sign: String? {
        switch self {
        case .resting, .working: nil
        case .asking: "questionmark"
        case .paused: "pause.fill"
        case .done: "checkmark"
        case .problem: "exclamationmark"
        }
    }

    var spoken: String {
        switch self {
        case .resting: "ready"
        case .working: "working"
        case .asking: "needs you"
        case .paused: "paused"
        case .done: "done"
        case .problem: "had a problem"
        }
    }
}

/// What the mascot shows, without any window: the task's own state, and a card that is open on top of it.
struct MascotState: Equatable {
    static let mostSteps = 40
    /// A result longer than this opens the pad, where all of it can be read.
    static let longResult = 70
    static let answerCard = "Waiting for your answer"

    private var base = MascotMood.resting
    private var baseWords = ""
    /// A permission card is open. It is answered on the card, so the pad's box never closes it as a yes.
    private(set) var isCardOpen = false
    private(set) var steps: [String] = []
    /// What Glide wants to know, and answers to pick from. The task goes on once one is given.
    private(set) var question: String?
    private(set) var choices: [String] = []
    /// How the last task ended, in full.
    private(set) var result: String?
    /// Something said for a moment, such as a tip. What it stands over stays: a question must not go with it.
    var message: String?

    var mood: MascotMood { isCardOpen ? .asking : base }
    var words: String { isCardOpen ? Self.answerCard : message ?? baseWords }
    var isRunning: Bool { base == .working || base == .paused }
    var needsUser: Bool { mood == .asking }
    var spoken: String { words.isEmpty ? "Glide, \(mood.spoken)" : "Glide, \(mood.spoken). \(words)" }

    mutating func begin() { self = MascotState() }

    mutating func step(_ text: String) {
        (base, baseWords, question, choices, result) = (.working, text, nil, [], nil)
        note(text)
    }

    mutating func pause(_ text: String) { (base, baseWords) = (.paused, text) }

    mutating func card(open: Bool) { isCardOpen = open }

    /// `stopped`: by the user or unfinished, so there is nothing to celebrate.
    mutating func end(_ text: String, asks: Bool, choices: [String] = [], failed: Bool = false, stopped: Bool = false) {
        base = asks ? .asking : failed ? .problem : stopped ? .resting : .done
        baseWords = text.isEmpty ? (failed ? "Something went wrong" : stopped ? "Stopped" : "Done") : text
        question = asks ? text : nil
        self.choices = asks ? choices : []
        result = asks || text.isEmpty ? nil : text
        message = nil
        isCardOpen = false
    }

    /// Nobody answered: it no longer calls for the user, and what it asked can still be read.
    mutating func letGoOfQuestion() {
        guard question != nil else { return }
        (base, result, question, choices) = (.resting, question, nil, [])
    }

    /// The result has had its time. A question stays until it is answered.
    mutating func rest() {
        guard base != .asking else { return }
        (base, baseWords) = (.resting, "")
    }

    private mutating func note(_ text: String) {
        guard !text.isEmpty, steps.last != text else { return }
        steps = Array((steps + [text]).suffix(Self.mostSteps))
    }
}

/// Where the mascot and what belongs to it go, in screen coordinates (bottom-left origin).
enum MascotPlace {
    static let size = CGSize(width: 92, height: 92)
    /// As shares of the room it can move in, so that it fits any display. Bottom right until the user moves it.
    static let standard = CGPoint(x: 1, y: 0)

    private static func room(_ area: CGRect) -> CGRect {
        CGRect(x: area.minX + 8, y: area.minY + 8, width: max(0, area.width - size.width - 16), height: max(0, area.height - size.height - 16))
    }

    static func frame(_ share: CGPoint, in area: CGRect) -> CGRect {
        let room = room(area)
        let x = min(max(share.x, 0), 1), y = min(max(share.y, 0), 1)
        return CGRect(origin: CGPoint(x: (room.minX + x * room.width).rounded(), y: (room.minY + y * room.height).rounded()), size: size)
    }

    static func share(of frame: CGRect, in area: CGRect) -> CGPoint {
        let room = room(area)
        func part(_ v: CGFloat, _ low: CGFloat, _ length: CGFloat) -> CGFloat { length > 0 ? min(max((v - low) / length, 0), 1) : 0 }
        return CGPoint(x: part(frame.minX, room.minX, room.width), y: part(frame.minY, room.minY, room.height))
    }

    /// Its words, on the side with more room.
    static func bubble(_ size: CGSize, beside mascot: CGRect, in area: CGRect) -> CGRect {
        let x = mascot.midX > area.midX ? mascot.minX - size.width - 2 : mascot.maxX + 2
        return inside(CGRect(x: x, y: mascot.midY - size.height / 2, width: size.width, height: size.height), area)
    }

    /// The pad or a card, above the mascot or below it, and never over it.
    static func panel(_ size: CGSize, beside mascot: CGRect, in area: CGRect) -> CGRect {
        let x = mascot.midX > area.midX ? mascot.maxX - size.width : mascot.minX
        let above = area.maxY - mascot.maxY, below = mascot.minY - area.minY
        if max(above, below) >= size.height + 8 {
            return inside(CGRect(x: x, y: above >= below ? mascot.maxY + 6 : mascot.minY - size.height - 6, width: size.width, height: size.height), area)
        }
        // In the middle of a low display there is room only beside it.
        let beside = mascot.midX > area.midX ? mascot.minX - size.width - 6 : mascot.maxX + 6
        return inside(CGRect(x: beside, y: mascot.midY - size.height / 2, width: size.width, height: size.height), area)
    }

    private static func inside(_ r: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: min(max(r.minX, area.minX + 4), max(area.minX + 4, area.maxX - r.width - 4)).rounded(),
               y: min(max(r.minY, area.minY + 4), max(area.minY + 4, area.maxY - r.height - 4)).rounded(), width: r.width, height: r.height)
    }

    // MARK: Remembered for each display

    static let key = "mascotPlaces"

    static func saved(for display: String, in defaults: UserDefaults = .standard) -> CGPoint {
        guard let pair = (defaults.dictionary(forKey: key)?[display] as? [Double]), pair.count == 2, pair.allSatisfy(\.isFinite) else { return standard }
        return CGPoint(x: pair[0], y: pair[1])
    }

    static func save(_ share: CGPoint?, for display: String, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[display] = share.map { [Double($0.x), Double($0.y)] }
        defaults.set(all, forKey: key)
    }
}
