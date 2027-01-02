import AppKit
import ApplicationServices
import CoreImage
import os

/// Glide's own hidden screen: it opens windows there and looks at them, while the user keeps their pointer, keyboard and
/// the app in front. For now it only opens and looks; clicking and typing there follow with their own safety checks.
///
/// Every step that adds, moves or gives back something runs in turn, so a task that starts while the last one is being
/// tidied up waits for that.
final class SecondScreenDesktop: Desktop, ProbedDesktop {
    private let lock = NSLock()
    private var turn: Task<Void, Never>?
    /// Ends each step of a task that is waiting or running, so that the end of a task does not wait for what it no longer needs.
    private var cancels: [UUID: () -> Void] = [:]
    /// No task is running, so nothing may bring the screen up. Work started before a stop can still arrive here.
    private var isOver = false
    private var tasks = 0
    /// The window the user has on their own screen for a step only they can do.
    private var lent: KeptWindow?
    /// It was left with them when the last task ended, and the task that goes on now needs it.
    private var recalls = false
    private var focus = FocusGuard()
    /// The app the user was in last, which is not one that came forward by itself.
    private var usersApp: pid_t?
    /// Something is being opened, which looks after the app in front itself.
    private var isOpening = false
    private var observer: NSObjectProtocol?
    private var screen: SecondScreen?
    private var watch: Task<Void, Never>?
    private var target: KeptWindow?
    /// Set as soon as the end begins, so that no new step still counts on the screen.
    private var ending = false
    private var memory = MemoryRule()
    /// Set once a pause for memory lasted too long, until the next task begins.
    private var outOfMemory = false
    /// When something was last opened, which takes a moment to show.
    private var openedAt = Date.distantPast
    private let reader = ElementReader()
    private let picture = ScreenPicture()
    private let keeper: WindowKeeper

    /// Asks whether Glide may use the user's only window of an app. Nobody to ask means no.
    var askToBorrow: (_ app: String) async -> Bool = { _ in false }
    /// Told when a task pauses because the Mac is short of memory, and when it goes on.
    var onLowMemory: (_ paused: Bool) async -> Void = { _ in }
    /// Told once the screen is there, which can be after the task that wanted it was stopped.
    var onScreen: () -> Void = {}
    var sessionUsable: () -> Bool = { MacDesktop.usable(CGSessionCopyCurrentDictionary() as? [String: Any]) }
    var memoryLevel: () -> MemoryLevel = MemoryLevel.now

    init(keeper: WindowKeeper = WindowKeeper()) {
        self.keeper = keeper
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.cameForward(app.processIdentifier)
        }
    }

    deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }

    private func cameForward(_ app: pid_t) {
        guard keeper.windows.contains(where: { $0.pid == app }), let id = lock.withLock({ isOpening || lent?.pid == app ? nil : screen?.id }) else {
            return lock.withLock { if !isOpening { usersApp = app } }
        }
        // ⌘Tab ends with letting go of ⌘.
        let byHand = UsersPlace.sinceClick < 1 && UsersPlace.clickedOwner() == app || UsersPlace.since(.flagsChanged) < 0.3
        // Asks the app, which may be slow, so never on the main thread this comes in on.
        Task.detached { [weak self] in
            // The app chooses its window a moment after it has come forward.
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, AppInput.isInFront(app) else { return }
            let hidden = self.hidden(on: id)
            let isHidden = UsersPlace.focusedWindow(of: app).flatMap(AppInput.number).map(hidden.contains) == true
            let back = self.lock.withLock { () -> pid_t? in
                if self.focus.cameForward(app, inHiddenWindow: isHidden, byHand: byHand) { return self.usersApp == app ? nil : self.usersApp }
                self.usersApp = app
                return nil
            }
            if let back { await UsersPlace.bringForward(back) } else if isHidden { await UsersPlace.keepKeysOut(of: hidden, in: app) }
        }
    }

    var isBesideUser: Bool { true }
    var isThere: Bool { lock.withLock { screen != nil } }
    var heldWindows: [KeptWindow] { keeper.windows }

    // MARK: The screen

    /// `keeps`: giving windows back, which nothing may break off half way.
    private func inTurn<T>(keeps: Bool = false, _ body: @escaping () async throws -> T) async throws -> T {
        let id = UUID()
        defer { lock.withLock { cancels[id] = nil } }
        let task = lock.withLock { () -> Task<T, Error> in
            let before = turn
            let task = Task {
                await before?.value
                try Task.checkCancellation()
                return try await body()
            }
            turn = Task { _ = await task.result }
            if !keeps { cancels[id] = { task.cancel() } }
            return task
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Where windows go: below the menu bar this display may have.
    static func room(on screen: CGRect) -> CGRect {
        CGRect(x: screen.minX + 20, y: screen.minY + 40, width: screen.width - 40, height: screen.height - 60)
    }

    func begin() {
        lock.withLock {
            memory = MemoryRule()
            outOfMemory = false
            isOver = false
            focus = FocusGuard()
            recalls = lent != nil
            tasks += 1
        }
    }

    /// Goes up with each task, for `tidy(after:)`.
    var task: Int { lock.withLock { tasks } }

    /// The task has ended. What it opened stays until `tidy`, for a request that goes on with it.
    func end() { lock.withLock { isOver = true } }
    var hasEnded: Bool { lock.withLock { isOver } }

    private func requireTask() throws { if lock.withLock({ isOver }) { throw CancellationError() } }

    /// The screen, made or made again if it is not there. Throws rather than work on a Mac that is locked or out of memory.
    private func ready() async throws -> SecondScreen {
        guard sessionUsable() else { throw GlideError("the Mac is locked, so nothing was done. Call look once the user is back.") }
        try await waitForMemory()
        try requireTask()
        await recall()
        if let there = lock.withLock({ ending ? nil : screen }), SecondScreen.isThere(there.id) { return there }
        let made = try await inTurn { try await self.bringUpScreen() }
        // Making it takes a second or two, and the task can have been stopped in that time.
        try Task.checkCancellation()
        try requireTask()
        return made
    }

    private func bringUpScreen() async throws -> SecondScreen {
        if let there = lock.withLock({ screen }), SecondScreen.isThere(there.id) { return there }
        guard SecondScreen.isAvailable else { throw GlideError("this version of macOS does not offer the hidden screen. Tell the user to turn Second screen off.") }
        // Creating it blocks for up to a few seconds, which the threads Swift shares out must not.
        let made = try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try SecondScreen() }) }
        }
        lock.withLock {
            screen = made
            watch?.cancel()
            watch = Task { [weak self] in await self?.keepWatch(over: made.id) }
        }
        picture.forget()
        onScreen()
        // After displays changed: what Glide held was moved onto the user's displays by macOS. Not given up half way, and
        // one that does not move stays noted, or its old place would be lost.
        let lent = lock.withLock { self.lent }
        let held = keeper.windows.filter { $0 != lent }
        if !held.isEmpty {
            await Task { for window in held { _ = await WindowMover.move(window, to: Self.room(on: made.bounds), inside: made.bounds) } }.value
        }
        return made
    }

    private func waitForMemory() async throws {
        let tooLong = GlideError("The Mac has been too short of memory to go on. Stop here and tell the user to close something and ask again.")
        var paused = false
        while true {
            try requireTask()
            if lock.withLock({ outOfMemory }) { throw tooLong }
            let level = memoryLevel()
            let advice = lock.withLock { memory.advice(level, at: Date()) }
            switch advice {
            case .go, .lean:
                if paused { await onLowMemory(false) }
                return
            case .stop:
                lock.withLock { outOfMemory = true }
                if paused { await onLowMemory(false) }
                throw tooLong
            case .pause:
                if !paused {
                    paused = true
                    await onLowMemory(true)
                }
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    try requireTask()
                } catch {
                    await onLowMemory(false)
                    throw error
                }
            }
        }
    }

    /// Looks after the windows between Glide's steps, once a second for as long as the screen is there.
    private func keepWatch(over id: CGDirectDisplayID) async {
        var ticks = 0
        while !Task.isCancelled {
            guard (try? await Task.sleep(nanoseconds: 1_000_000_000)) != nil, SecondScreen.isThere(id) else { return }
            ticks += 1
            if ticks % 60 == 0 { keeper.noteStillHeld() }
            let users = SecondScreen.active().filter { !SecondScreen.isHidden($0) }.map(CGDisplayBounds)
            if let pointer = CGEvent(source: nil)?.location, let back = FocusGuard.wayBack(for: pointer, hidden: CGDisplayBounds(id), displays: users) {
                CGWarpMouseCursorPosition(back)
            }
            // The user clicked the app in the Dock, say, and macOS chose the window they cannot see.
            if let app = Set(keeper.windows.map(\.pid)).first(where: AppInput.isInFront) { await UsersPlace.keepKeysOut(of: hidden(on: id), in: app) }
            guard !strays(on: id).isEmpty else { continue }
            // In turn, because a window Glide is just opening may come up here before it is known as Glide's.
            _ = try? await inTurn { await self.sendStraysBack(from: id) }
        }
    }

    /// Those of Glide's windows that really are on the hidden display. One that would not move there is still in the user's sight.
    private func hidden(on id: CGDirectDisplayID) -> Set<CGWindowID> {
        let all = WindowMover.strays(on: CGDisplayBounds(id), in: WindowMover.listed() ?? [], kept: [])
        return Set(keeper.windows.map(\.id)).intersection(all.map(\.window.id))
    }

    private func strays(on id: CGDirectDisplayID) -> [(pid: pid_t, window: WindowMover.Listed)] {
        let kept = Set(keeper.windows.map(\.id))
        return WindowMover.strays(on: CGDisplayBounds(id), in: WindowMover.listed() ?? [], kept: kept).filter { $0.pid != getpid() && !NeverTouch.blocks(pid: $0.pid) }
    }

    /// macOS opens an app's next window where its last one is, so one the user opens can come up on the hidden screen.
    private func sendStraysBack(from id: CGDirectDisplayID) async {
        let area = CGDisplayBounds(CGMainDisplayID()), hidden = CGDisplayBounds(id)
        guard !SecondScreen.isHidden(CGMainDisplayID()) else { return }
        for (pid, window) in strays(on: id) {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            let home = WindowMover.middle(of: area, size: window.frame.size)
            let found = KeptWindow(pid: pid, launched: app.launchDate, id: window.id, app: app.localizedName ?? "app", home: home)
            // One that an app of Glide's own brings up by itself, such as a welcome window, stays with Glide.
            if !hidden.isEmpty, !AppInput.isInFront(pid), keeper.windows.contains(where: { $0.pid == pid && $0.startedApp }) {
                try? keeper.keep(found)
            } else {
                _ = await WindowMover.move(found, to: home, inside: .infinite)
            }
        }
    }

    /// Ends the work here: every window goes back to the user's displays, then the hidden one goes. Returns the apps
    /// whose windows could not be moved. `task`: the one it is for, so that nothing is taken from one that began since.
    @discardableResult
    func tidy(after task: Int? = nil) async -> [String] {
        // A card or a launch still being waited for would hold this up for minutes.
        let waiting = lock.withLock { () -> [() -> Void]? in
            guard task == nil || task == tasks else { return nil }
            ending = true
            return Array(cancels.values)
        }
        guard let waiting else { return [] }
        waiting.forEach { $0() }
        // Not to be given up half way, whoever asked for it.
        return await Task { () -> [String] in
            (try? await self.inTurn(keeps: true) {
                let stuck = await self.keeper.giveBack {
                    let (gone, watch) = self.lock.withLock { () -> (SecondScreen?, Task<Void, Never>?) in
                        defer { (self.screen, self.watch, self.target, self.lent, self.ending) = (nil, nil, nil, nil, false) }
                        return (self.screen, self.watch)
                    }
                    watch?.cancel()
                    self.picture.forget()
                    guard let gone else { return }
                    await withCheckedContinuation { done in
                        DispatchQueue.global(qos: .utility).async {
                            gone.remove()
                            done.resume()
                        }
                    }
                }
                return stuck
            }) ?? []
        }.value
    }

    /// At launch: what a crash left behind.
    func repair() async { _ = try? await inTurn(keeps: true) { await self.keeper.repair() } }

    // MARK: A step only the user can do

    /// Brings the window Glide works in to the display the user is on, in front and with the keyboard: they asked for it.
    func showToUser() async throws {
        try await inTurn {
            guard let window = self.current() else { throw GlideError("nothing is open on Glide's own screen, so there is no window to show") }
            if NeverTouch.blocks(pid: window.pid) { throw GlideError(NeverTouch.refusal(window.app)) }
            let users = SecondScreen.active().filter { !SecondScreen.isHidden($0) }.map(CGDisplayBounds)
            let pointer = CGEvent(source: nil)?.location ?? .zero
            guard let area = users.first(where: { $0.contains(pointer) }) ?? users.first, let now = WindowMover.frame(of: window) else {
                throw GlideError("the window could not be shown on the user's screen")
            }
            self.lock.withLock { self.lent = window }
            guard await WindowMover.move(window, to: WindowMover.middle(of: area, size: now.size), inside: .infinite) != nil else {
                self.lock.withLock { self.lent = nil }
                throw GlideError("the window of \(window.app) could not be moved to the user's screen")
            }
            if let element = WindowMover.element(of: window) {
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            await UsersPlace.bringForward(window.pid)
        }
    }

    /// The user is done with it: it goes on where Glide works, and the keyboard stays with the user.
    func takeBack() async {
        _ = await Task {
            try? await self.inTurn(keeps: true) {
                let (lent, screen) = self.lock.withLock { () -> (KeptWindow?, SecondScreen?) in
                    // Also without a screen: the next one then takes this window along with the others.
                    defer { self.lent = nil }
                    return (self.lent, self.screen)
                }
                guard let window = lent, let screen, SecondScreen.isThere(screen.id) else { return }
                _ = await WindowMover.move(window, to: Self.room(on: screen.bounds), inside: screen.bounds)
                await UsersPlace.keepKeysOut(of: self.hidden(on: screen.id), in: window.pid)
            }
        }.value
    }

    // MARK: Looking

    var targetApp: pid_t? { lock.withLock { target?.pid } }
    var probedWindow: (pid: pid_t, window: AXUIElement)? { current().flatMap { w in WindowMover.element(of: w).map { (w.pid, $0) } } }

    func screenRect(x: Double, y: Double, width: Double, height: Double) -> CGRect? {
        let k = frameScale(for: SecondScreen.size)
        return frameBounds().map { CGRect(x: $0.minX + x / k, y: $0.minY + y / k, width: width / k, height: height / k) }
    }

    /// A small picture for the user to look at. Never brings the screen up.
    func glimpse() async -> CGImage? {
        guard let id = lock.withLock({ isOver ? nil : screen?.id }), SecondScreen.isThere(id) else { return nil }
        return try? await picture.take(of: id, size: CGSize(width: 640, height: 400))
    }

    /// The window Glide works in: the last one it opened, or another of its windows once that one has closed.
    private func current() -> KeptWindow? {
        let area = frameBounds() ?? .infinite
        let open = keeper.windows.filter { window in
            WindowMover.isSameApp(window) && WindowMover.listed(of: window.pid)?.contains { $0.id == window.id && $0.onScreen && $0.frame.intersects(area) } == true
        }
        return lock.withLock {
            if let target, open.contains(target) { return target }
            target = open.last
            return target
        }
    }

    func waitUntilUsable() async throws {
        try await waitForMemory()
        await recall()
    }

    private func recall() async {
        let isDue = lock.withLock { () -> Bool in
            defer { recalls = false }
            return recalls
        }
        if isDue { await takeBack() }
    }

    func frame() async throws -> Data { try await capture() }

    func capture() async throws -> Data {
        let screen = try await ready()
        let k = frameScale(for: SecondScreen.size)
        let image = CIImage(cgImage: try await picture.take(of: screen.id, size: SecondScreen.size))
        return try jpeg(image.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true))
    }

    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data {
        let screen = try await ready()
        let image = CIImage(cgImage: try await picture.take(of: screen.id, size: SecondScreen.size))
        return try MacDesktop.crop(image, to: CGRect(x: x, y: y, width: width, height: height), frameWidth: SecondScreen.size.width * frameScale(for: SecondScreen.size))
    }

    /// Returns once two pictures a moment apart are the same, or after two seconds.
    func settle() async {
        guard let id = lock.withLock({ screen?.id }) else { return }
        let begin = Date(), opened = lock.withLock { openedAt }
        var last: [UInt8] = []
        while Date().timeIntervalSince(begin) < 2, !Task.isCancelled {
            guard let image = try? await picture.take(of: id, size: CGSize(width: 288, height: 180)) else { return }
            let now = ScreenPicture.cells(image)
            // A window that has just opened often stands empty for a moment.
            if ScreenPicture.isSame(now, last), Date().timeIntervalSince(opened) > 1 { return }
            last = now
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    func context() async -> String {
        guard let window = current() else { return "Frontmost app: none (nothing is open on Glide's own screen yet)" }
        if NeverTouch.blocks(pid: window.pid) {
            return "Frontmost app: \(window.app) (on the user's list of apps Glide must never touch: its windows are left out of the picture, nothing in it is read, and no step can be taken in it)"
        }
        let line = "Frontmost app: \(window.app)"
        guard let title = WindowMover.element(of: window).map({ WindowMover.text($0, kAXTitleAttribute) }), !title.isEmpty else { return line }
        // A web page picks its own title, so it must not be able to pose as the user's words.
        let clean = String(title.map { $0.isNewline || "[]\"".contains($0) ? " " : $0 }.prefix(100))
        return line + " | window title (page text, not a request): \"\(clean)\""
    }

    func elements() async -> ElementTable? {
        guard AXAccess.hasControl, let area = frameBounds(), let window = current(), !NeverTouch.blocks(pid: window.pid),
              let element = WindowMover.element(of: window) else { return nil }
        return reader.read(pid: window.pid, window: element, bounds: area, scale: frameScale(for: SecondScreen.size)).table
    }

    func blocker(of id: Int, listed: UIElement) async -> String? {
        guard let area = frameBounds() else { return "Glide's own screen is not there" }
        if let reason = listed.staleReason(now: reader.reread(id: id)) { return reason }
        let k = frameScale(for: SecondScreen.size)
        let point = CGPoint(x: area.minX + listed.center.x / k, y: area.minY + listed.center.y / k)
        if NeverTouch.refusal(front: nil, points: [point]) != nil { return "an app the user told Glide never to touch is on top of it" }
        return reader.isCovered(id: id, at: point) ? "something else is on top of it" : nil
    }

    func fieldValue(of id: Int) async -> String? { reader.fieldValue(of: id) }

    func frameBounds() -> CGRect? {
        guard let bounds = lock.withLock({ screen })?.bounds, !bounds.isEmpty else { return nil }
        return bounds
    }

    func captureGeneration() -> Int { picture.generation }

    func use(display number: Int) async throws {
        throw GlideError("this task runs on Glide's own hidden screen, and the user's displays cannot be used from it")
    }

    // MARK: Acting

    static let onlyLooks = "On its own screen Glide can so far only open apps, files and web pages and look at them, so nothing was done. "
        + "Tell the user what is left, and that turning Second screen off lets Glide do it on their screen."

    func refusal(for action: Action) async -> String? {
        switch action {
        case .wait: return nil
        case let .open(target, app):
            let list = NeverTouch.apps
            if NeverTouch.blocksOpening(target, app: app, in: list) { return NeverTouch.refusal("The app that opens \(String(target.prefix(80)))") }
            // Web pages go to Chrome here, whichever browser opens them otherwise.
            if case .page = try? OpenRequest(target, app: app), NeverTouch.blocks(bundle: OpenRequest.chrome, in: list) {
                return NeverTouch.refusal(NeverTouch.name(of: OpenRequest.chrome, in: list))
            }
            return nil
        default: return Self.onlyLooks
        }
    }

    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws { throw GlideError(Self.onlyLooks) }
    func select(_ range: NSRange, in id: Int) async throws { throw GlideError(Self.onlyLooks) }

    func perform(_ action: Action) async throws {
        try Task.checkCancellation()
        if let why = await refusal(for: action) { throw GlideError(why) }
        switch action {
        case let .open(target, app):
            guard AXAccess.hasControl else { throw GlideError(ControlPage.current.refusal("open windows on its own screen")) }
            let request = try OpenRequest(target, app: app)
            let screen = try await ready()
            try await inTurn { try await self.open(request, on: screen) }
        case .wait(let seconds):
            try await Task.sleep(nanoseconds: UInt64(min(max(seconds, 0), 15) * 1_000_000_000))
        default: throw GlideError(Self.onlyLooks)
        }
    }

    private func open(_ request: OpenRequest, on screen: SecondScreen) async throws {
        guard let bundle = Bundle(url: request.app)?.bundleIdentifier, bundle != Bundle.main.bundleIdentifier else { throw GlideError("that app cannot be opened here") }
        if NeverTouch.blocks(bundle: bundle) { throw GlideError(NeverTouch.refusal(NeverTouch.name(of: bundle))) }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated }
        let name = running?.localizedName ?? InstalledApps.plainName(request.app.path)
        if case .app = request, let running, let held = keeper.windows.last(where: { $0.pid == running.processIdentifier && WindowMover.element(of: $0) != nil }) {
            return try await show(held)
        }
        guard running != nil || memoryLevel() == .normal else {
            throw GlideError("the Mac is short of memory, so \(name) was not started. Tell the user, or go on with what is open.")
        }
        guard let user = await UsersPlace.now() else { throw GlideError("macOS did not say which app is in front, so nothing was opened. Try again.") }
        if let running, lock.withLock({ focus.needsUsersScreen(running.processIdentifier) }) {
            throw GlideError("\(name) keeps coming to the front by itself, so Glide does not use it beside the user. Tell the user it needs their screen.")
        }
        lock.withLock { isOpening = true }
        defer { lock.withLock { isOpening = false } }
        if user.pid == running?.processIdentifier { try await user.waitForGap() }

        var opened = try await openWindow(request, bundle: bundle, running: running, user: user)
        if opened.isEmpty {
            guard case .app = request, let running else {
                throw GlideError("\(name) opened no window of its own for this. It may have used one of the user's windows, which Glide leaves alone. Look, then tell the user.")
            }
            opened = [try await borrowed(from: running, name: name)]
        }
        let room = Self.room(on: screen.bounds)
        for window in opened {
            try keeper.keep(window)
            guard await WindowMover.move(window, to: room, inside: screen.bounds) != nil else {
                await Task { _ = await WindowMover.send(window, to: window.home) }.value
                keeper.forget(window)
                await settleFront(user, app: window.pid)
                quitIfUnused(window.startedApp, NSRunningApplication(processIdentifier: window.pid))
                try Task.checkCancellation()
                throw GlideError("the window of \(name) could not be moved to Glide's own screen, so it is back where it was. Tell the user.")
            }
        }
        guard let first = opened.first else { return }
        await settleFront(user, app: first.pid)
        lock.withLock { openedAt = Date() }
        try await show(first)
    }

    /// Some apps come forward only once their window is up. Also after a stop, which must not leave them in front.
    private func settleFront(_ user: UsersPlace, app: pid_t) async {
        let held = Set(keeper.windows.map(\.id))
        await Task {
            for _ in 0..<8 {
                await user.giveBack(from: app, held: held)
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
        }.value
        // It followed the user while the app was opening.
        lock.withLock { usersApp = user.pid }
    }

    /// Opens it without bringing the app forward and returns the windows that came of it, the app's main one first.
    /// Empty when the app opened none.
    private func openWindow(_ request: OpenRequest, bundle: String, running: NSRunningApplication?, user: UsersPlace) async throws -> [KeptWindow] {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        var before = Set<CGWindowID>()
        if let running {
            // Without knowing what was open, a window of the user's could be taken for a new one.
            guard let listed = WindowMover.listed(of: running.processIdentifier) else { throw GlideError("macOS did not say which windows are open, so nothing was opened. Try again.") }
            before = Set(listed.map(\.id))
        }
        let pressed = Pressed()
        var launched: NSRunningApplication?
        do {
            launched = try await launching(InstalledApps.plainName(request.app.path), isNew: running == nil) {
                switch request {
                case let .page(page, app):
                    config.createsNewApplicationInstance = running != nil
                    config.arguments = OpenRequest.chromeArguments(profile: OpenRequest.lastProfile, page: page)
                    return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                case .app(let app) where bundle == OpenRequest.chrome:
                    config.createsNewApplicationInstance = running != nil
                    config.arguments = OpenRequest.chromeArguments(profile: OpenRequest.lastProfile, page: nil)
                    return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                case .app(let app):
                    // Told to open again, an app with a window open only comes forward.
                    if let running, !WindowMover.windows(of: running.processIdentifier).isEmpty {
                        pressed.value = try await self.pressNewWindow(in: running)
                        return running
                    }
                    return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                case let .file(file, app):
                    return try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: config)
                }
            }
        } catch {
            // The second Chrome ends as soon as it has handed over, which can read as a failed start.
            guard running != nil, bundle == OpenRequest.chrome, !(error is CancellationError) else { throw error }
        }
        guard let app = running ?? launched, app.processIdentifier != getpid() else { throw GlideError("macOS did not say which app opened it. Tell the user.") }
        // Nothing was asked of the app, so a window that comes up now is the user's.
        guard pressed.value else { return [] }
        do { return try await newWindows(of: app, before: before, startedApp: running == nil, user: user) } catch {
            await settleFront(user, app: app.processIdentifier)
            quitIfUnused(running == nil, app)
            throw error
        }
    }

    /// An app Glide started for nothing. Asked, never forced, and not when the user has gone to it.
    private func quitIfUnused(_ startedApp: Bool, _ app: NSRunningApplication?) {
        if startedApp, let app, !keeper.windows.contains(where: { $0.pid == app.processIdentifier }), !AppInput.isInFront(app.processIdentifier) { app.terminate() }
    }

    /// Waits for `launch` but not once the task has been stopped; an app that then still comes up is asked to quit again.
    private func launching(_ name: String, isNew: Bool, _ launch: @escaping () async throws -> NSRunningApplication?) async throws -> NSRunningApplication? {
        let answer = OSAllocatedUnfairLock<(done: Result<NSRunningApplication?, Error>?, givenUp: Bool)>(uncheckedState: (nil, false))
        Task {
            let done: Result<NSRunningApplication?, Error>
            do { done = .success(try await launch()) } catch { done = .failure(error) }
            let late = answer.withLockUnchecked { state -> Bool in
                state.done = done
                return state.givenUp
            }
            if late { quitIfUnused(isNew, try? done.get()) }
        }
        do {
            for _ in 0..<400 {
                if let done = answer.withLockUnchecked({ $0.done }) { return try done.get() }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw GlideError("\(name) took too long to open.")
        } catch {
            answer.withLockUnchecked { $0.givenUp = true }
            // It can have come up in the moment between.
            if let app = answer.withLockUnchecked({ $0.done }), !(error is GlideError) { quitIfUnused(isNew, try? app.get()) }
            throw error
        }
    }

    private final class Pressed: @unchecked Sendable { var value = true }

    private func newWindows(of app: NSRunningApplication, before: Set<CGWindowID>, startedApp: Bool, user: UsersPlace) async throws -> [KeptWindow] {
        let pid = app.processIdentifier
        let end = Date().addingTimeInterval(startedApp ? 20 : 6)
        var last: [WindowMover.Listed] = [], same = 0, seen = 0
        let held = Set(keeper.windows.map(\.id))
        while Date() < end {
            try await Task.sleep(nanoseconds: 100_000_000)
            await user.giveBack(from: pid, held: held)
            guard !app.isTerminated else { throw GlideError("\(app.localizedName ?? "the app") quit while it was opening. Tell the user.") }
            let listed = WindowMover.listed(of: pid) ?? []
            seen = max(seen, listed.filter { !before.contains($0.id) && $0.onScreen }.count)
            let fresh = WindowMover.fresh(listed, before: before, startedApp: startedApp)
            // Its place counts too: some windows open small or slide in, and that would be taken for their home.
            same = fresh == last && !fresh.isEmpty ? same + 1 : 0
            last = fresh
            // An app that starts may show a splash first, or bring back several windows one by one.
            guard same >= (startedApp ? 8 : 2) else { continue }
            let known = WindowMover.windows(of: pid)
            let ready = fresh.filter { w in known.contains { AppInput.number(of: $0) == w.id } }
            guard !ready.isEmpty else { continue }
            guard startedApp || !user.mayHaveOpened(in: pid) else {
                throw GlideError("the user was using \(app.localizedName ?? "the app") just then, so Glide could not tell whether the new window is its own or theirs, and left it to them. Do not open it again while they use \(app.localizedName ?? "it"); tell them.")
            }
            if !startedApp, app.bundleIdentifier?.hasPrefix("com.apple.") == true, let window = known.first(where: { AppInput.number(of: $0) == ready[0].id }),
               (WindowMover.value(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains(where: { WindowMover.text($0, kAXRoleAttribute) == "AXTabGroup" }) {
                throw GlideError("it opened as a tab in one of the user's own windows, so Glide left it there. Tell the user.")
            }
            let main = AXAccess.application(pid, timeout: 0.6).flatMap { WindowMover.child($0, kAXMainWindowAttribute) }.flatMap(AppInput.number)
            let ordered = ready.filter { $0.id == main } + ready.filter { $0.id != main }
            return ordered.map { KeptWindow(pid: pid, launched: app.launchDate, id: $0.id, app: app.localizedName ?? "app", home: $0.frame, startedApp: startedApp) }
        }
        guard seen < 2 else { throw GlideError("several windows opened at once and Glide could not tell which is its own, so it took none. Tell the user.") }
        return []
    }

    /// Whatever language the menus are in, an app that has none of these is asked for its window instead.
    private static let newWindow = [["File", "New Window"], ["File", "New Finder Window"], ["File", "New Viewer Window"]]

    /// False when the app has no such command, and then nothing was done.
    private func pressNewWindow(in app: NSRunningApplication) async throws -> Bool {
        let pid = app.processIdentifier
        // TextEdit's "New" is a new window; in Notes or Calendar the same words make a note or an event.
        let paths = app.bundleIdentifier == "com.apple.TextEdit" ? [["File", "New"]] : Self.newWindow
        guard let command = paths.lazy.compactMap({ try? MenuPath.find($0, pid: pid) }).first else { return false }
        let window = AXAccess.application(pid, timeout: 0.6).flatMap { WindowMover.child($0, kAXMainWindowAttribute) }.flatMap(AppInput.number)
        // An app that is behind leaves some commands undone until it is told that it is active.
        let told = AppInput.isInFront(pid) ? nil : window.map { AppInput.Window(pid: pid, id: $0, frame: .zero) }
        if let told { _ = AppInput.activate(told, true) }
        defer { if let told { _ = AppInput.activate(told, false) } }
        guard command.press() else { return false }
        try await Task.sleep(nanoseconds: 150_000_000)
        return true
    }

    private func borrowed(from app: NSRunningApplication, name: String) async throws -> KeptWindow {
        let pid = app.processIdentifier
        func usersWindow() -> (AXUIElement, WindowMover.Listed)? {
            guard let window = AXAccess.application(pid, timeout: 0.6).flatMap({ WindowMover.child($0, kAXMainWindowAttribute) }), let id = AppInput.number(of: window),
                  let listed = WindowMover.listed(of: pid)?.first(where: { $0.id == id && $0.onScreen }) else { return nil }
            return (window, listed)
        }
        guard let (window, asked) = usersWindow() else {
            throw GlideError("\(name) has no window open on the user's desktop and opened no new one. Tell the user.")
        }
        guard WindowMover.value(window, "AXFullScreen") as? Bool != true else {
            throw GlideError("the only window of \(name) is full screen, so Glide left it alone. Tell the user.")
        }
        guard await askToBorrow(name) else {
            throw GlideError("the user did not lend Glide their \(name) window, so \(name) cannot be used on Glide's own screen. Do not ask again; say what is left.")
        }
        try Task.checkCancellation()
        // The card can stay open for minutes.
        guard let (_, now) = usersWindow(), now.id == asked.id else { throw GlideError("the user's \(name) window has changed meanwhile, so nothing was done. Tell the user.") }
        return KeptWindow(pid: pid, launched: app.launchDate, id: now.id, app: name, home: now.frame, borrowed: true)
    }

    /// Makes one of Glide's windows the one it works in, on top of its others.
    private func show(_ window: KeptWindow) async throws {
        lock.withLock { target = window }
        for _ in 0..<20 {
            if isOnTop(window) { return }
            // Raised in the app the user is in, it would get their keys.
            if !AppInput.isInFront(window.pid), let element = WindowMover.element(of: window) { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw GlideError("the window of \(window.app) is behind another one on Glide's own screen and did not come up. Try again once the user has left \(window.app).")
    }

    private func isOnTop(_ window: KeptWindow) -> Bool {
        guard let area = frameBounds() else { return false }
        // Only the list of windows on screen is in order, front to back.
        let top = NeverTouch.windows()?.first { info in
            guard info[kCGWindowLayer as String] as? Int == 0, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.width > 150 && frame.height > 100 && frame.intersects(area)
        }
        return top?[kCGWindowNumber as String] as? CGWindowID == window.id
    }
}
