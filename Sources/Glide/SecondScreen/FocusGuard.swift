import CoreGraphics
import Foundation

/// An app Glide has a window of may bring itself forward while the user works in another. The user gets their app back,
/// and an app that keeps doing it is not used on the hidden screen any more in that task.
struct FocusGuard {
    static let limit = 2
    private var times: [pid_t: Int] = [:]

    /// Whether the user's app is to be given back. `inHiddenWindow`: the keyboard went to a window the user cannot see;
    /// in one of their own they may well have wanted it, by a link in another app for example. After two times it stays,
    /// and only its keys are kept out of the hidden window: nobody may be locked out of an app.
    mutating func cameForward(_ app: pid_t, inHiddenWindow: Bool, byHand: Bool) -> Bool {
        guard inHiddenWindow, !byHand, !needsUsersScreen(app) else { return false }
        times[app, default: 0] += 1
        return true
    }

    func needsUsersScreen(_ app: pid_t) -> Bool { times[app, default: 0] >= Self.limit }

    /// Where a pointer that got onto the hidden screen goes: the nearest place on a display the user can see. Nil when it
    /// is not on the hidden one.
    static func wayBack(for pointer: CGPoint, hidden: CGRect, displays: [CGRect]) -> CGPoint? {
        guard hidden.contains(pointer) else { return nil }
        let places = displays.map { d in
            CGPoint(x: min(max(pointer.x, d.minX + 2), d.maxX - 3), y: min(max(pointer.y, d.minY + 2), d.maxY - 3))
        }
        return places.min { hypot($0.x - pointer.x, $0.y - pointer.y) < hypot($1.x - pointer.x, $1.y - pointer.y) }
    }
}
