import Foundation

/// Where a task runs. Decided when it starts and kept until it ends, whatever the user switches meanwhile.
enum TaskPlace {
    case yourScreen, secondScreen

    /// An answer goes on with the task that asked, so it stays where that one was.
    static func choose(secondScreen: Bool, answering: Bool, last: TaskPlace) -> TaskPlace {
        answering ? last : secondScreen ? .secondScreen : .yourScreen
    }
}

extension NativeAction {
    /// Whether it leaves the user's screen and the app they are in alone.
    var fitsBesideUser: Bool {
        switch self {
        case .findFiles, .setVolume, .changeVolume, .mute, .darkMode, .media: true
        default: false
        }
    }
}

/// What the agent and its tools see and touch: the user's screen, or Glide's hidden one.
final class TaskDesktop: Desktop {
    private let users: Desktop
    private let second: Desktop
    /// Takes one picture of the user's display.
    private let glance: () async -> Data?
    private let lock = NSLock()
    private var current = TaskPlace.yourScreen
    private var glanced = false
    /// The last task's windows going home. A step on the user's screen could otherwise land in one that is still hidden.
    private var tidying: Task<Void, Never>?

    private let hasEnded: () -> Bool

    init(users: Desktop, second: Desktop, hasEnded: @escaping () -> Bool = { false }, glance: @escaping () async -> Data? = { nil }) {
        self.hasEnded = hasEnded
        self.users = users
        self.second = second
        self.glance = glance
    }

    var place: TaskPlace { lock.withLock { current } }
    /// What the safety gate goes by. The place stays after a task, for an answer that goes on with it, while the user's own
    /// commands in between act on their screen and are judged by what is there.
    var isAtWorkBesideUser: Bool { place == .secondScreen && !hasEnded() }
    private var base: Desktop { place == .secondScreen ? second : users }

    func begin(_ place: TaskPlace, answering: Bool = false, after tidying: Task<Void, Never>? = nil) {
        lock.withLock {
            self.tidying = tidying
            current = place
            glanced = answering
        }
    }

    var isBesideUser: Bool { base.isBesideUser }
    func usersScreen() async -> Data? {
        let isDue = lock.withLock { () -> Bool in
            defer { glanced = true }
            return current == .secondScreen && !glanced
        }
        return isDue ? await glance() : nil
    }

    private func tidied() async { await lock.withLock { tidying }?.value }

    func waitUntilUsable() async throws {
        await tidied()
        try await base.waitUntilUsable()
    }
    func frame() async throws -> Data {
        await tidied()
        return try await base.frame()
    }
    func capture() async throws -> Data { try await base.capture() }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await base.zoom(x: x, y: y, width: width, height: height) }
    func perform(_ action: Action) async throws {
        await tidied()
        try await base.perform(action)
    }
    func settle() async { await base.settle() }
    func showToUser() async throws { try await base.showToUser() }
    func takeBack() async { await base.takeBack() }
    func context() async -> String { await base.context() }
    func use(display number: Int) async throws { try await base.use(display: number) }
    func elements() async -> ElementTable? { await base.elements() }
    func blocker(of id: Int, listed: UIElement) async -> String? { await base.blocker(of: id, listed: listed) }
    func frameBounds() -> CGRect? { base.frameBounds() }
    func captureGeneration() -> Int { base.captureGeneration() }
    func refusal(for action: Action) async -> String? { await base.refusal(for: action) }
    func focusLanded(x: Double, y: Double) async -> Bool { await base.focusLanded(x: x, y: y) }
    func takeKeyboardFromGlide() async throws { try await base.takeKeyboardFromGlide() }
    func addressBarHasKeyboard() async -> Bool? { await base.addressBarHasKeyboard() }
    func fieldValue(of id: Int) async -> String? { await base.fieldValue(of: id) }
    func select(_ range: NSRange, in id: Int) async throws { try await base.select(range, in: id) }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws { try await base.menu(path, check: check) }
}
