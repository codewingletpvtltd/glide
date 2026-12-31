import AppKit
import ApplicationServices

/// Clicks and keys for one app, without the user's pointer, keyboard or front app taking part. Nothing here asks the
/// safety gate or looks at the Never touch list: whoever calls it must have done both.
///
/// Call it off the main thread: asking an app which of its windows has the keyboard can take over half a second.
///
/// The event fields and the records that make an app count itself active follow Cua Driver and yabai (both MIT, see
/// THIRD_PARTY_NOTICES.md). The functions are private, so each is looked up at run time and may be missing.
enum AppInput {
    enum Route: String {
        /// `CGEvent.postToPid`, which Apple documents.
        case open = "public"
        /// The window server's own version, which more apps accept.
        case server = "private"
    }

    private typealias PostToPid = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Void
    private typealias SetWindowPoint = @convention(c) (UnsafeMutableRawPointer, CGPoint) -> Void
    private typealias SetField = @convention(c) (UnsafeMutableRawPointer, UInt32, Int64) -> Void
    private typealias Connection = @convention(c) () -> UInt32
    private typealias WindowOwner = @convention(c) (UInt32, UInt32, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias ConnectionProcess = @convention(c) (UInt32, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias PostRecord = @convention(c) (UnsafePointer<UInt64>, UnsafePointer<UInt8>) -> Int32

    private static let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func find<T>(_ name: String, as type: T.Type) -> T? {
        guard let framework, let address = dlsym(framework, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: type)
    }

    private static let postToPid = find("SLEventPostToPid", as: PostToPid.self)
    private static let setWindowPoint = find("CGEventSetWindowLocation", as: SetWindowPoint.self)
    private static let setField = find("SLEventSetIntegerValueField", as: SetField.self)
    private static let connection = find("SLSMainConnectionID", as: Connection.self)
    private static let windowOwner = find("SLSGetWindowOwner", as: WindowOwner.self)
    private static let connectionProcess = find("SLSGetConnectionPSN", as: ConnectionProcess.self)
    private static let postRecord = find("SLPSPostEventRecordTo", as: PostRecord.self)

    /// The private functions that this macOS does not have.
    static var missing: [String] {
        [("SLEventPostToPid", postToPid == nil), ("CGEventSetWindowLocation", setWindowPoint == nil), ("SLEventSetIntegerValueField", setField == nil),
         ("SLSMainConnectionID", connection == nil), ("SLSGetWindowOwner", windowOwner == nil), ("SLSGetConnectionPSN", connectionProcess == nil),
         ("SLPSPostEventRecordTo", postRecord == nil)].filter(\.1).map(\.0)
    }

    /// Why nothing, or not everything, was sent. Every sender returns it, so that nobody takes a refusal for a step done.
    enum Refusal: String {
        case unsupported = "this macOS lacks what is needed to aim at one window"
        case otherWindow = "another window of that app has its keyboard"
        case inFront = "the user is in that app"
        case stopped = "it was stopped"
    }

    private static func post(_ event: CGEvent, to pid: pid_t, _ route: Route) {
        if route == .server, let postToPid {
            postToPid(pid, Unmanaged.passUnretained(event).toOpaque())
        } else {
            event.postToPid(pid)
        }
    }

    // MARK: Pointer

    /// A window that events are meant for. `frame` in global points, top-left origin.
    struct Window {
        let pid: pid_t
        let id: CGWindowID
        let frame: CGRect
    }

    /// Without the window's number the window server looks for a window at the point itself, and skips those that are not key.
    private static func stamp(_ event: CGEvent, for window: Window, at point: CGPoint, count: Int64, gesture: Int64) {
        // `click` has made sure of both.
        guard let setField, let setWindowPoint else { return }
        let raw = Unmanaged.passUnretained(event).toOpaque()
        setWindowPoint(raw, point)
        for field: UInt32 in [51, 91, 92] { setField(raw, field, Int64(window.id)) }
        setField(raw, 1, count)
        setField(raw, 3, 0)
        setField(raw, 7, 3)
        setField(raw, 58, gesture)
        // Chromium looks here for the process an event is meant for.
        setField(raw, 40, Int64(window.pid))
    }

    /// `primed`: Chromium takes a click for the user's only after one it saw before, which is sent outside every window.
    @discardableResult
    static func click(_ window: Window, at point: CGPoint, primed: Bool, _ route: Route) async -> Refusal? {
        guard setField != nil, setWindowPoint != nil, route == .open || postToPid != nil else { return .unsupported }
        if Task.isCancelled { return .stopped }
        // There it would give Glide's window the keyboard of the one the user types in. A press through Accessibility does not.
        if isInFront(window.pid) { return .inFront }
        let source = CGEventSource(stateID: .privateState)
        let gesture = Int64.random(in: 1...Int64(Int32.max))
        func send(_ type: CGEventType, _ at: CGPoint, local: CGPoint, count: Int64, phase: Int64) {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left) else { return }
            e.flags = []
            if primed { setField?(Unmanaged.passUnretained(e).toOpaque(), 0, phase) }
            stamp(e, for: window, at: local, count: count, gesture: gesture)
            post(e, to: window.pid, route)
        }
        let local = CGPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
        send(.mouseMoved, point, local: local, count: 0, phase: 2)
        try? await Task.sleep(nanoseconds: 15_000_000)
        if primed {
            let outside = CGPoint(x: -1, y: -1), far = CGPoint(x: -10_000, y: -10_000)
            send(.leftMouseDown, outside, local: far, count: 1, phase: 1)
            send(.leftMouseUp, outside, local: far, count: 1, phase: 2)
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // A stop ends the waits above at once, so without this the click would come all the sooner.
        if Task.isCancelled { return .stopped }
        // The user may have come to this app in the meantime.
        if isInFront(window.pid) { return .inFront }
        send(.leftMouseDown, point, local: local, count: 1, phase: 3)
        try? await Task.sleep(nanoseconds: 30_000_000)
        send(.leftMouseUp, point, local: local, count: 1, phase: 3)
        return nil
    }

    /// `dy` in points; above 0 scrolls down.
    @discardableResult
    static func scroll(_ window: Window, at point: CGPoint, dy: Int32, _ route: Route) -> Refusal? {
        guard let setField, let setWindowPoint, route == .open || postToPid != nil, let e = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .privateState), units: .pixel, wheelCount: 1, wheel1: -dy, wheel2: 0, wheel3: 0) else { return .unsupported }
        e.location = point
        let raw = Unmanaged.passUnretained(e).toOpaque()
        setWindowPoint(raw, CGPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY))
        for field: UInt32 in [51, 91, 92] { setField(raw, field, Int64(window.id)) }
        post(e, to: window.pid, route)
        return nil
    }

    // MARK: Keys

    private typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let windowNumber = find("_AXUIElementGetWindow", as: WindowNumber.self)

    static func number(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return windowNumber?(window, &id) == .success && id != 0 ? id : nil
    }

    /// Keys go to an app and not to a window: the app gives them to whichever of its windows has its keyboard, which can
    /// be one of the user's. So this is asked before every key. False when the app does not say.
    static func getsKeys(_ window: Window) -> Bool {
        var value: CFTypeRef?
        guard let app = AXAccess.application(window.pid, timeout: 0.6),
              AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        return number(of: value as! AXUIElement) == window.id
    }

    private static func mayType(in window: Window, _ route: Route) -> Refusal? {
        if Task.isCancelled { return .stopped }
        guard route == .open || postToPid != nil else { return .unsupported }
        return isInFront(window.pid) ? .inFront : getsKeys(window) ? nil : .otherWindow
    }

    @discardableResult
    static func type(_ text: String, in window: Window, _ route: Route) async -> Refusal? {
        let source = CGEventSource(stateID: .privateState)
        for character in text {
            if let why = mayType(in: window, route) { return why }
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return .unsupported }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(e, to: window.pid, route)
            }
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        return nil
    }

    @discardableResult
    static func press(_ key: CGKeyCode, flags: CGEventFlags = [], in window: Window, _ route: Route) -> Refusal? {
        if let why = mayType(in: window, route) { return why }
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return .unsupported }
            e.flags = flags
            post(e, to: window.pid, route)
        }
        return nil
    }

    // MARK: Counting itself active

    static func isInFront(_ pid: pid_t) -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    /// Makes the app take `window` for its key window and itself for active. The app in front, the order of the windows
    /// and where the user's keys go stay as they are, which only holds while the user is in another app: in the same
    /// one it would take the keyboard from the user's window, so there it refuses.
    @discardableResult
    static func activate(_ window: Window, _ on: Bool) -> Refusal? {
        guard let connection, let windowOwner, let connectionProcess, let postRecord else { return .unsupported }
        guard !isInFront(window.pid) else { return .inFront }
        var owner: UInt32 = 0, process: UInt64 = 0
        guard windowOwner(connection(), window.id, &owner) == 0, connectionProcess(owner, &process) == 0, process != 0 else { return .unsupported }
        return records(for: window.id, active: on).allSatisfy { postRecord(&process, $0) == 0 } ? nil : .unsupported
    }

    /// AppKit's own events: the app became active or inactive, then a press and release that make the window key.
    static func records(for window: CGWindowID, active: Bool) -> [[UInt8]] {
        func record(kind: UInt8, _ change: (inout [UInt8]) -> Void) -> [UInt8] {
            var record = [UInt8](repeating: 0, count: 0xF8)
            record[0x04] = 0xF8
            record[0x08] = kind
            withUnsafeBytes(of: window.littleEndian) { record.replaceSubrange(0x3C..<0x40, with: $0) }
            change(&record)
            return record
        }
        let state = record(kind: 0x0D) { $0[0x8A] = active ? 1 : 2 }
        guard active else { return [state] }
        return [state] + [UInt8(1), 2].map { kind in
            record(kind: kind) {
                $0[0x3A] = 0x10
                $0.replaceSubrange(0x20..<0x30, with: repeatElement(0xFF, count: 0x10))
            }
        }
    }
}
