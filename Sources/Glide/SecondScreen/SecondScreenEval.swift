import AppKit
import Carbon.HIToolbox
import os
import ScreenCaptureKit

// `Glide --eval-second-screen <part> [folder for pictures]` tries on this Mac what the second screen needs, one part a run:
// check, screen, textedit, finder, chrome, chrome-menu, chrome-same (the user is in Chrome too), vscode, crash, or
// look:<bundle id>.
//
// A window of the test's own is in front and plays the user typing. Everything else happens on a window the test
// itself opened, on the hidden display. No content of the user's is read out, printed or saved.

private enum AX {
    static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(e, 0.6)
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &out) == .success ? out : nil
    }
    static func text(_ e: AXUIElement, _ name: String = kAXValueAttribute) -> String { get(e, name) as? String ?? "" }
    static func child(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = get(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func children(_ e: AXUIElement, _ name: String = kAXChildrenAttribute) -> [AXUIElement] { get(e, name) as? [AXUIElement] ?? [] }
    static func range(_ e: AXUIElement, _ name: String = kAXSelectedTextRangeAttribute) -> CFRange? {
        guard let v = get(e, name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
    @discardableResult
    static func set(_ e: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetMessagingTimeout(e, 1)
        return AXUIElementSetAttributeValue(e, name as CFString, value) == .success
    }
    static func select(_ e: AXUIElement, _ location: Int, _ length: Int) -> Bool {
        var r = CFRange(location: location, length: length)
        guard let v = AXValueCreate(.cfRange, &r) else { return false }
        return set(e, kAXSelectedTextRangeAttribute, v)
    }
    @discardableResult
    static func press(_ e: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(e, 1)
        return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }
    static func move(_ window: AXUIElement, to frame: CGRect) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return }
        // With it on, Chrome glides to its new place, and a second move on the way starts that again.
        ElementReader.withEnhancedUIOff(pid: pid) { moveAtOnce(window, to: frame) }
    }
    private static func moveAtOnce(_ window: AXUIElement, to frame: CGRect) {
        var origin = frame.origin, size = frame.size
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return }
        set(window, kAXPositionAttribute, p)
        set(window, kAXSizeAttribute, s)
        set(window, kAXPositionAttribute, p)
    }
    /// The first match below `root`, breadth first, and how many elements were looked at.
    static func find(_ root: AXUIElement, within seconds: Double = 4, where fits: (AXUIElement) -> Bool) -> (hit: AXUIElement?, seen: Int) {
        let end = Date().addingTimeInterval(seconds)
        var queue = [root], next = 0
        while next < queue.count, next < 4000, Date() < end {
            let e = queue[next]
            next += 1
            if fits(e) { return (e, next) }
            queue += children(e)
        }
        return (nil, next)
    }
    static func number(of window: AXUIElement) -> CGWindowID? { AppInput.number(of: window) }
}

private struct Listed {
    let id: CGWindowID, pid: pid_t, frame: CGRect, layer: Int, onScreen: Bool
    static func all() -> [Listed] {
        (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { w in
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Listed(id: id, pid: pid, frame: frame, layer: w[kCGWindowLayer as String] as? Int ?? 0, onScreen: w[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }
    /// Ordinary windows of a size somebody could use.
    static func windows(of pid: pid_t) -> [Listed] { all().filter { $0.pid == pid && $0.layer == 0 && $0.frame.width > 150 && $0.frame.height > 100 } }
}

/// Stands for the user's typing: a real key press that no app does anything with, wherever it should land.
private let quietKey = CGKeyCode(kVK_F19)
private func pressQuietKey() {
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: quietKey, keyDown: down)?.post(tap: .cghidEventTap) }
}
private func keysDown() -> Int { Int(CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)) }
private func clicks() -> Int {
    [CGEventType.leftMouseDown, .rightMouseDown, .scrollWheel].map { Int(CGEventSource.counterForEventType(.hidSystemState, eventType: $0)) }.reduce(0, +)
}

private final class CountingText: NSTextView {
    var quietKeys = 0
    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(quietKey) { quietKeys += 1 } else { super.keyDown(with: event) }
    }
}

/// The test's own window, which plays the app the user is typing in, and notes whatever takes the front from it.
@MainActor
private final class StandIn {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 160, width: 520, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
    let text = CountingText(frame: NSRect(x: 0, y: 0, width: 520, height: 260))
    private(set) var posted = 0
    private(set) var stolenBy: [String] = []
    private var typist: Timer?
    private var observer: NSObjectProtocol?

    func open() async -> Bool {
        window.title = "Glide test: please don't type for a moment"
        window.isReleasedWhenClosed = false
        window.contentView = text
        // Its own checks would change what is typed.
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        window.makeKeyAndOrderFront(nil)
        guard await comeForward() else { return false }
        let counted = keysDown()
        pressQuietKey()
        posted += 1
        try? await Task.sleep(nanoseconds: 100_000_000)
        ownKeysCount = keysDown() > counted ? 1 : 0
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let app, app.processIdentifier != getpid() else { return }
            let name = app.localizedName ?? "?"
            MainActor.assumeIsolated { self?.stolen(by: name) }
        }
        return true
    }

    @discardableResult
    func comeForward(every pause: UInt64 = 150_000_000) async -> Bool {
        for _ in 0..<40 where !userIsHere {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(text)
            try? await Task.sleep(nanoseconds: pause)
            if isInFront { return true }
        }
        return false
    }

    /// A person clicked or pressed a key, or macOS asks for a password: the Mac is theirs, and the test ends.
    private(set) var userIsHere = false
    /// Whether macOS counts the test's own key presses among the real ones, measured once.
    private(set) var ownKeysCount = 0
    private var handsBefore = 0
    /// Real clicks, scrolls and keys so far, without the test's own.
    private func handsOn() -> Int { clicks() + keysDown() - posted * ownKeysCount }

    /// As the real thing would: the user's app comes back at once.
    private func stolen(by name: String) {
        if handsOn() > handsBefore || name == "SecurityAgent" || name == "loginwindow" || IsSecureEventInputEnabled() { userIsHere = true }
        guard !userIsHere else {
            typist?.invalidate()
            return stolenBy.append("\(name), and the test stopped because someone is using the Mac")
        }
        let began = Date()
        Task { @MainActor in
            let back = await comeForward(every: 20_000_000)
            stolenBy.append("\(name), \(back ? "back after \(Int(Date().timeIntervalSince(began) * 1000)) ms" : "not given back")")
        }
    }

    var isInFront: Bool { NSApp.isActive && window.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() }

    /// Real key presses, sent only while this window has the keyboard. One can still slip through as another app comes
    /// forward, which is why it is a key that does nothing.
    func startTyping() {
        handsBefore = handsOn()
        typist = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isInFront, !self.userIsHere, !IsSecureEventInputEnabled() else { return }
                pressQuietKey()
                self.posted += 1
            }
        }
    }

    func stop() async {
        typist?.invalidate()
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    var received: Int { text.quietKeys }
    /// Only keys meant for another window can have put text here.
    var stray: String { text.string }

    func close() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        window.close()
    }
}

/// One part of the test: its results, and what must be put back whatever happens.
private final class Trial: @unchecked Sendable {
    let part: String
    let pictures: URL?
    private(set) var failed = 0
    private let lock = NSLock()
    private var over = false
    var isOver: Bool { lock.withLock { over } }
    func giveUp() { lock.withLock { over = true } }
    init(part: String, pictures: URL?) {
        self.part = part
        self.pictures = pictures
    }

    func say(_ what: String, _ ok: Bool?, _ note: String = "") {
        if ok == false { failed += 1 }
        print("\(ok.map { $0 ? "PASS" : "FAIL" } ?? "INFO")  \(what)\(note.isEmpty ? "" : "  (\(note))")")
        fflush(stdout)
    }

    func until(_ seconds: Double, _ holds: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if holds() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        } while Date() < end
        return false
    }
}

private struct Opened {
    let app: NSRunningApplication
    let ax: AXUIElement
    let window: AppInput.Window
    let startedByTest: Bool
    let home: CGRect
}

private extension Trial {
    /// Opens something without bringing its app forward, and finds the one window that came of it. Never guesses.
    func open(_ bundle: String, on screen: SecondScreen, at place: CGRect? = nil, titled: String? = nil, ownInstance: Bool = false,
              _ launch: (NSWorkspace.OpenConfiguration, URL) async throws -> NSRunningApplication?) async -> Opened? {
        guard !isOver else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            say("app", nil, "\(bundle) is not installed, so it was not tested")
            return nil
        }
        // Without a title to go by, a window the user opens at the same moment could be taken for the test's.
        let someones = clicks()
        let running = ownInstance ? nil : NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        // Only before the start: Chrome itself comes forward for a moment with a new window.
        if titled == nil, place == nil, let running, AppInput.isInFront(running.processIdentifier) {
            say("open", nil, "left out: the user is in that app, and a window of theirs could be taken for the test's")
            return nil
        }
        let before = Set(running.map { Listed.windows(of: $0.processIdentifier).map(\.id) } ?? [])
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        let began = Date()
        let launched: NSRunningApplication?
        do { launched = try await launch(config, url) } catch {
            // A second Chrome ends as soon as it has handed its window to the first, which can read as a failed start.
            launched = nil
            guard running != nil else {
                say("open", false, error.localizedDescription)
                return nil
            }
        }
        guard let app = running ?? launched else {
            say("open", false, "macOS did not say which app opened it")
            return nil
        }
        let pid = app.processIdentifier
        guard let root = AXAccess.application(pid, timeout: 0.6) else { return nil }
        var found: (AXUIElement, Listed)?
        _ = await until(running == nil ? 20 : 8) {
            let fresh = Listed.windows(of: pid).filter { !before.contains($0.id) && $0.onScreen }
            let windows = AX.children(root, kAXWindowsAttribute)
            let matches = fresh.compactMap { listed in
                windows.first { AX.number(of: $0) == listed.id && (titled.map(AX.text($0, kAXTitleAttribute).contains) ?? true) }.map { ($0, listed) }
            }
            guard matches.count == 1, titled != nil || clicks() == someones else { return false }
            // In a tab of a window of the user's, closing it would take their tabs along.
            if bundle.hasPrefix("com.apple."), AX.children(matches[0].0).contains(where: { AX.text($0, kAXRoleAttribute) == "AXTabGroup" }) { return false }
            found = matches[0]
            return true
        }
        guard let (ax, listed) = found else {
            let now = Listed.windows(of: pid)
            say("find the new window", false, "\(now.count) windows, \(now.filter(\.onScreen).count) on screen, \(AX.children(root, kAXWindowsAttribute).count) known to Accessibility; left open: \(now.filter { !before.contains($0.id) }.map { String($0.id) }.joined(separator: " "))")
            if running == nil { app.terminate() }
            return nil
        }
        say("open without a click", true, "\(Int(Date().timeIntervalSince(began) * 1000)) ms, \(running == nil ? "app was started" : "app was already running")")
        let area = place ?? screen.bounds.insetBy(dx: 60, dy: 60), display = place == nil ? screen.bounds : CGDisplayBounds(CGMainDisplayID())
        AX.move(ax, to: area)
        // Some apps move in steps, so the place counts once it has stopped changing.
        var last = CGRect.null
        let placed = await until(4) {
            guard let frame = Listed.windows(of: pid).first(where: { $0.id == listed.id })?.frame else { return false }
            defer { last = frame }
            if !display.contains(frame) { AX.move(ax, to: area) }
            Thread.sleep(forTimeInterval: 0.15)
            return frame == last && display.contains(frame)
        }
        let now = Listed.windows(of: pid).first { $0.id == listed.id }?.frame ?? listed.frame
        say(place == nil ? "window is on the hidden screen" : "window is on the user's screen", placed, "\(Int(now.width)) x \(Int(now.height))")
        let opened = Opened(app: app, ax: ax, window: .init(pid: pid, id: listed.id, frame: now), startedByTest: running == nil, home: listed.frame)
        guard placed else {
            await close(opened)
            return nil
        }
        return opened
    }

    /// Closes only the window the test opened, and quits only an app the test started.
    func close(_ opened: Opened, saves: Bool = true) async {
        if opened.startedByTest, !saves { AX.move(opened.ax, to: opened.home) }
        if saves, let button = AX.child(opened.ax, kAXCloseButtonAttribute) { AX.press(button) }
        let id = opened.window.id, pid = opened.window.pid
        let closed = saves ? await until(3) { !Listed.windows(of: pid).contains { $0.id == id && $0.onScreen } } : true
        if opened.startedByTest { opened.app.terminate() }
        let quit = opened.startedByTest ? await until(6) { opened.app.isTerminated } : true
        say("clean up", closed && quit, opened.startedByTest ? (quit ? "window closed, app quit" : "the app the test started is still open") : "window closed")
    }

    func picture(of screen: SecondScreen, _ name: String? = nil) async -> CGImage? {
        for _ in 0..<20 {
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
               let display = content.displays.first(where: { $0.displayID == screen.id }) {
                let config = SCStreamConfiguration()
                config.width = Int(SecondScreen.size.width)
                config.height = Int(SecondScreen.size.height)
                config.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config) else { return nil }
                if let name, let pictures, let data = try? jpeg(CIImage(cgImage: image)) { try? data.write(to: pictures.appendingPathComponent("\(part)-\(name).jpg")) }
                return image
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return nil
    }

    func raster(_ image: CGImage?) -> Raster? { image.flatMap { try? Raster(jpeg: jpeg(CIImage(cgImage: $0))) } }

    /// Whether the picture shows the change that was just made to the window.
    func drew(since before: CGImage?, on screen: SecondScreen, _ name: String) async {
        var changed = 0
        for _ in 0..<10 {
            if let a = raster(before), let b = raster(await picture(of: screen, name)) { changed = b.changedCells(from: a) }
            if changed > 20 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        say("the hidden window keeps drawing", changed > 20, "\(changed) pixels changed")
    }

    /// Tries `route`s in turn on something whose effect `took` reads from the app itself.
    func attempt(_ what: String, _ seconds: Double = 1, _ act: () async -> Void, took: () -> Bool) async -> Bool {
        guard !isOver else { return false }
        let began = Date()
        await act()
        let ok = await until(seconds, took)
        say(what, ok, ok ? "\(Int(Date().timeIntervalSince(began) * 1000)) ms" : "no effect")
        return ok
    }

    // MARK: The desktop a task uses

    /// Opens one thing of each kind the way a task does, looks at it, and gives everything back.
    func task(_ desktop: SecondScreenDesktop) async throws {
        let folder = try folder(), file = folder.appendingPathComponent("glide-task-test.txt"), page = folder.appendingPathComponent("glide-test.html")
        defer { try? FileManager.default.removeItem(at: folder) }
        try "blank test, second screen".write(to: file, atomically: true, encoding: .utf8)
        try Self.page.write(to: page, atomically: true, encoding: .utf8)
        // Chrome gets an empty window: a page from a file is a file here, and goes to the user's browser.
        let steps: [(what: String, target: String, app: String?, expects: String)] = [
            ("a file", file.path, "TextEdit", "TextEdit"), ("Finder", "Finder", nil, "Finder"), ("Chrome", "Google Chrome", nil, "Google Chrome"),
            ("the file's app again", "TextEdit", nil, "TextEdit"),
        ]
        // Stopped while the screen is still being made: it must not stay behind.
        let came = OSAllocatedUnfairLock(initialState: false)
        desktop.onScreen = { came.withLock { $0 = true } }
        let stopped = Task { try await desktop.frame() }
        try await Task.sleep(nanoseconds: 100_000_000)
        stopped.cancel()
        desktop.end()
        say("a stopped task gets no picture", (try? await stopped.value) == nil)
        await desktop.tidy()
        say("a stop while the screen is made leaves none", !desktop.isThere && !SecondScreen.active().contains(where: SecondScreen.isHidden), came.withLock { $0 } ? "it had come up" : "it had not come up yet")
        desktop.begin()
        for step in steps where !isOver {
            let began = Date()
            do {
                try await desktop.perform(.open(step.target, app: step.app))
                say("open \(step.what)", true, "\(Int(Date().timeIntervalSince(began) * 1000)) ms")
            } catch {
                say("open \(step.what)", false, error.localizedDescription)
                continue
            }
            await desktop.settle()
            let front = Tools.front(in: await desktop.context())
            say("  it is the window Glide works in", front.app == step.expects, front.app)
            let looked = Date(), frame = try? await desktop.frame()
            say("  picture", frame != nil, "\((frame?.count ?? 0) / 1024) KB, \(Int(Date().timeIntervalSince(looked) * 1000)) ms")
            if let frame, let pictures { try? frame.write(to: pictures.appendingPathComponent("task-\(step.expects.replacingOccurrences(of: " ", with: "-")).jpg")) }
            let table = await desktop.elements()
            say("  its elements can be read", (table?.elements.count ?? 0) > 3, "\(table?.elements.count ?? 0)")
            if step.what == "a file" { say("  the text of the file is there", table?.elements.contains { $0.value?.contains("second screen") == true } == true) }
        }
        say("clicks are refused", await desktop.refusal(for: .click(x: 5, y: 5, button: "left", count: 1, modifiers: [])) != nil)
    }

    /// A step only the user can do: the window comes to them, in front, and goes back when they are done.
    func handOff(_ desktop: SecondScreenDesktop) async throws {
        let folder = try folder(), file = folder.appendingPathComponent("glide-hand-off-test.txt")
        defer { try? FileManager.default.removeItem(at: folder) }
        try "blank test".write(to: file, atomically: true, encoding: .utf8)
        let before = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        try await desktop.perform(.open(file.path, app: "TextEdit"))
        guard let window = desktop.heldWindows.first, let hidden = desktop.frameBounds() else { return say("a window to hand over", false) }
        try await desktop.showToUser()
        let shown = await until(2) { AppInput.isInFront(window.pid) }
        say("the window is on the user's screen", WindowMover.frame(of: window).map { !$0.intersects(hidden) } == true)
        say("  in front, with the keyboard", shown)
        await desktop.takeBack()
        say("it goes back when they are done", WindowMover.frame(of: window).map(hidden.contains) == true)
        let left = await until(2) { !AppInput.isInFront(window.pid) }
        say("  and leaves them the keyboard", left, "\(NSWorkspace.shared.frontmostApplication?.processIdentifier == before ? "in the app they were in" : "in another app of theirs")")
        // Left with them when they did not finish: the next task gets it again.
        try await desktop.showToUser()
        desktop.end()
        desktop.begin()
        _ = try await desktop.frame()
        say("a window left with them comes along to the next task", WindowMover.frame(of: window).map(hidden.contains) == true)
    }

    /// The mascot on the user's screen: each state as a picture, and what it does to the user's app.
    @MainActor
    func mascot() async {
        let before = footprintMB(), front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ui = ScreenUI(desktop: MacDesktop())
        ui.usesMascot = true
        ui.asksBesideUser = { true }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func shoot(_ name: String) async {
            await pause(0.7)
            guard let pictures, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let screen = ui.mascot.screen, let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { return }
            // Only the test's own windows: nothing of the user's gets into a picture.
            let own = content.windows.filter { $0.owningApplication?.processID == getpid() }
            let config = SCStreamConfiguration()
            (config.width, config.height, config.showsCursor) = (display.width * 2, display.height * 2, false)
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: own), configuration: config),
                  let frame = ui.mascot.frame else { return }
            // Its corner of the screen.
            let area = screen.frame, box = CGRect(x: frame.maxX - area.minX - 520, y: area.maxY - frame.maxY - 440, width: 540, height: 560)
            let scaled = CGRect(x: box.minX * 2, y: box.minY * 2, width: box.width * 2, height: box.height * 2)
            if let cut = image.cropping(to: scaled), let data = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:]) {
                try? data.write(to: pictures.appendingPathComponent("mascot-\(name).png"))
            }
        }
        await shoot("resting")
        say("it is there while resting", ui.mascot.isShown)
        let began = processSeconds(), since = Date()
        await pause(4)
        say("it costs next to nothing at rest", (processSeconds() - began) / Date().timeIntervalSince(since) < 0.01, String(format: "%.2f%% of one core", 100 * (processSeconds() - began) / Date().timeIntervalSince(since)))
        ui.beginTask()
        for step in ["Opening Chrome", "Chrome: reading the page", "Chrome: looking for the order form"] { ui.showWorking(step) }
        await shoot("working")
        let moving = processSeconds(), movingSince = Date()
        await pause(4)
        say("processor while it flies", nil, String(format: "%.2f%% of one core", 100 * (processSeconds() - moving) / Date().timeIntervalSince(movingSince)))
        ui.mascot.togglePad()
        await shoot("pad")
        say("the pad is on screen", Listed.windows(of: getpid()).contains { $0.frame.width == MascotPad.width && $0.frame.height > 120 } || Listed.all().contains { $0.pid == getpid() && $0.frame.width == MascotPad.width && $0.frame.height > 120 })
        ui.mascot.togglePad()
        let card = Task { await ui.confirm("Send in Mail?", canChange: true) }
        await shoot("card")
        ui.answer(.no)
        _ = await card.value
        ui.finishTask("Which address should I use for the delivery?", choices: ["Home", "Office"])
        await shoot("question")
        ui.beginTask()
        ui.showWorking("Typing the address")
        ui.finishTask("The form is filled in and waits for you.")
        await shoot("done")
        ui.mascot.end("", asks: false, failed: true)
        await shoot("problem")
        say("the user's app stayed in front", NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        say("it never took the keyboard", NSApp.keyWindow == nil)
        let now = footprintMB()
        say("memory for the mascot and its pad", now - before <= 25, "\(now - before) MB more, cards and pictures of this test included")
        ui.usesMascot = false
        await pause(0.3)
        say("it goes when the mode is off", !ui.mascot.isShown)
    }

    /// Everything back on the user's displays and the screen gone. Then the test closes what it opened.
    func endTask(_ desktop: SecondScreenDesktop) async {
        let held = desktop.heldWindows, bounds = desktop.frameBounds()
        let began = Date(), stuck = await desktop.tidy()
        say("tidy up", stuck.isEmpty && !desktop.isThere, "\(Int(Date().timeIntervalSince(began) * 1000)) ms\(stuck.isEmpty ? "" : ", stuck: \(stuck.joined(separator: ", "))")")
        if let bounds { say("no display is left there", !SecondScreen.active().map(CGDisplayBounds).contains(bounds)) }
        await closeTestWindows(held)
    }

    func closeTestWindows(_ held: [KeptWindow]) async {
        for window in held where !window.borrowed {
            let now = WindowMover.frame(of: window)
            say("\(window.app)'s window is back at its first place", now == window.home, now == window.home ? "" : "\(now.map { "\($0)" } ?? "gone") instead of \(window.home)")
            if let element = WindowMover.element(of: window), let button = AX.child(element, kAXCloseButtonAttribute) { AX.press(button) }
            let closed = await until(3) { WindowMover.listed(of: window.pid)?.contains { $0.id == window.id && $0.onScreen } != true }
            say("  closed", closed)
            if window.startedApp { NSRunningApplication(processIdentifier: window.pid)?.terminate() }
        }
    }

    /// Like `task`, but this process is killed with a window on the hidden screen.
    func crashInTask(_ desktop: SecondScreenDesktop) async throws {
        let folder = try folder(), file = folder.appendingPathComponent("glide-crash-test.txt")
        try "blank test".write(to: file, atomically: true, encoding: .utf8)
        try await desktop.perform(.open(file.path, app: "TextEdit"))
        say("killing this process now", desktop.heldWindows.count == 1, folder.path)
        fflush(stdout)
        kill(getpid(), SIGKILL)
    }

    /// What the next launch does after that.
    func repairAfterCrash() async {
        let left = (try? JSONDecoder().decode([KeptWindow].self, from: Data(contentsOf: WindowKeeper.defaultFile))) ?? []
        say("the crashed run left a note of its window", left.count == 1)
        say("no hidden display is left", !SecondScreen.active().contains(where: SecondScreen.isHidden))
        for window in left { say("where macOS put it", nil, "\(WindowMover.frame(of: window).map { "\($0)" } ?? "gone"), it belongs at \(window.home)") }
        await WindowKeeper().repair()
        say("the note is gone", !FileManager.default.fileExists(atPath: WindowKeeper.defaultFile.path))
        await closeTestWindows(left)
    }

    /// How long words wait for the speech model after it was let go for being idle.
    func speech() async {
        let store = await SpeechModelStore.shared, model = await store.selected
        guard model != .apple else { return say("speech model", nil, "none is picked") }
        let service = SpeechService(root: SpeechModelStore.defaultRoot, idleLimit: 2, isShortOfMemory: { false }) { try await SpeechBackend.load($0, from: $1) }
        var began = Date()
        let failed = await service.use(model)?.value
        say("load \(model.name)", failed == nil, "\(Int(Date().timeIntervalSince(began) * 1000)) ms")
        for round in 1...2 {
            for _ in 0..<100 where await service.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
            say("it is let go when idle", await !service.isReady)
            began = Date()
            await service.wake()
            // A tone: only the time matters.
            _ = await service.text(for: (0..<32_000).map { 0.2 * sinf(Float($0) * 0.1) }, builtIn: "")
            say("the next words had it, round \(round)", await service.isReady, "\(Int(Date().timeIntervalSince(began) * 1000)) ms with the reload")
        }
    }

    // MARK: Parts

    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glide-second-screen-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func textEdit(on screen: SecondScreen) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("glide-test.txt")
        try (1...200).map { "line \($0) of a blank test" }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        guard let w = await open("com.apple.TextEdit", on: screen, titled: "glide-test", { config, app in
            try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: config)
        }) else { return }
        guard let area = AX.find(w.ax, where: { AX.text($0, kAXRoleAttribute) == "AXTextArea" }).hit else {
            say("find the text", false)
            return await close(w)
        }
        let before = await picture(of: screen)
        _ = await attempt("insert text through Accessibility", 1) {
            _ = AX.select(area, 0, 0)
            AX.set(area, kAXSelectedTextAttribute, "AXTEXT " as CFString)
        } took: { AX.text(area).contains("AXTEXT ") }
        await drew(since: before, on: screen, "typed")
        _ = await attempt("keys, public, app not told it is active", 0.8) { await AppInput.type("k1k ", in: w.window, .open) } took: { AX.text(area).contains("k1k ") }
        let told = AppInput.activate(w.window, true)
        say("tell the app it is active", told == nil, told?.rawValue ?? "")
        try? await Task.sleep(nanoseconds: 80_000_000)
        _ = await attempt("keys, public, app told it is active", 0.8) { await AppInput.type("k2k ", in: w.window, .open) } took: { AX.text(area).contains("k2k ") }
        _ = await attempt("keys, private, app told it is active", 0.8) { await AppInput.type("k3k ", in: w.window, .server) } took: { AX.text(area).contains("k3k ") }
        AppInput.activate(w.window, false)
        await clickAndScroll(w, area)
        await close(w)
    }

    private func clickAndScroll(_ w: Opened, _ area: AXUIElement) async {
        var spot = 0.25
        func clicks(_ when: String) async {
            for route in [AppInput.Route.open, .server] {
                _ = AX.select(area, 0, 0)
                spot += 0.12
                let at = CGPoint(x: w.window.frame.minX + 60, y: w.window.frame.minY + w.window.frame.height * spot)
                _ = await attempt("click, \(route.rawValue), \(when)", 0.8) { await AppInput.click(w.window, at: at, primed: false, route) } took: { (AX.range(area)?.location ?? 0) > 0 }
            }
        }
        func menu(_ when: String) async {
            _ = AX.select(area, 0, 0)
            var why = ""
            _ = await attempt("menu command, \(when)", 1) {
                do { if try !MenuPath.find(["Edit", "Select All"], pid: w.window.pid).press() { why = "not taken" } } catch { why = error.localizedDescription }
            } took: { (AX.range(area)?.length ?? 0) > 100 }
            if !why.isEmpty { say("menu command, \(when)", nil, why) }
        }
        await clicks("app not told it is active")
        await menu("app not told it is active")
        AppInput.activate(w.window, true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        await clicks("app told it is active")
        await menu("app told it is active")
        AppInput.activate(w.window, false)
        for route in [AppInput.Route.open, .server] {
            let from = AX.range(area, kAXVisibleCharacterRangeAttribute)?.location ?? 0
            let middle = CGPoint(x: w.window.frame.midX, y: w.window.frame.midY)
            _ = await attempt("scroll, \(route.rawValue)", 0.8) { AppInput.scroll(w.window, at: middle, dy: 300, route) } took: {
                (AX.range(area, kAXVisibleCharacterRangeAttribute)?.location ?? 0) > from
            }
        }
    }

    func finder(on screen: SecondScreen) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for i in 1...40 { try Data("test".utf8).write(to: folder.appendingPathComponent("glide test \(i).txt")) }
        guard let w = await open("com.apple.finder", on: screen, titled: folder.lastPathComponent, { config, app in
            try await NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: config)
        }) else { return }
        func item(_ name: String) -> AXUIElement? {
            AX.find(w.ax, where: { ["AXImage", "AXTextField", "AXStaticText"].contains(AX.text($0, kAXRoleAttribute)) && (AX.text($0).contains(name) || AX.text($0, kAXFilenameAttribute).contains(name)) }).hit
        }
        /// Finder's status bar can be off, so the selection is read from whatever list or icon view is showing.
        func selected() -> Int {
            var most = 0
            _ = AX.find(w.ax) { e in
                most = max(most, AX.children(e, kAXSelectedChildrenAttribute).count, AX.children(e, kAXSelectedRowsAttribute).count)
                return false
            }
            return most
        }
        let before = await picture(of: screen)
        let wasSelected = selected()
        for route in [AppInput.Route.open, .server] {
            guard let e = item(route == .open ? "glide test 1.txt" : "glide test 2.txt") ?? item("glide test"), let f = AX.frame(e) else {
                say("find a file", false)
                break
            }
            AppInput.activate(w.window, route == .server)
            if await attempt("click a file, \(route.rawValue)\(route == .server ? ", app told it is active" : "")", 1, { await AppInput.click(w.window, at: CGPoint(x: f.midX, y: f.midY), primed: false, route) }, took: { selected() > wasSelected }) { break }
        }
        AppInput.activate(w.window, false)
        await drew(since: before, on: screen, "selected")
        await close(w)
    }

    /// Its title holds everything that happened in the page, so the result is read without the page's elements.
    static let page = """
        <!doctype html><meta charset=utf-8><title>GLIDETEST</title><body style="font:18px system-ui;padding:24px">
        <button id=b style="font-size:24px;padding:16px 40px">Count</button> <input id=i placeholder="field" style="font-size:20px">
        <textarea id=t aria-label="area" rows=3 style="font-size:20px"></textarea><div id=c contenteditable role=textbox aria-label="rich" style="border:1px solid;min-height:40px;margin-top:20px"></div>
        <div style="height:4000px">scroll</div><script>let n=0,k=0,s=0;const show=()=>document.title='GLIDETEST'+location.hash+' n='+n+' k='+k+' s='+s+' i='+i.value+' t='+t.value+' c='+c.innerText.trim()+' v='+document.visibilityState;
        b.onclick=e=>{n++;show()};onkeydown=e=>{if(e.code=='F19'){k++;show()}};i.oninput=t.oninput=c.oninput=show;onscroll=()=>{s=Math.round(scrollY);show()};document.onvisibilitychange=show;show()</script>
        """

    func chrome(on screen: SecondScreen, byMenu: Bool) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("glide-test.html")
        try Self.page.write(to: file, atomically: true, encoding: .utf8)
        let state = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
        let profile = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: state))) as? [String: Any]).flatMap { $0["profile"] as? [String: Any] }?["last_used"] as? String
        guard let profile, !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else {
            return say("chrome", nil, "Chrome is not running or has no last profile, so it was not tested")
        }
        let opened: Opened?
        if byMenu {
            opened = await open("com.google.Chrome", on: screen) { _, _ in
                guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first?.processIdentifier else { return nil }
                guard try MenuPath.find(["File", "New Window"], pid: pid).press() else { throw GlideError("Chrome did not take the menu command") }
                return nil
            }
        } else {
            opened = await open("com.google.Chrome", on: screen, titled: "GLIDETEST") { config, app in
                // A second start hands its arguments to the Chrome that is running, and ends.
                config.createsNewApplicationInstance = true
                config.arguments = ["--profile-directory=\(profile)", "--new-window", file.absoluteString]
                return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
            }
        }
        guard let w = opened else { return }
        if byMenu { await visit(file.absoluteString, in: w) }
        if AX.text(w.ax, kAXTitleAttribute).contains("GLIDETEST") { await webPage(w, on: screen) }
        await close(w)
    }

    /// The address goes into this window's own bar, whichever window the user is in.
    private func visit(_ address: String, in w: Opened) async {
        guard let bar = AX.find(w.ax, where: { AX.text($0, kAXRoleAttribute) == "AXTextField" }).hit else { return say("find the address bar", false) }
        func there() -> Bool { AX.text(w.ax, kAXTitleAttribute).contains("GLIDETEST") }
        AX.set(bar, kAXFocusedAttribute, kCFBooleanTrue)
        AX.set(bar, kAXValueAttribute, address as CFString)
        if await attempt("open an address, Accessibility only", 1.5, { AXUIElementPerformAction(bar, kAXConfirmAction as CFString) }, took: there) { return }
        AppInput.activate(w.window, true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        AX.set(bar, kAXFocusedAttribute, kCFBooleanTrue)
        AX.set(bar, kAXValueAttribute, address as CFString)
        _ = await attempt("open an address, with Return sent to the app", 3, { AppInput.press(36, in: w.window, .open) }, took: there)
        AppInput.activate(w.window, false)
    }

    private func webPage(_ w: Opened, on screen: SecondScreen) async {
        func title() -> String { AX.text(w.ax, kAXTitleAttribute) }
        if let root = AXAccess.application(w.window.pid, timeout: 0.6) {
            if !AX.set(root, "AXManualAccessibility", kCFBooleanTrue) { AX.set(root, "AXEnhancedUserInterface", kCFBooleanTrue) }
        }
        func control(_ role: String, _ name: String) -> AXUIElement? {
            AX.find(w.ax) { e in
                AX.text(e, kAXRoleAttribute) == role
                    && [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].contains { AX.text(e, $0) == name }
            }.hit
        }
        var button: AXUIElement?
        _ = await until(6) {
            button = control("AXButton", "Count")
            return button != nil
        }
        guard let button, let field = control("AXTextField", "field"), let area = control("AXTextArea", "area") else {
            return say("read the page's elements", false)
        }
        say("read the page's elements", true)
        say("page counts itself visible", title().contains("v=visible"))
        let before = await picture(of: screen)
        _ = await attempt("press a button through Accessibility", 1.5) { AX.press(button) } took: { title().contains("n=1 ") }
        _ = await attempt("set a field through Accessibility", 1.5) { AX.set(field, kAXValueAttribute, "AXFIELD" as CFString) } took: { title().contains("i=AXFIELD") }
        await drew(since: before, on: screen, "filled")
        func count() -> Int { Int(title().components(separatedBy: "n=").last?.prefix { $0.isNumber } ?? "") ?? -1 }
        for (name, primed, route, active) in [("click, public", false, AppInput.Route.open, false), ("click, private", false, .server, false), ("click, private, primed", true, .server, false),
                                              ("click, public, app told it is active", false, .open, true), ("click, private, primed, app told it is active", true, .server, true)] {
            guard let f = AX.frame(button) else { continue }
            AppInput.activate(w.window, active)
            try? await Task.sleep(nanoseconds: 80_000_000)
            let was = count()
            _ = await attempt(name, 1.2) { await AppInput.click(w.window, at: CGPoint(x: f.midX, y: f.midY), primed: primed, route) } took: { count() > was }
        }
        AppInput.activate(w.window, false)
        AX.set(area, kAXFocusedAttribute, kCFBooleanTrue)
        _ = await attempt("keys, public, app not told it is active", 1) { await AppInput.type("k1k", in: w.window, .open) } took: { title().contains("k1k") }
        AppInput.activate(w.window, true)
        try? await Task.sleep(nanoseconds: 80_000_000)
        AX.set(area, kAXFocusedAttribute, kCFBooleanTrue)
        _ = await attempt("keys, public, app told it is active", 1) { await AppInput.type("k2k", in: w.window, .open) } took: { title().contains("k2k") }
        if let rich = control("AXTextArea", "rich") {
            AX.set(rich, kAXFocusedAttribute, kCFBooleanTrue)
            _ = await attempt("keys in rich text, private", 1) { await AppInput.type("k3k", in: w.window, .server) } took: { title().contains("c=k3k") }
        } else { say("find the rich text field", false) }
        AppInput.activate(w.window, false)
        for route in [AppInput.Route.open, .server] {
            let was = title().components(separatedBy: " s=").last?.prefix { $0.isNumber } ?? ""
            let middle = CGPoint(x: w.window.frame.midX, y: w.window.frame.midY + 100)
            _ = await attempt("scroll, \(route.rawValue)", 1.2) { AppInput.scroll(w.window, at: middle, dy: 300, route) } took: { title().components(separatedBy: " s=").last?.prefix { $0.isNumber } ?? "" != was }
        }
    }

    /// The user types in one Chrome window while Glide works in another. Both hold the blank page.
    func chromeWithTheUser(on screen: SecondScreen) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("glide-test.html")
        try Self.page.write(to: file, atomically: true, encoding: .utf8)
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first?.processIdentifier,
              let root = AXAccess.application(pid, timeout: 0.6) else { return say("chrome", nil, "Chrome is not running, so it was not tested") }
        func newWindow(_ hash: String, at place: CGRect?) async -> Opened? {
            guard let w = await open("com.google.Chrome", on: screen, at: place, { _, _ in
                guard try MenuPath.find(["File", "New Window"], pid: pid).press() else { throw GlideError("Chrome did not take the menu command") }
                return nil
            }) else { return nil }
            await visit(file.absoluteString + hash, in: w)
            return w
        }
        guard let glide = await newWindow("#glide", at: nil) else { return }
        let main = CGDisplayBounds(CGMainDisplayID())
        guard let user = await newWindow("#user", at: CGRect(x: main.minX + 120, y: main.minY + 120, width: 900, height: 600)) else { return await close(glide) }
        if !AX.set(root, "AXManualAccessibility", kCFBooleanTrue) { AX.set(root, "AXEnhancedUserInterface", kCFBooleanTrue) }
        func part(_ w: Opened, _ role: String, _ name: String) -> AXUIElement? {
            AX.find(w.ax) { e in AX.text(e, kAXRoleAttribute) == role && [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].contains { AX.text(e, $0) == name } }.hit
        }
        var users: AXUIElement?, button: AXUIElement?, field: AXUIElement?, area: AXUIElement?
        _ = await until(6) {
            users = part(user, "AXTextArea", "area"); button = part(glide, "AXButton", "Count")
            field = part(glide, "AXTextField", "field"); area = part(glide, "AXTextArea", "area")
            return users != nil && button != nil && field != nil && area != nil
        }
        guard let users, let button, let field, let area else {
            say("read both pages", false)
            await close(user)
            return await close(glide)
        }
        /// Chrome is in front with the user's test window, so a key pressed now lands there and in nothing else.
        func usersTurn() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && AX.child(root, kAXFocusedWindowAttribute).flatMap(AX.number) == user.window.id
        }
        AX.set(root, kAXFrontmostAttribute, kCFBooleanTrue)
        AXUIElementPerformAction(user.ax, kAXRaiseAction as CFString)
        AX.set(user.ax, kAXMainAttribute, kCFBooleanTrue)
        AX.set(users, kAXFocusedAttribute, kCFBooleanTrue)
        guard await until(3, usersTurn) else {
            say("the user's Chrome window has the keyboard", false)
            await close(user)
            return await close(glide)
        }
        func typed(_ w: Opened) -> String { AX.text(w.ax, kAXTitleAttribute).components(separatedBy: " t=").last?.components(separatedBy: " c=").first ?? "" }
        func title() -> String { AX.text(glide.ax, kAXTitleAttribute) }
        var sent = 0
        // Clicks and scrolls only: whether the test's own keys are counted is not known here.
        let handsBefore = clicks()
        func arrived() -> Int { Int(AX.text(user.ax, kAXTitleAttribute).components(separatedBy: " k=").last?.prefix { $0.isNumber } ?? "") ?? -1 }
        /// Glide does something while the user types ten keys around it.
        func meanwhile(_ what: String, _ act: () async -> Void, took: () -> Bool) async {
            func keys(_ n: Int) async {
                for _ in 0..<n where usersTurn() && !IsSecureEventInputEnabled() {
                    pressQuietKey()
                    sent += 1
                    try? await Task.sleep(nanoseconds: 30_000_000)
                }
            }
            guard !isOver else { return }
            guard clicks() == handsBefore else { return say(what, nil, "left out: someone is using the Mac") }
            await keys(5)
            await act()
            await keys(5)
            let ok = await until(1, took)
            let kept = usersTurn(), all = await until(1) { arrived() == sent } && typed(user).isEmpty
            say("\(what), while the user types in Chrome", ok && kept && all,
                "\(ok ? "worked" : "no effect"), \(kept ? "the user kept the keyboard" : "THE USER LOST THE KEYBOARD"), \(all ? "all \(sent) keys arrived" : "\(sent) typed, \(arrived()) arrived\(typed(user).isEmpty ? "" : ", WITH GLIDE'S KEYS")")")
            if !kept {
                AXUIElementPerformAction(user.ax, kAXRaiseAction as CFString)
                AX.set(user.ax, kAXMainAttribute, kCFBooleanTrue)
                AX.set(users, kAXFocusedAttribute, kCFBooleanTrue)
                _ = await until(1, usersTurn)
            }
        }
        await meanwhile("press a button") { AX.press(button) } took: { title().contains("n=1 ") }
        await meanwhile("set a field") { AX.set(field, kAXValueAttribute, "AXFIELD" as CFString) } took: { title().contains("i=AXFIELD") }
        await meanwhile("insert at the caret") { AX.set(area, kAXSelectedTextAttribute, "AXAREA" as CFString) } took: { typed(glide).contains("AXAREA") }
        await meanwhile("scroll") {
            AppInput.scroll(glide.window, at: CGPoint(x: glide.window.frame.midX, y: glide.window.frame.midY + 100), dy: 200, .server)
        } took: { !title().contains(" s=0 ") }
        await meanwhile("scroll back") {
            AppInput.scroll(glide.window, at: CGPoint(x: glide.window.frame.midX, y: glide.window.frame.midY + 100), dy: -400, .server)
        } took: { title().contains(" s=0 ") }
        var clicked: AppInput.Refusal?
        if let f = AX.frame(button) {
            await meanwhile("a click in Glide's window is refused") {
                clicked = await AppInput.click(glide.window, at: CGPoint(x: f.midX, y: f.midY), primed: true, .server)
            } took: { clicked == .inFront && title().contains("n=1 ") }
        }
        var refused: AppInput.Refusal?
        await meanwhile("keys for Glide's window are refused") { refused = await AppInput.type("kkk", in: glide.window, .server) } took: { refused == .inFront && !title().contains("kkk") }
        var untold: AppInput.Refusal?
        await meanwhile("telling Chrome that Glide's window is active is refused") { untold = AppInput.activate(glide.window, true) } took: { untold == .inFront }
        await close(user)
        await close(glide)
    }

    /// For a window an earlier run could not close: only that one, and only while it is an empty new tab.
    func closeLeftover(_ id: CGWindowID) async {
        guard let pid = Listed.all().first(where: { $0.id == id })?.pid, let root = AXAccess.application(pid, timeout: 0.6),
              let window = AX.children(root, kAXWindowsAttribute).first(where: { AX.number(of: $0) == id }) else { return say("find window \(id)", false) }
        let tabs = AX.find(window) { AX.text($0, kAXRoleAttribute) == "AXTabGroup" }.hit.map { AX.children($0, kAXTabsAttribute).count } ?? -1
        guard AX.text(window, kAXTitleAttribute).hasPrefix("New Tab - "), tabs == 1 else {
            return say("window \(id) is an empty new tab", false, "\(tabs) tabs, so it was left open")
        }
        if let button = AX.child(window, kAXCloseButtonAttribute) { AX.press(button) }
        say("close window \(id), an empty new tab", await until(3) { !Listed.all().contains { $0.id == id && $0.onScreen } })
    }

    /// A VS Code of its own with an empty profile, so no window, setting or extension of the user's takes part.
    func vsCode(on screen: SecondScreen) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("glide-test.txt"), user = folder.appendingPathComponent("data/User")
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try "start\n".write(to: file, atomically: true, encoding: .utf8)
        try #"{"files.autoSave":"afterDelay","files.autoSaveDelay":100,"editor.accessibilitySupport":"on","workbench.startupEditor":"none","security.workspace.trust.enabled":false,"telemetry.telemetryLevel":"off","update.mode":"none","chat.disableAIFeatures":true}"#
            .write(to: user.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        guard let w = await open("com.microsoft.VSCode", on: screen, titled: "glide-test", ownInstance: true, { config, app in
            config.createsNewApplicationInstance = true
            config.arguments = ["--user-data-dir=\(folder.appendingPathComponent("data").path)", "--extensions-dir=\(folder.appendingPathComponent("ext").path)", "--new-window", file.path]
            return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
        }) else { return }
        func saved() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        if let root = AXAccess.application(w.window.pid, timeout: 0.6) { AX.set(root, "AXManualAccessibility", kCFBooleanTrue) }
        var editor: AXUIElement?
        _ = await until(8) {
            editor = AX.find(w.ax, where: { AX.text($0, kAXRoleAttribute) == "AXTextArea" }).hit
            return editor != nil
        }
        say("read the editor's elements", editor != nil)
        let before = await picture(of: screen)
        let at = CGPoint(x: w.window.frame.midX, y: w.window.frame.midY)
        if !isOver { await AppInput.click(w.window, at: at, primed: true, .server) }
        AppInput.activate(w.window, true)
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let editor { AX.set(editor, kAXFocusedAttribute, kCFBooleanTrue) }
        _ = await attempt("keys, public, app told it is active", 2) { await AppInput.type("k1k", in: w.window, .open) } took: { saved().contains("k1k") }
        _ = await attempt("keys, private, app told it is active", 2) { await AppInput.type("k2k", in: w.window, .server) } took: { saved().contains("k2k") }
        if let editor { _ = await attempt("insert text through Accessibility", 2) { AX.set(editor, kAXSelectedTextAttribute, "AXTEXT" as CFString) } took: { saved().contains("AXTEXT") } }
        await drew(since: before, on: screen, "typed")
        AppInput.activate(w.window, false)
        await close(w)
    }

    /// Only opens, places, looks and counts. Its window goes back to where it was, and nothing is typed or pressed.
    func look(_ bundle: String, on screen: SecondScreen) async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else {
            return say(bundle, nil, "it is already open with windows of yours, so it was left alone")
        }
        guard let w = await open(bundle, on: screen, { config, app in try await NSWorkspace.shared.openApplication(at: app, configuration: config) }) else { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if let root = AXAccess.application(w.window.pid, timeout: 0.6) { AX.set(root, "AXManualAccessibility", kCFBooleanTrue) }
        var seen = 0
        _ = await until(5) {
            seen = AX.find(w.ax, within: 2, where: { _ in false }).seen
            return seen > 40
        }
        say("its elements can be read", seen > 40, "\(seen) elements")
        if let image = await picture(of: screen)?.cropping(to: w.window.frame.offsetBy(dx: -screen.bounds.minX, dy: -screen.bounds.minY)), let shot = raster(image) {
            say("it draws there", Set(shot.pixels).count > 12, "\(Set(shot.pixels).count) shades of grey")
        } else { say("it draws there", false, "no picture") }
        await close(w, saves: false)
    }
}

/// Processor time this process has used so far.
private func processSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

private func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
}

@MainActor
func runSecondScreenEval(_ arguments: [String]) async -> Bool {
    let part = arguments.first ?? "check"
    let trial = Trial(part: part, pictures: arguments.count > 1 ? URL(fileURLWithPath: arguments[1]) : nil)
    print("== \(part), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    trial.say("Accessibility is on for this run", AXAccess.hasControl)
    trial.say("Screen Recording is on for this run", CGPreflightScreenCaptureAccess())
    trial.say("virtual displays are offered", SecondScreen.isAvailable)
    trial.say("private functions are there", AppInput.missing.isEmpty, AppInput.missing.joined(separator: ", "))
    guard trial.failed == 0, part != "check" else { return trial.failed == 0 }
    guard MacDesktop.usable(CGSessionCopyCurrentDictionary() as? [String: Any]) else {
        trial.say("the Mac is unlocked", false)
        return false
    }
    if part.hasPrefix("close:"), let id = CGWindowID(part.dropFirst(6)) {
        await trial.closeLeftover(id)
        return trial.failed == 0
    }
    // Whatever hangs, the hidden display and the test's window go with the process.
    DispatchQueue.global().asyncAfter(deadline: .now() + 50) { trial.giveUp() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 80) {
        print("FAIL  ran out of time; a window or an app the test opened may still be there")
        fflush(stdout)
        _exit(3)
    }

    let usersApp = NSWorkspace.shared.frontmostApplication, touched = clicks()
    // Not once somebody has clicked or typed: they chose what is in front.
    var taken = false
    defer { if clicks() == touched, !taken { usersApp?.activate() } }
    NSApp.setActivationPolicy(.regular)
    // Counts only real movements, not events sent to one app.
    func handMoves() -> UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .mouseMoved) }
    let mouse = CGEvent(source: nil)?.location ?? .zero, hand = handMoves(), board = NSPasteboard.general.changeCount, memory = footprintMB()
    let displays = SecondScreen.active(), main = CGMainDisplayID(), places = displays.map(CGDisplayBounds)
    let before = Dictionary(Listed.all().filter { $0.layer == 0 && $0.onScreen }.map { ($0.id, $0.frame) }) { a, _ in a }
    func moved() -> [String] {
        Listed.all().compactMap { w in
            guard let was = before[w.id], was != w.frame else { return nil }
            func words(_ f: CGRect) -> String { "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))" }
            return "\(NSRunningApplication(processIdentifier: w.pid)?.localizedName ?? "?") from \(words(was)) to \(words(w.frame))"
        }
    }
    func untouched(_ when: String) async {
        // While macOS slides from one desktop to another, windows are listed where the slide has them.
        _ = await trial.until(3) { moved().isEmpty }
        trial.say("the user's displays are as they were \(when)", CGMainDisplayID() == main && displays.map(CGDisplayBounds) == places, "\(displays.count) displays")
        trial.say("the user's windows are where they were \(when)", moved().isEmpty, moved().isEmpty ? "\(before.count) windows" : moved().joined(separator: "; "))
    }

    func onScreen() async -> Bool {
        let began = Date(), screen: SecondScreen
        do { screen = try await Task.detached { try SecondScreen() }.value } catch {
            trial.say("create the hidden screen", false, error.localizedDescription)
            return false
        }
        let bounds = screen.bounds
        trial.say("create the hidden screen", bounds.size == SecondScreen.size, "\(Int(Date().timeIntervalSince(began) * 1000)) ms, at \(Int(bounds.minX)), \(Int(bounds.minY))")
        trial.say("it touches the others only at a corner", SecondScreen.touchesOnlyAtCorners(bounds, places))
        try? await Task.sleep(nanoseconds: 500_000_000)
        await untouched("with it")
        if part == "screen" {
            let shot = await trial.picture(of: screen, "empty")
            trial.say("take a picture of it", shot != nil)
        } else if part == "chrome-same" {
            do { try await Task.detached { try await trial.chromeWithTheUser(on: screen) }.value } catch { trial.say("run", false, error.localizedDescription) }
        } else {
            await besideTheUser(screen)
        }
        trial.say("memory of this process", nil, "\(memory) MB before, \(footprintMB()) MB now")
        let removing = Date(), gone = await Task.detached { screen.remove() }.value
        trial.say("remove the hidden screen", gone, "\(Int(Date().timeIntervalSince(removing) * 1000)) ms")
        return true
    }

    func besideTheUser(_ screen: SecondScreen?) async {
        let user = StandIn()
        guard await user.open() else { return trial.say("the test's own window came to the front", false, "nothing was tried") }
        trial.say("macOS counts the test's own keys as real ones", nil, user.ownKeysCount == 1 ? "yes" : "no")
        user.startTyping()
        // Nothing more is started once someone uses the Mac; what is open is left for the clean-up of its part.
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                if user.userIsHere { trial.giveUp() }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { watch.cancel() }
        let run = Task.detached { () -> String? in
            do {
                guard let screen else {
                    let desktop = SecondScreenDesktop()
                    if part == "task-crash" { try await trial.crashInTask(desktop) }
                    do { try await trial.task(desktop) } catch { trial.say("run", false, error.localizedDescription) }
                    await trial.endTask(desktop)
                    return nil
                }
                switch part {
                case "textedit": try await trial.textEdit(on: screen)
                case "finder": try await trial.finder(on: screen)
                case "chrome": try await trial.chrome(on: screen, byMenu: false)
                case "chrome-menu": try await trial.chrome(on: screen, byMenu: true)
                case "crash":
                    let folder = try trial.folder(), file = folder.appendingPathComponent("glide-crash-test.txt")
                    try "blank test".write(to: file, atomically: true, encoding: .utf8)
                    _ = await trial.open("com.apple.TextEdit", on: screen, titled: "glide-crash-test") { config, app in
                        try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: config)
                    }
                    trial.say("killing this process now", nil, folder.path)
                    kill(getpid(), SIGKILL)
                case "vscode": try await trial.vsCode(on: screen)
                case _ where part.hasPrefix("look:"): await trial.look(String(part.dropFirst(5)), on: screen)
                default: return "there is no part called \(part)"
                }
                return nil
            } catch { return error.localizedDescription }
        }
        if let why = await run.value { trial.say("run", false, why) }
        let front = user.isInFront
        taken = user.userIsHere
        await user.stop()
        trial.say("the user's app stayed in front", user.stolenBy.isEmpty && front, user.stolenBy.isEmpty ? "" : "taken by \(user.stolenBy.joined(separator: "; "))")
        trial.say("no key of the user's was lost or added", user.received == user.posted && user.stray.isEmpty,
                  "\(user.posted) typed, \(user.received) arrived\(user.stray.isEmpty ? "" : ", with others")")
        trial.say("the clipboard was not touched", NSPasteboard.general.changeCount == board)
        let now = CGEvent(source: nil)?.location ?? .zero
        trial.say("the pointer did not move", now == mouse ? true : handMoves() == hand ? false : nil, now == mouse ? "" : handMoves() == hand ? "" : "a hand moved it")
        user.close()
    }

    if part == "handoff" {
        await Task.detached {
            let desktop = SecondScreenDesktop()
            do { try await trial.handOff(desktop) } catch { trial.say("run", false, error.localizedDescription) }
            await trial.endTask(desktop)
        }.value
    } else if part == "mascot" {
        // Like the app itself: a menu bar app that never comes to the front.
        NSApp.setActivationPolicy(.accessory)
        await trial.mascot()
    } else if part == "speech" {
        await trial.speech()
    } else if part == "task-repair" {
        await Task.detached { await trial.repairAfterCrash() }.value
    } else if part.hasPrefix("task") {
        await besideTheUser(nil)
        trial.say("memory of this process", nil, "\(memory) MB before, \(footprintMB()) MB now")
    } else {
        guard await onScreen() else { return false }
    }
    try? await Task.sleep(nanoseconds: 500_000_000)
    await untouched("after it")
    if trial.isOver { trial.say("everything was tried", false, "stopped early: someone used the Mac, or 50 seconds were over") }
    return trial.failed == 0
}
