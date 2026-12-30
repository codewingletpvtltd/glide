import AppKit
import ScreenCaptureKit

/// Mark an area: a dim layer over one display where the user drags a box, or clicks a window, and the picture of what
/// is under it. A window also brings its text, including what is scrolled out of sight.
/// It can never trap the Mac: Esc, a right click, a minute without a box, a Space or display change, or another
/// app coming forward all close it.
@MainActor
final class AreaPicker {
    struct Picked {
        /// A window's picture may still be on its way, so that Chat has a place for it from the start and does not send without it.
        let image: () async throws -> CGImage
        /// Global screen points, top-left origin.
        let rect: CGRect
        /// Set when a whole window was chosen.
        var window: WindowPick?
        /// What the window says, when it could be read. Screen content, not the user's words.
        var text: () async -> String? = { nil }
    }

    /// One window on screen, as the window server lists it.
    struct WindowPick: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let app: String
        let title: String
        /// Global screen points, top-left origin.
        let bounds: CGRect

        /// For the attachment, e.g. "Budget.xlsx".
        var name: String { title.isEmpty ? app : title }
    }

    static let timeout: TimeInterval = 60
    /// Once there is a box the user may be adjusting it, so the layer waits longer.
    static let boxTimeout: TimeInterval = 300
    private var panel: NSPanel?
    /// The picture of the display is being taken and the layer is not up yet.
    private var waiting = false
    /// Tells a picture that arrives late that its request was closed.
    private var session = 0
    private var observers: [NSObjectProtocol] = []
    private var escape: [Any] = []
    private var timer: Timer?
    private var done: ((Picked) -> Void)?
    /// The window the user clicked, while the box is still as the click made it.
    private var clicked: Picked?
    var problem: (String) -> Void = { _ in }
    /// Runs once each time the layer goes away, picked or not.
    var closed: () -> Void = {}

    var isOpen: Bool { panel != nil || waiting }

    nonisolated init() {}

    func start(_ done: @escaping (Picked) -> Void) {
        guard !isOpen else { return }
        guard CGPreflightScreenCaptureAccess() else {
            return problem("Glide needs Screen Recording to mark an area. Turn it on in Glide's Settings > Permissions.")
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return problem("Glide could not find the display under the pointer. Move the pointer and try again.") }
        guard Self.displays().first(where: { $0.info.id == id })?.allowed == true else {
            return problem("Glide is switched off for this display. Move the pointer to another one, or turn it on in Settings > Displays.")
        }
        self.done = done
        waiting = true
        session += 1
        let session = session
        // The layer opens only once the picture is here, so a slow capture cannot trap the pointer under it.
        Task { @MainActor in
            do {
                let picture = try await Self.capture(display: id, rect: CGDisplayBounds(id))
                guard waiting, session == self.session else { return }
                guard NSScreen.screens.contains(screen) else { throw GlideError("That display is no longer connected.") }
                open(on: screen, display: id, picture: picture)
            } catch {
                guard waiting, session == self.session else { return }
                close()
                problem(Self.captureProblem(error))
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        let closeNow: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        observers = [
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: closeNow),
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: closeNow),
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: closeNow),
        ]
        // The panel can lose key status to another app, or to another window of Glide's; Esc must still work.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.close() }
        }) { escape.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { escape.append(local) }
    }

    /// `picture` is the whole display as it was when the user asked. A drawn box is cut from it, so nothing that
    /// opens later can get in. A clicked window is taken alone at the click, since others may cover it here.
    private func open(on screen: NSScreen, display id: CGDirectDisplayID, picture: CGImage) {
        waiting = false
        let p = AreaPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        // Opened by the hotkey while another app is in front, so it must not hide with Glide inactive.
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let frozen = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        frozen.wantsLayer = true
        frozen.layer?.contents = picture
        let view = AreaView(frame: frozen.bounds)
        view.autoresizingMask = [.width, .height]
        frozen.addSubview(view)
        let primary = Self.primaryHeight(screen.frame)
        // A never-touch window is not in the picture, so it must not light up either.
        let windows = Self.snapWindows(NeverTouch.windows() ?? [], blocked: { NeverTouch.blocks(pid: $0) })
        view.onCancel = { [weak self] in self?.close() }
        view.onPick = { [weak self, weak view] r in
            let rect = Self.globalRect(r, screenFrame: screen.frame, primaryHeight: primary)
            // Return in the middle of a drag: the box is no longer the window.
            if view?.clicked == nil { self?.clicked = nil }
            self?.picked(rect, display: CGDisplayBounds(id), picture: picture)
        }
        view.windowAt = { p in
            let point = Self.globalPoint(p, screenFrame: screen.frame, primaryHeight: primary)
            return windows.first { $0.bounds.contains(point) }.map { Self.localRect($0.bounds, screenFrame: screen.frame, primaryHeight: primary) }
        }
        view.onSettled = { [weak self, weak view] in
            guard let self else { return }
            closeAfter(Self.boxTimeout)
            guard let click = view?.clicked else { return clicked = nil }
            let point = Self.globalPoint(click, screenFrame: screen.frame, primaryHeight: primary)
            // A press on the box that moved nothing settles it again.
            guard clicked == nil, let window = windows.first(where: { $0.bounds.contains(point) }), Self.refusal(window) == nil else { return }
            clicked = Self.shot(of: window)
        }
        view.onCleared = { [weak self] in
            self?.clicked = nil
            self?.closeAfter(Self.timeout)
        }
        p.contentView = frozen
        p.setFrame(screen.frame, display: true)
        panel = p
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
        closeAfter(Self.timeout)
    }

    private func closeAfter(_ seconds: TimeInterval) {
        // A mouse button let go after the layer closed must not leave a timer for the next one.
        guard panel != nil else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard isOpen else { return }
        waiting = false
        session += 1
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        escape.forEach(NSEvent.removeMonitor)
        escape = []
        panel?.orderOut(nil)
        panel = nil
        done = nil
        clicked = nil
        let after = closed
        closed = {}
        after()
    }

    /// `rect` is in global screen points, top-left origin; `display` is the bounds of the display in `picture`.
    private func picked(_ rect: CGRect, display: CGRect, picture: CGImage) {
        guard let done, let crop = Self.cropRect(rect, display: display, pixels: CGSize(width: picture.width, height: picture.height)),
              let image = picture.cropping(to: crop) else { return }
        let picked = clicked ?? Picked(image: { image }, rect: rect.intersection(display))
        close()
        done(picked)
    }

    /// The window alone, whatever covers it, and its text. Both are read from now on, so they belong together.
    private static func shot(of window: WindowPick) -> Picked {
        let image = Task {
            do { return try await capture(window) } catch { throw GlideError(captureProblem(error)) }
        }
        let text = Task {
            // The picture alone is still useful when the app does not answer in time.
            try? await within(3, "The window's text could not be read in time.") {
                await Task.detached(priority: .userInitiated) { WindowText.read(window) }.value
            }
        }
        return Picked(image: { try await image.value }, rect: window.bounds, window: window, text: { await text.value })
    }

    /// Where `rect` (global points, top-left origin) lies in a picture of the display at `display`, in pixels. The
    /// scale comes from the picture itself: a screen object may be stale after a display change. Nil when nothing is left.
    nonisolated static func cropRect(_ rect: CGRect, display: CGRect, pixels: CGSize) -> CGRect? {
        let inside = rect.intersection(display)
        guard !inside.isNull, display.width > 0 else { return nil }
        let scale = pixels.width / display.width
        let crop = CGRect(x: (inside.minX - display.minX) * scale, y: (inside.minY - display.minY) * scale,
                          width: inside.width * scale, height: inside.height * scale)
            .integral.intersection(CGRect(origin: .zero, size: pixels))
        return crop.width >= 1 && crop.height >= 1 ? crop : nil
    }

    /// The windows that light up under the pointer, front to back: not Glide's own and not a never-touch app's.
    nonisolated static func snapWindows(_ windows: NeverTouch.Windows, own: pid_t = getpid(), blocked: (pid_t) -> Bool) -> [WindowPick] {
        windows.compactMap { pick($0, own: own) }.filter { !blocked($0.pid) }
    }

    /// Whether every never-touch app with a window on screen (`shown`, nil when the windows could not be listed) is
    /// among the apps the capture leaves out.
    nonisolated static func leavesOut(_ shown: Set<pid_t>?, excluded: Set<pid_t>) -> Bool {
        shown?.isSubset(of: excluded) ?? false
    }

    /// The front window of an app, without the layer: for "Add this window" in Chat.
    func addFrontWindow(of pid: pid_t, _ done: @escaping (Picked) -> Void) {
        guard CGPreflightScreenCaptureAccess() else {
            return problem("Glide needs Screen Recording to add a window. Turn it on in Glide's Settings > Permissions.")
        }
        guard let window = Self.frontWindow(of: pid, in: NeverTouch.windows() ?? []) else {
            return problem("That app has no open window to add.")
        }
        if let why = Self.refusal(window) { return problem(why) }
        done(Self.shot(of: window))
    }

    /// macOS describes its own screen capture errors in technical words.
    private nonisolated static func captureProblem(_ error: Error) -> String {
        (error as? GlideError)?.message
            ?? "macOS did not give Glide the picture. Try again, and check that Screen Recording is on in Settings > Permissions."
    }

    private static func refusal(_ window: WindowPick) -> String? {
        refusal(bundle: NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier, bounds: window.bounds,
                displays: displays().map { ($0.info.bounds, $0.allowed) })
    }

    /// Why a window may not be added, or nil. `displays`: the bounds of each one, and whether Glide may use it.
    nonisolated static func refusal(bundle: String?, bounds: CGRect, displays: [(bounds: CGRect, allowed: Bool)], list: [String: String] = NeverTouch.apps) -> String? {
        if NeverTouch.blocks(bundle: bundle, in: list) {
            return "\(NeverTouch.name(of: bundle, in: list)) is one of the apps Glide must never touch, so it was not added."
        }
        if displays.contains(where: { !$0.allowed && $0.bounds.intersects(bounds) }) {
            return "That window is on a display Glide is switched off for. Move it, or turn the display on in Settings > Displays."
        }
        return nil
    }

    private static func displays() -> [GlideScreen] {
        Displays.arrange(NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { Displays.info($0, name: s.localizedName) }
        }, .saved)
    }

    private nonisolated static func pick(_ info: [String: Any], own: pid_t) -> WindowPick? {
        guard info[kCGWindowLayer as String] as? Int ?? 0 == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict), bounds.width >= 60, bounds.height >= 60
        else { return nil }
        return WindowPick(id: id, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "Window",
                          title: info[kCGWindowName as String] as? String ?? "", bounds: bounds)
    }

    nonisolated static func frontWindow(of pid: pid_t, in windows: NeverTouch.Windows, own: pid_t = getpid()) -> WindowPick? {
        windows.lazy.compactMap { pick($0, own: own) }.first { $0.pid == pid }
    }

    private static func primaryHeight(_ screenFrame: NSRect) -> CGFloat { NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY }

    nonisolated static func globalPoint(_ p: NSPoint, screenFrame: NSRect, primaryHeight: CGFloat) -> CGPoint {
        globalRect(NSRect(origin: p, size: .zero), screenFrame: screenFrame, primaryHeight: primaryHeight).origin
    }

    /// The other way round from `globalRect`.
    nonisolated static func localRect(_ r: CGRect, screenFrame: NSRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(x: r.minX - screenFrame.minX, y: primaryHeight - r.maxY - screenFrame.minY, width: r.width, height: r.height)
    }

    private static func capture(_ window: WindowPick) async throws -> CGImage {
        try await within(5, "Glide could not take the picture of that window. Try again.") {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let found = content.windows.first(where: { $0.windowID == window.id && $0.owningApplication?.processID == window.pid }) else {
                throw GlideError("That window is no longer open.")
            }
            guard !NeverTouch.blocks(bundle: found.owningApplication?.bundleIdentifier) else {
                throw GlideError("That app is one of the apps Glide must never touch, so it was not added.")
            }
            let filter = SCContentFilter(desktopIndependentWindow: found)
            let config = SCStreamConfiguration()
            let scale = Double(filter.pointPixelScale)
            config.width = max(1, Int(filter.contentRect.width * scale))
            config.height = max(1, Int(filter.contentRect.height * scale))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    /// Cocoa's bottom-left screen coordinates to the top-left ones Core Graphics and the rest of Glide use.
    nonisolated static func globalRect(_ r: NSRect, screenFrame: NSRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screenFrame.minX + r.minX, y: primaryHeight - (screenFrame.minY + r.maxY), width: r.width, height: r.height)
    }

    /// `rect` of the display is captured, with Glide's own windows and the never-touch apps left out.
    private static func capture(display id: CGDirectDisplayID, rect: CGRect) async throws -> CGImage {
        try await within(5, "Glide could not take the picture of that area. Try again.") {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw GlideError("That display is no longer connected.") }
            let own = content.applications.filter { $0.processID == getpid() }
            let untouchable = content.applications.filter { NeverTouch.blocks(bundle: $0.bundleIdentifier) }
            guard leavesOut(NeverTouch.shown(), excluded: Set(untouchable.map(\.processID))) else {
                throw GlideError("An app you told Glide never to touch is on screen and could not be left out, so no picture was taken.")
            }
            let filter = SCContentFilter(display: display, excludingApplications: own + untouchable, exceptingWindows: [])
            let bounds = CGDisplayBounds(id)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: rect.minX - bounds.minX, y: rect.minY - bounds.minY, width: rect.width, height: rect.height)
            let scale = Double(filter.pointPixelScale)
            config.width = max(1, Int(rect.width * scale))
            config.height = max(1, Int(rect.height * scale))
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            // A never-touch app that opened while the picture was being taken was not on the list to leave out.
            guard leavesOut(NeverTouch.shown(), excluded: Set(untouchable.map(\.processID))) else {
                throw GlideError("An app you told Glide never to touch is on screen and could not be left out, so no picture was taken.")
            }
            return image
        }
    }
}

/// The words in a window, read through Accessibility: also those scrolled out of sight, which a picture cannot show.
enum WindowText {
    static let maxNodes = 2_000
    static let maxCharacters = 20_000
    static let time: TimeInterval = 1.5
    private static let timeout: Float = 0.25

    struct Item<Node> {
        var role: String
        var subrole: String
        /// Asked for only when they are needed: each is a question to the other app.
        var value: () -> String?
        var children: () -> [Node]
    }

    /// The text areas and labels under `root` in reading order, up to the limits. Nothing in a password field is read,
    /// and neither is an element that does not say what it is (`read` gives nil).
    static func collect<Node>(from root: Node, maxNodes: Int = maxNodes, maxCharacters: Int = maxCharacters,
                              inTime: () -> Bool, read: (Node) -> Item<Node>?) -> String {
        var waiting = [root], seen = 0, text = ""
        while let node = waiting.popLast(), seen < maxNodes, text.count < maxCharacters, inTime() {
            seen += 1
            guard let item = read(node), ![item.role, item.subrole].contains(kAXSecureTextFieldSubrole as String) else { continue }
            if [kAXTextAreaRole, kAXStaticTextRole].contains(item.role),
               let said = item.value()?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty {
                text += (text.isEmpty ? "" : "\n") + said.prefix(maxCharacters)
                continue
            }
            waiting += item.children().prefix(maxNodes).reversed()
        }
        return String(text.prefix(maxCharacters))
    }

    /// Nil when the app does not say, or when it is not clear which of its windows is meant. Not for the main thread.
    static func read(_ pick: AreaPicker.WindowPick) -> String? {
        guard pick.pid != getpid(), !NeverTouch.blocks(pid: pick.pid), let app = AXAccess.application(pick.pid, timeout: timeout) else { return nil }
        let until = ProcessInfo.processInfo.systemUptime + time
        let windows = attribute(app, kAXWindowsAttribute).1 as? [AXUIElement] ?? []
        let same = windows.prefix(50).filter { frame(of: $0).map { near($0, pick.bounds) } ?? false }
        let titled = same.filter { attribute($0, kAXTitleAttribute).1 as? String == pick.title }
        guard let window = titled.first ?? (same.count == 1 ? same.first : nil) else { return nil }
        let text = collect(from: window, inTime: { ProcessInfo.processInfo.systemUptime < until }) { node -> Item<AXUIElement>? in
            guard let role = attribute(node, kAXRoleAttribute).1 as? String else { return nil }
            let (result, subrole) = attribute(node, kAXSubroleAttribute)
            guard [.success, .noValue, .attributeUnsupported].contains(result) else { return nil }
            return Item(role: role, subrole: subrole as? String ?? "", value: { attribute(node, kAXValueAttribute).1 as? String },
                        children: { attribute(node, kAXChildrenAttribute).1 as? [AXUIElement] ?? [] })
        }
        return text.isEmpty ? nil : text
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        // The timeout belongs to each element object, not to its app.
        AXUIElementSetMessagingTimeout(element, timeout)
        var out: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &out)
        return (result, out)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute).1, CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute).1, CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(p, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(s, to: AXValue.self), .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

/// The result of `work`, or `message` as an error once `seconds` pass; work that never answers is left behind.
func within<T>(_ seconds: Double, _ message: String, _ work: @escaping () async throws -> T) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { c in
        let task = Task {
            do {
                let value = try await work()
                if once.claim() { c.resume(returning: value) }
            } catch {
                if once.claim() { c.resume(throwing: error) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            guard once.claim() else { return }
            task.cancel()
            c.resume(throwing: GlideError(message))
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

private final class AreaPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AreaView: NSView {
    /// The user is content with the box: Return, or a double-click inside it.
    var onPick: (NSRect) -> Void = { _ in }
    var onCancel: () -> Void = {}
    /// A box was made or changed and now waits for Return.
    var onSettled: () -> Void = {}
    /// A settled box was given up for a new try.
    var onCleared: () -> Void = {}
    var windowAt: (NSPoint) -> NSRect? = { _ in nil }
    var box: NSRect?
    /// The box is drawn and stays, to be adjusted or sent.
    var settled = false
    /// Where a window was clicked, until the box that made is changed.
    private(set) var clicked: NSPoint?
    private var drag: Drag?
    /// The window under the pointer, shown clear so a click has an answer before it is made.
    private var hovered: NSRect?
    private var pointer: NSPoint?

    static let smallest: CGFloat = 8

    private enum Drag {
        case new(from: NSPoint)
        /// `grip`: from the box's origin to where it was taken hold of.
        case move(grip: NSSize)
        case resize(Handle, from: NSRect)
        case press(BarButton)
    }

    enum BarButton { case cancel, add }

    /// The bar that goes with a settled box: its size, then Cancel and Add to chat. Every part has a set width, so
    /// the bar does not change shape while the box does.
    struct Bar {
        static let size = NSSize(width: 288, height: 36)
        let frame: NSRect

        private func part(_ x: CGFloat, _ width: CGFloat) -> NSRect {
            NSRect(x: frame.minX + x, y: frame.minY + 6, width: width, height: frame.height - 12)
        }
        var label: NSRect { part(6, 92) }
        var cancel: NSRect { part(104, 68) }
        var add: NSRect { part(178, 104) }

        func button(at p: NSPoint) -> BarButton? { cancel.contains(p) ? .cancel : add.contains(p) ? .add : nil }
    }

    /// Where the bar goes: under the box's right corner, above the box when there is no room under it, and inside it
    /// when the box is as tall as the screen.
    static func barOrigin(box: NSRect, bar: NSSize = Bar.size, in bounds: NSRect) -> NSPoint {
        let gap: CGFloat = 10
        let x = min(max(box.maxX - bar.width, bounds.minX + gap), bounds.maxX - bar.width - gap)
        let below = box.minY - bar.height - gap, above = box.maxY + gap
        if below >= bounds.minY + gap { return NSPoint(x: x, y: below) }
        return NSPoint(x: x, y: above + bar.height <= bounds.maxY - gap ? above : box.minY + gap)
    }

    private var bar: Bar? {
        guard settled, let box else { return nil }
        return Bar(frame: NSRect(origin: Self.barOrigin(box: box, in: bounds), size: Bar.size))
    }

    /// One of the eight places a box is resized from. -1 is the low edge on that axis, 1 the high one, 0 neither.
    struct Handle: Equatable {
        let x: Int
        let y: Int

        static let all = [-1, 0, 1].flatMap { x in [-1, 0, 1].map { Handle(x: x, y: $0) } }.filter { $0 != Handle(x: 0, y: 0) }

        func point(on box: NSRect) -> NSPoint {
            NSPoint(x: x < 0 ? box.minX : x > 0 ? box.maxX : box.midX, y: y < 0 ? box.minY : y > 0 ? box.maxY : box.midY)
        }

        var cursor: NSCursor { x == 0 ? .resizeUpDown : y == 0 ? .resizeLeftRight : .crosshair }
    }

    static func handle(at p: NSPoint, on box: NSRect) -> Handle? {
        // A small box keeps a middle to move it by.
        let reach = min(8, min(box.width, box.height) / 4)
        return Handle.all.first { abs($0.point(on: box).x - p.x) <= reach && abs($0.point(on: box).y - p.y) <= reach }
    }

    /// `box` with the edges `handle` holds moved to `p`. Pulled past the far edge, the box turns over instead of going negative.
    static func resized(_ box: NSRect, by handle: Handle, to p: NSPoint, in bounds: NSRect) -> NSRect {
        let x0 = handle.x < 0 ? p.x : box.minX, x1 = handle.x > 0 ? p.x : box.maxX
        let y0 = handle.y < 0 ? p.y : box.minY, y1 = handle.y > 0 ? p.y : box.maxY
        return NSRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)).intersection(bounds)
    }

    /// `box` with its origin at `origin`, pushed back so all of it stays inside `bounds`.
    static func moved(_ box: NSRect, to origin: NSPoint, in bounds: NSRect) -> NSRect {
        NSRect(x: max(bounds.minX, min(origin.x, bounds.maxX - box.width)), y: max(bounds.minY, min(origin.y, bounds.maxY - box.height)),
               width: box.width, height: box.height)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    private func cursor(at p: NSPoint) -> NSCursor {
        guard settled, let box else { return .crosshair }
        if bar?.frame.contains(p) == true { return .arrow }
        return Self.handle(at: p, on: box)?.cursor ?? (box.contains(p) ? .openHand : .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Cursor rects only apply in a key window, and the layer can open while another app keeps the keyboard.
        cursor(at: p).set()
        pointer = p
        hovered = settled ? nil : windowAt(p)?.intersection(bounds)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        hovered = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel()
        case 36, 76: pick()
        default: super.keyDown(with: event)
        }
    }

    private func pick() {
        guard settled, let box else { return }
        onPick(box)
    }

    override func rightMouseDown(with event: NSEvent) { onCancel() }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pointer = nil
        guard settled, let box else { return drag = .new(from: p) }
        if let bar, bar.frame.contains(p) {
            drag = bar.button(at: p).map(Drag.press)
        } else if let handle = Self.handle(at: p, on: box) {
            drag = .resize(handle, from: box)
        } else if box.contains(p) {
            if event.clickCount == 2 { return pick() }
            drag = .move(grip: NSSize(width: p.x - box.minX, height: p.y - box.minY))
        } else {
            settled = false
            clicked = nil
            self.box = nil
            drag = .new(from: p)
            needsDisplay = true
            onCleared()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .new(let start):
            NSCursor.crosshair.set()
            box = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(bounds)
        case .move(let grip):
            guard let box else { return }
            clicked = nil
            self.box = Self.moved(box, to: NSPoint(x: p.x - grip.width, y: p.y - grip.height), in: bounds)
        case .resize(let handle, let from):
            let next = Self.resized(from, by: handle, to: p, in: bounds)
            guard next.width >= Self.smallest, next.height >= Self.smallest else { return }
            clicked = nil
            box = next
        case .press:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; needsDisplay = true }
        if case .press(let button) = drag {
            // Letting go somewhere else takes the press back, as on any button.
            guard bar?.button(at: convert(event.locationInWindow, from: nil)) == button else { return }
            return button == .add ? pick() : onCancel()
        }
        guard case .new(let start) = drag else {
            if drag != nil { onSettled() }
            return
        }
        if let box, box.width >= Self.smallest, box.height >= Self.smallest {
            settled = true
            return onSettled()
        }
        // A long thin drag is a slip, not a click. A click on no window is most likely a slip too.
        let wasClick = max(box?.width ?? 0, box?.height ?? 0) < Self.smallest
        box = wasClick ? windowAt(start)?.intersection(bounds) : nil
        settled = box != nil
        clicked = settled ? start : nil
        if settled { onSettled() }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The dim goes around the box, never over it, so the marked area shows as it is.
        let dim = NSBezierPath(rect: bounds)
        let clear = box ?? hovered
        if let clear { dim.append(NSBezierPath(rect: clear)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.38).setFill()
        dim.fill()
        if box == nil, let pointer { drawCrosshair(at: pointer) }
        if let clear {
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: clear.insetBy(dx: -1, dy: -1))
            outline.lineWidth = 2
            outline.stroke()
        }
        if let box {
            if settled { drawHandles(on: box) }
            if let bar { draw(bar, for: box) } else { drawSize(of: box) }
        }
        drawHint()
    }

    private func draw(_ bar: Bar, for box: NSRect) {
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: bar.frame, xRadius: 10, yRadius: 10).fill()
        let digits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), words = NSFont.systemFont(ofSize: 12, weight: .semibold)
        draw(Self.sizeText(of: box), font: digits, color: NSColor.white.withAlphaComponent(0.75), in: bar.label)
        let over = drag == nil ? pointer.flatMap(bar.button(at:)) : nil
        if over == .cancel {
            NSColor.white.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: bar.cancel, xRadius: 6, yRadius: 6).fill()
        }
        draw("Cancel", font: words, color: .white, in: bar.cancel)
        // Solid white, so the button that sends stands apart from the dark bar and from any screen behind it.
        NSColor.white.withAlphaComponent(over == .add ? 0.86 : 1).setFill()
        NSBezierPath(roundedRect: bar.add, xRadius: 6, yRadius: 6).fill()
        draw("Add to chat", font: words, color: .black, in: bar.add)
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, in rect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    private static func sizeText(of box: NSRect) -> String { "\(Int(box.width)) × \(Int(box.height))" }

    /// Lines to the screen's edges, to line a box up with what is far from the pointer.
    private func drawCrosshair(at p: NSPoint) {
        NSColor.white.withAlphaComponent(0.55).setFill()
        NSRect(x: bounds.minX, y: p.y.rounded(), width: bounds.width, height: 1).fill()
        NSRect(x: p.x.rounded(), y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    private func drawHandles(on box: NSRect) {
        for handle in Handle.all {
            let p = handle.point(on: box.insetBy(dx: -1, dy: -1))
            let dot = NSBezierPath(ovalIn: NSRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            NSColor.white.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.5).setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }

    /// Where the size label goes: under the box's right corner, or inside the box when it reaches the screen's bottom.
    static func sizeLabelOrigin(box: NSRect, label: NSSize, in bounds: NSRect) -> NSPoint {
        let gap: CGFloat = 8
        let x = min(max(box.maxX - label.width, bounds.minX + gap), bounds.maxX - label.width - gap)
        let below = box.minY - label.height - gap
        return NSPoint(x: x, y: below >= bounds.minY + gap ? below : box.minY + gap)
    }

    private func drawSize(of box: NSRect) {
        let text = Self.sizeText(of: box)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let label = NSSize(width: size.width + 16, height: size.height + 8)
        drawPill(text, font: font, in: NSRect(origin: Self.sizeLabelOrigin(box: box, label: label, in: bounds), size: label))
    }

    private func drawHint() {
        let text = box == nil ? "Drag over what you mean, or click a window. Esc cancels." : "Adjust the box, then press Return to add it to the chat. Esc cancels."
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let pill = NSRect(x: bounds.midX - size.width / 2 - 16, y: bounds.maxY - 90, width: size.width + 32, height: size.height + 16)
        // The bar has the buttons; the hint gives way to it.
        if bar?.frame.intersects(pill) == true { return }
        drawPill(text, font: font, in: pill)
    }

    /// White on near-black, so it reads over light and dark screens alike.
    private func drawPill(_ text: String, font: NSFont, in pill: NSRect) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        draw(text, font: font, color: .white, in: pill)
    }
}

/// Double-tapping the Right Command key marks an area, for people who find three keys at once hard to hold.
@MainActor
final class AreaKey {
    /// Right Command as the voice typing key has a double-tap of its own.
    static var available: Bool { Prefs.dictationKey != .rightCommand }
    static var isOn: Bool { available && Prefs.areaDoubleTap }

    var doubleTapped: () -> Void = {}
    private var taps = DoubleTap()
    private var monitors: [Any] = []
    private var watchesApps = false

    nonisolated init() {}

    /// Called again once Accessibility is granted: monitors made before that see nothing in other apps.
    func start() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        taps = DoubleTap()
        if !watchesApps {
            watchesApps = true
            // ⌘Tab does not reach a key monitor, but the app it brings forward says the key was part of a combination.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.taps.otherInput() }
            }
        }
        let flags: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
        }
        let other: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.taps.otherInput() }
        }
        let others: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Global monitors see other apps' events, local ones see Glide's own windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 },
            NSEvent.addGlobalMonitorForEvents(matching: others, handler: other),
            NSEvent.addLocalMonitorForEvents(matching: others) { other($0); return $0 },
        ].compactMap { $0 }
    }

    private func flagsChanged(_ event: NSEvent) {
        let key = DictationKey.rightCommand
        // Keys Glide presses during a task are not the user's taps.
        let own = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
        guard Self.isOn, !own, event.keyCode == key.keyCode else { return taps.otherInput() }
        let down = event.modifierFlags.rawValue & key.mask != 0
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        let leftCommand = event.modifierFlags.rawValue & 0x08 != 0
        let alone = held == (down ? .command : []) && !leftCommand && NSEvent.pressedMouseButtons == 0
        if taps.key(down: down, alone: alone, at: event.timestamp) { doubleTapped() }
    }
}
