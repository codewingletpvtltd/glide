import Foundation

/// How much macOS lets Glide control. From macOS 27.3 a person can allow it for a few apps only, and clicks and
/// typing then fail while `AXIsProcessTrusted()` still says yes.
enum ControlGrant: Equatable {
    case off, someApps, full

    /// `allApps` is nil on a macOS that has no such question, where trusted means everything.
    init(trusted: Bool, allApps: Bool?) {
        self = !trusted ? .off : allApps == false ? .someApps : .full
    }
}

/// The page under Privacy & Security where Glide is allowed to click and type. macOS 27 renamed it, and 27.3 split it
/// in two and replaced the switch with steps.
enum ControlPage: CaseIterable {
    case accessibility, deviceControl, protectionOverride

    static let current = ControlPage(ProcessInfo.processInfo.operatingSystemVersion)

    init(_ macOS: OperatingSystemVersion) {
        switch (macOS.majorVersion, macOS.minorVersion) {
        case (..<27, _): self = .accessibility
        case (27, ..<3): self = .deviceControl
        default: self = .protectionOverride
        }
    }

    /// The page's name in System Settings.
    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .deviceControl: return "Device Control and Data Access"
        case .protectionOverride: return "System & App Protection Override"
        }
    }

    private var place: String { "System Settings > Privacy & Security > \(title)" }
    static let choice = "Override System Protections (not Choose Apps)"

    /// Where to turn it on, in full.
    var turnOn: String {
        self == .protectionOverride ? "In \(place), click +, choose Glide, then \(Self.choice)." : "Turn on Glide in \(place)."
    }

    /// For an entry that is there but does not do enough.
    var addAgain: String {
        self == .protectionOverride ? "In \(place), remove Glide with the minus button, add it again with +, then choose \(Self.choice)."
            : "In \(place), remove Glide with the minus button, add it again, then reopen Glide."
    }

    /// The line in a permission row, kept to two lines in the setup guide. Nil: the usual words for a switch are right.
    func help(_ grant: ControlGrant, asked: Bool, isAdmin: Bool) -> String? {
        guard self == .protectionOverride, grant != .full, asked || grant == .someApps else { return nil }
        if !isAdmin { return "Ask an administrator of this Mac to add Glide and choose \(Self.choice)." }
        return grant == .someApps ? "Only on for some apps. Remove Glide with −, add it again, then choose \(Self.choice)."
            : "Click + in System Settings, choose Glide, then \(Self.choice)."
    }

    /// Why a step could not be done, for the AI. `Dictation.reason` turns it into words for the user.
    func refusal(_ action: String, _ grant: ControlGrant = AXAccess.controlGrant()) -> String {
        "Glide can't \(action) because \(title) is \(grant == .someApps ? "not on for all apps" : "off"). The user can turn it on in Glide's Settings > Permissions."
    }
}
