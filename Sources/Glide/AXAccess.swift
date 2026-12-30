import AppKit
import ApplicationServices

/// The only place an Accessibility root is created (a test enforces it). macOS answers a query about this
/// process on the calling thread, and building SwiftUI's accessibility tree off the main thread deadlocks
/// with it, so Glide itself is reachable from the main thread only.
enum AXAccess {
    /// A timeout set on the system-wide element is the default for every element in the process, so it is set once
    /// and never changed per call.
    private static let limitWaits: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.6)
    }()

    static func controlGrant() -> ControlGrant {
        ControlGrant(trusted: AXIsProcessTrusted(), allApps: trustedForAllApps())
    }

    static var hasControl: Bool { controlGrant() == .full }

    private static let targetOption = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApplications = constant("kAXTrustedCheckTargetAllApplications")

    /// Nil before macOS 27.3. `CGPreflightPostEventAccess()` is no substitute: it can keep its first answer until Glide restarts.
    private static func trustedForAllApps() -> Bool? {
        guard let targetOption, let allApplications else { return nil }
        // macOS 26 crashes when the prompt option is left out.
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([prompt: false, targetOption: allApplications] as [String: Any] as CFDictionary)
    }

    /// A string constant looked up by name, as the SDK Glide is built with may be older than the macOS it runs on.
    static func constant(_ name: String) -> String? {
        // RTLD_DEFAULT, a macro Swift can't import. The address is that of the variable, not of the string.
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return address.assumingMemoryBound(to: CFString?.self).pointee as String?
    }

    static func application(_ pid: pid_t, timeout: Float) -> AXUIElement? {
        guard pid != getpid() || Thread.isMainThread else { return nil }
        _ = limitWaits
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    /// The element at a global point, never one of Glide's own. `timeout` covers later reads of the element.
    static func element(at point: CGPoint, timeout: Float) -> AXUIElement? {
        _ = limitWaits
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let root: AXUIElement
        if covers(point, anyWindowOf: getpid(), in: windows) {
            guard let pid = SilentPress.owner(of: point), let app = application(pid, timeout: timeout) else { return nil }
            root = app
        } else {
            // A Glide card can come up at the point after the list was read, so the app itself is asked wherever the list
            // alone says which one it is.
            if !Thread.isMainThread, let pid = plainOwner(at: point, in: windows), let app = application(pid, timeout: timeout) {
                let (hit, result) = element(at: point, in: app, timeout: timeout)
                // An app too busy to answer would only be waited for twice.
                if hit != nil || result == .cannotComplete { return hit }
            }
            root = AXUIElementCreateSystemWide()
        }
        return element(at: point, in: root, timeout: timeout).hit
    }

    private static func element(at point: CGPoint, in root: AXUIElement, timeout: Float) -> (hit: AXUIElement?, result: AXError) {
        var found: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found)
        guard result == .success, let found else { return (nil, result) }
        AXUIElementSetMessagingTimeout(found, timeout)
        return (found, result)
    }

    /// Room for the menu bar at the top of a display and for the Dock at its other edges. The window list has the Dock
    /// all over the display, so it cannot tell whether the Dock is what is under a point there.
    private static let menuBarRoom: CGFloat = 40, dockRoom: CGFloat = 160

    /// The app whose ordinary window is on top at `point`; nil near a display's edges, and where a menu, a panel or
    /// Glide itself is on top.
    static func plainOwner(at point: CGPoint, in windows: [[String: Any]], display: CGRect? = nil) -> pid_t? {
        guard let display = display ?? bounds(ofDisplayAt: point),
              point.y >= display.minY + menuBarRoom, point.y <= display.maxY - dockRoom,
              point.x >= display.minX + dockRoom, point.x <= display.maxX - dockRoom,
              let pid = topOwner(at: point, in: windows),
              let top = windows.first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == pid && covers(point, anyWindowOf: pid, in: [$0]) }),
              top[kCGWindowLayer as String] as? Int ?? 0 == 0
        else { return nil }
        return pid
    }

    private static func bounds(ofDisplayAt point: CGPoint) -> CGRect? {
        var id: CGDirectDisplayID = 0, count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
        return CGDisplayBounds(id)
    }

    /// The element with keyboard focus in an app, by default the one in front. Asked of that app and never of the whole
    /// system: Glide's input panel can have the keyboard while another app is in front, and the answer would then be
    /// Glide's own element. Off the main thread Glide itself gives nil.
    static func focusedElement(of pid: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier, timeout: Float) -> AXUIElement? {
        guard let pid, let app = application(pid, timeout: timeout) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    /// The app the keyboard types into. A launcher's panel can have it while another app stays in front.
    /// Nil when macOS does not say, and off the main thread while Glide is the app in front.
    static func focusedAppPID() -> pid_t? {
        guard Thread.isMainThread || NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() else { return nil }
        _ = limitWaits
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(value as! AXUIElement, &pid) == .success ? pid : nil
    }

    static func covers(_ point: CGPoint, anyWindowOf pid: pid_t, in windows: [[String: Any]]) -> Bool {
        windows.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict)
            else { return false }
            return bounds.contains(point)
        }
    }

    /// The process owning the topmost visible window at `point` (global points, top-left origin),
    /// skipping Glide's own windows and pass-through overlays such as the Dock and Window Server.
    static func topOwner(at point: CGPoint) -> pid_t? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return topOwner(at: point, in: windows)
    }

    static func topOwner(at point: CGPoint, in windows: [[String: Any]]) -> pid_t? {
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  !PassThroughWindow.isOne(owner: pid, name: info[kCGWindowOwnerName as String] as? String ?? "")
            else { continue }
            return pid
        }
        return nil
    }
}
