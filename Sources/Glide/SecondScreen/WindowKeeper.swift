import AppKit
import ApplicationServices

/// A window Glide works in, and where it belongs when Glide is done.
struct KeptWindow: Codable, Equatable {
    let pid: pid_t
    /// When the app started. A number of a process or a window is given out again after a while.
    let launched: Date?
    let id: CGWindowID
    let app: String
    /// Where it was before Glide moved it. Global points, top-left origin.
    let home: CGRect
    /// The user's own, lent to Glide.
    var borrowed = false
    /// Glide started the app, so an app left without windows is asked to quit.
    var startedApp = false
}

/// Finds, moves and gives back windows. Everything here asks other apps and can wait for them, so it never runs on the
/// main thread.
enum WindowMover {
    static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(e, 0.6)
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &out) == .success ? out : nil
    }

    static func text(_ e: AXUIElement, _ name: String) -> String { value(e, name) as? String ?? "" }

    static func child(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func windows(of pid: pid_t) -> [AXUIElement] {
        guard let app = AXAccess.application(pid, timeout: 0.6) else { return [] }
        return value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    static func element(of window: KeptWindow) -> AXUIElement? {
        guard isSameApp(window) else { return nil }
        return windows(of: window.pid).first { AppInput.number(of: $0) == window.id }
    }

    static func isSameApp(_ window: KeptWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return false }
        guard let then = window.launched, let now = app.launchDate else { return window.launched == nil && app.launchDate == nil }
        return abs(then.timeIntervalSince(now)) < 1
    }

    struct Listed: Equatable {
        let id: CGWindowID, frame: CGRect, onScreen: Bool
    }

    static func listed(of pid: pid_t) -> [Listed]? { listed()?.filter { $0.pid == pid }.map(\.window) }

    /// Ordinary windows of a size somebody could use, also those on another desktop. Nil when macOS does not say.
    static func listed() -> [(pid: pid_t, window: Listed)]? {
        guard let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return all.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, w[kCGWindowLayer as String] as? Int == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 150, frame.height > 100 else { return nil }
            return (pid, Listed(id: id, frame: frame, onScreen: w[kCGWindowIsOnscreen as String] as? Bool ?? false))
        }
    }

    static func frame(of window: KeptWindow) -> CGRect? { listed(of: window.pid)?.first { $0.id == window.id }?.frame }

    /// `home`, or the middle of the main display when the one it was on has gone: a window placed out there is lost.
    static func reachable(_ home: CGRect, displays: [CGRect], main: CGRect) -> CGRect {
        let bar = CGRect(x: home.minX, y: home.minY, width: home.width, height: min(home.height, 28))
        let isThere = displays.contains { let seen = $0.intersection(bar); return !seen.isNull && seen.width >= 80 && seen.height >= 14 }
        guard !isThere, !main.isEmpty else { return home }
        return middle(of: main, size: home.size)
    }

    static func middle(of area: CGRect, size: CGSize) -> CGRect {
        let size = CGSize(width: min(size.width, area.width * 0.9), height: min(size.height, area.height * 0.85))
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }

    static func home(of window: KeptWindow) -> CGRect {
        let users = SecondScreen.active().filter { !SecondScreen.isHidden($0) }
        let main = users.first { $0 == CGMainDisplayID() } ?? users.first
        return reachable(window.home, displays: users.map(CGDisplayBounds), main: main.map(CGDisplayBounds) ?? .zero)
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    /// Puts a window back at `home`, asking again while its place or size is not right: coming from another display, some
    /// apps take the place and miss the size. False when it could not be moved at all.
    static func send(_ window: KeptWindow, to home: CGRect) async -> Bool {
        var moved = false
        for _ in 0..<3 {
            guard let now = await move(window, to: home, inside: .infinite) else { return moved }
            moved = true
            if isClose(now, home) { return true }
        }
        return moved
    }

    /// Moves and sizes a window, and says where it ended up. Nil when it did not come to lie inside `area`.
    static func move(_ window: KeptWindow, to frame: CGRect, inside area: CGRect) async -> CGRect? {
        guard let element = element(of: window) else { return nil }
        // Some apps move in steps, so the place counts once it has stopped changing.
        var last = CGRect.null
        for turn in 0..<25 {
            if turn % 8 == 0 { set(element, pid: window.pid, to: frame) }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let now = Self.frame(of: window) else { return nil }
            if now == last, area.insetBy(dx: -1, dy: -1).contains(now) { return now }
            last = now
            if Task.isCancelled { return nil }
        }
        return nil
    }

    private static func set(_ window: AXUIElement, pid: pid_t, to frame: CGRect) {
        // With it on, Chrome glides to its new place, and a second move on the way starts that again.
        ElementReader.withEnhancedUIOff(pid: pid) {
            var origin = frame.origin, size = frame.size
            guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return }
            AXUIElementSetMessagingTimeout(window, 1)
            // Twice, since a window too large for the display it is on is held back by the first.
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        }
    }

    /// The windows that opened since `before`. An app that was running must have opened exactly one, or none is taken:
    /// the others could be the user's, and Glide never guesses. One that Glide started has only windows of this start.
    static func fresh(_ now: [Listed], before: Set<CGWindowID>, startedApp: Bool) -> [Listed] {
        let new = now.filter { !before.contains($0.id) && $0.onScreen }
        return startedApp || new.count == 1 ? new : []
    }

    /// Ordinary windows lying mostly on `screen` that Glide does not hold, such as one the user opened in an app whose
    /// front window is Glide's.
    static func strays(on screen: CGRect, in windows: [(pid: pid_t, window: Listed)], kept: Set<CGWindowID>) -> [(pid: pid_t, window: Listed)] {
        windows.filter { _, w in
            let there = w.frame.intersection(screen)
            return !kept.contains(w.id) && w.onScreen && !there.isNull && there.width * there.height > w.frame.width * w.frame.height / 2
        }
    }
}

/// The windows Glide holds, also written to a file, so that a crash cannot leave the user's window where nobody finds it.
final class WindowKeeper {
    private let lock = NSLock()
    private let file: URL
    private var kept: [KeptWindow] = []

    static var defaultFile: URL { Journal.home.appendingPathComponent("second-screen.json") }

    init(file: URL = WindowKeeper.defaultFile) { self.file = file }

    var windows: [KeptWindow] { lock.withLock { kept } }

    /// Written before the window moves: the other way round, a crash in between would lose its place.
    func keep(_ window: KeptWindow) throws {
        try lock.withLock {
            guard !kept.contains(where: { $0.id == window.id && $0.pid == window.pid }) else { return }
            try save(kept + [window])
            kept.append(window)
        }
    }

    func forget(_ window: KeptWindow) {
        lock.withLock {
            kept.removeAll { $0 == window }
            try? save(kept)
        }
    }

    /// `repair` goes by the age of the file, and a task can be longer than that.
    func noteStillHeld() {
        lock.withLock { if !kept.isEmpty { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) } }
    }

    private func save(_ windows: [KeptWindow]) throws {
        guard !windows.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(windows).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Puts every window back on the user's displays, then `removing` takes the hidden one away. One that cannot be moved, in an app that hangs for example, is
    /// named in the answer; macOS moves it when the hidden display goes.
    @discardableResult
    func giveBack(removing: () async -> Void = {}) async -> [String] {
        var stuck: [String] = []
        let all = windows
        for window in all {
            if WindowMover.element(of: window) != nil, await !WindowMover.send(window, to: WindowMover.home(of: window)) { stuck.append(window.app) }
        }
        await removing()
        // Forgotten only now: until here a crash or a quit still leaves their places on disk.
        await Self.checkHome(all)
        all.forEach(forget)
        for pid in Set(all.filter(\.startedApp).map(\.pid)) {
            guard let window = all.first(where: { $0.pid == pid }), WindowMover.isSameApp(window), WindowMover.listed(of: pid)?.isEmpty == true else { continue }
            // Asked, never forced: it may hold something unsaved.
            NSRunningApplication(processIdentifier: pid)?.terminate()
        }
        return stuck
    }

    /// Once the hidden display has gone: macOS then arranges windows anew, and can change those just put back.
    private static func checkHome(_ windows: [KeptWindow]) async {
        for window in windows {
            let home = WindowMover.home(of: window)
            if let now = WindowMover.frame(of: window), !WindowMover.isClose(now, home) { _ = await WindowMover.send(window, to: home) }
        }
    }

    /// After a crash: windows the last run had moved go home. macOS has put them on a display by then, but not in their
    /// old place. After a while they are where the user wants them, and stay.
    func repair(now: Date = Date()) async {
        let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard let written, now.timeIntervalSince(written) < 3600 else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? Data(contentsOf: file), let left = try? JSONDecoder().decode([KeptWindow].self, from: data) else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        lock.withLock { kept = left }
        for window in left {
            let home = WindowMover.home(of: window)
            if let now = WindowMover.frame(of: window), !WindowMover.isClose(now, home) { _ = await WindowMover.send(window, to: home) }
            forget(window)
        }
    }
}
