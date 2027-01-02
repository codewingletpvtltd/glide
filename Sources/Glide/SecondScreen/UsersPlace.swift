import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// The app and window the user has in front while Glide opens something, so that they get it back at once if the new
/// window takes it. It follows the user when they go somewhere else meanwhile. Asks other apps, so never on the main
/// thread, and only the one task that opens something uses it.
final class UsersPlace {
    private(set) var pid: pid_t
    private var window: AXUIElement?
    private var began = Date()
    /// When ⌘Tab was last seen held down. ⌘ alone is any shortcut.
    private var commandTabAt = Date.distantPast
    /// The app Glide opened something in was in front at some time, whoever brought it there.
    private var sawApp = false
    /// How often the app was sent back. ⌘Tab can be too quick to be seen, and nobody may be kept out of an app they want.
    private var sentBack = 0
    private var wasInFront = false

    static func now() async -> UsersPlace? {
        guard let pid = await front() else { return nil }
        return UsersPlace(pid: pid)
    }

    private init(pid: pid_t) {
        self.pid = pid
        window = Self.focusedWindow(of: pid)
    }

    private static func front() async -> pid_t? { await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier } }

    static func focusedWindow(of pid: pid_t) -> AXUIElement? {
        // Nil for Glide itself off the main thread.
        AXAccess.application(pid, timeout: 0.6).flatMap { WindowMover.child($0, kAXFocusedWindowAttribute) }
    }

    static func since(_ type: CGEventType) -> TimeInterval { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type) }
    static var sinceClick: TimeInterval { min(since(.leftMouseDown), since(.rightMouseDown)) }

    /// Typing under way would go to a window that opens in the same app. Waits for a gap, ten seconds at most.
    func waitForGap() async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end, Self.since(.keyDown) < 1 { try await Task.sleep(nanoseconds: 100_000_000) }
        began = Date()
    }

    /// Whether the user could have opened a window in `app` themselves since this began: with a click, or with a
    /// shortcut, which needs a modifier key. Then a new window there may be theirs.
    func mayHaveOpened(in app: pid_t) -> Bool {
        let time = Date().timeIntervalSince(began)
        return (pid == app || sawApp) && min(Self.sinceClick, Self.since(.flagsChanged)) < time
    }

    /// Call often while something opens. `held`: windows of Glide's that must not get the user's keys.
    func giveBack(from app: pid_t, held: Set<CGWindowID>) async {
        if CGEventSource.flagsState(.hidSystemState).contains(.maskCommand), CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Tab)) { commandTabAt = Date() }
        guard let front = await Self.front() else { return }
        if front == app { sawApp = true }
        defer { wasInFront = front == app }
        if front != pid {
            // The user went there themselves, or an app they started came up.
            if front != app || Self.cameByHand(sinceClick: Self.sinceClick, sinceCommandTab: Date().timeIntervalSince(commandTabAt), clickedApp: Self.clickedOwner() == app) || sentBack >= 2 && !wasInFront {
                pid = front
                let now = Self.focusedWindow(of: front)
                window = now.flatMap(AppInput.number).map(held.contains) == true ? nil : now
            } else {
                if !wasInFront { sentBack += 1 }
                return await Self.bringForward(pid)
            }
        }
        if pid == app { await Self.keepKeysOut(of: held, in: app, preferring: window) }
    }

    /// Whether the user brought the app forward: a click on it or on the Dock, or ⌘Tab.
    static func cameByHand(sinceClick: TimeInterval, sinceCommandTab: TimeInterval, clickedApp: Bool) -> Bool {
        sinceClick < 1 && clickedApp || sinceCommandTab < 1
    }

    /// The app under the pointer; the Dock counts for every app, as that is where its icon is.
    static func clickedOwner() -> pid_t? {
        guard let point = CGEvent(source: nil)?.location else { return nil }
        return SilentPress.owner(of: point) ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    /// When the app in front has the keyboard in a window of Glide's, the user's own window there gets it, or else the
    /// next app: they would be typing into something they cannot see.
    static func keepKeysOut(of held: Set<CGWindowID>, in app: pid_t, preferring window: AXUIElement? = nil) async {
        guard !held.isEmpty, AppInput.isInFront(app), let now = focusedWindow(of: app).flatMap(AppInput.number), held.contains(now) else { return }
        let onScreen = Set((WindowMover.listed(of: app) ?? []).filter(\.onScreen).map(\.id))
        func isUsers(_ w: AXUIElement) -> Bool { AppInput.number(of: w).map { !held.contains($0) && onScreen.contains($0) } ?? false }
        if let own = window.flatMap({ isUsers($0) ? $0 : nil }) ?? WindowMover.windows(of: app).first(where: isUsers) {
            AXUIElementPerformAction(own, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(own, kAXMainAttribute as CFString, kCFBooleanTrue)
        } else {
            await leave(app)
        }
    }

    /// The next app behind `app` comes forward, but none with a window on the hidden screen, which could get the keys.
    private static func leave(_ app: pid_t) async {
        let hidden = SecondScreen.active().filter(SecondScreen.isHidden).map(CGDisplayBounds)
        let away = Set((WindowMover.listed() ?? []).filter { w in hidden.contains { $0.intersects(w.window.frame) } }.map(\.pid))
        let next = (NeverTouch.windows() ?? []).lazy
            .filter { $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
            .first { $0 != app && $0 != getpid() && !away.contains($0) && NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
        await bringForward(next ?? finder.flatMap { $0 == app || away.contains($0) ? nil : $0 } ?? getpid())
    }

    static func bringForward(_ pid: pid_t) async {
        if pid == getpid() {
            await MainActor.run { NSApplication.shared.activate(ignoringOtherApps: true) }
        } else if let root = AXAccess.application(pid, timeout: 0.6) {
            AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }
}
