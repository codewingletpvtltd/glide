import AppKit

/// What an `open` on the second screen is for, worked out before anything starts.
enum OpenRequest: Equatable {
    case app(URL)
    case page(URL, app: URL)
    case file(URL, app: URL)

    var app: URL {
        switch self {
        case let .app(app), let .page(_, app), let .file(_, app): app
        }
    }

    static let chrome = "com.google.Chrome"

    /// Reads folders, so never on the main thread.
    init(_ target: String, app: String?) throws {
        let path = try MacDesktop.checkedPath(of: target, app: app)
        let named = try app.flatMap { $0.isEmpty ? nil : try Self.application(named: $0) }
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            let file = URL(fileURLWithPath: path)
            if file.pathExtension.lowercased() == "app" { self = .app(file) } else {
                guard let app = named ?? NSWorkspace.shared.urlForApplication(toOpen: file) else { throw GlideError("no app on this Mac opens \(target)") }
                self = .file(file, app: app)
            }
        } else if target.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil {
            guard let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased()) else {
                throw GlideError("only web addresses, files and apps can be opened on Glide's own screen, not \(target.prefix(80))")
            }
            guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chrome) else {
                throw GlideError("web pages open in Google Chrome on Glide's own screen, and it is not installed. Tell the user.")
            }
            if let named, Bundle(url: named)?.bundleIdentifier != Self.chrome { throw GlideError("web pages open only in Google Chrome on Glide's own screen") }
            self = .page(url, app: chrome)
        } else {
            self = .app(try Self.application(named: target))
        }
    }

    private static func application(named name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("/"), name.lowercased().hasSuffix(".app"), FileManager.default.fileExists(atPath: name) { return URL(fileURLWithPath: name) }
        let id = name.lowercased() == "finder" ? "com.apple.finder" : InstalledApps.bundleID(of: InstalledApps.fileName(of: name))
        if let id, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        // "Chrome" for Google Chrome, as long as only one app can be meant.
        let close = InstalledApps.names.filter { $0.localizedCaseInsensitiveContains(name) }
        if !name.isEmpty, close.count == 1, let id = InstalledApps.bundleID(of: close[0]), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        throw GlideError("there is no app called \(name.prefix(80)) on this Mac")
    }

    /// The Chrome profile the user was in last, as Chrome names its folder.
    static func lastProfile(in state: Data?) -> String? {
        guard let state, let all = try? JSONSerialization.jsonObject(with: state) as? [String: Any],
              let name = (all["profile"] as? [String: Any])?["last_used"] as? String, !name.isEmpty else { return nil }
        return name
    }

    static var lastProfile: String? {
        lastProfile(in: try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")))
    }

    /// A second start of Chrome hands these to the one that is running, and ends.
    static func chromeArguments(profile: String?, page: URL?) -> [String] {
        (profile.map { ["--profile-directory=\($0)"] } ?? []) + ["--new-window"] + (page.map { [$0.absoluteString] } ?? [])
    }
}
