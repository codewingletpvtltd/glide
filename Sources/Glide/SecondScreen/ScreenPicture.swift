import CoreImage
import ScreenCaptureKit

/// Single pictures of the hidden screen. No stream runs between them, so nothing is recorded or kept while Glide thinks.
final class ScreenPicture {
    private let lock = NSLock()
    /// Which display to take, without Glide's windows and the Never touch apps that were on screen when it was made.
    private var filter: (display: CGDirectDisplayID, leavesOut: Set<pid_t>, value: SCContentFilter)?
    private var changes = 0

    /// Goes up whenever the pictures start to come from another source.
    var generation: Int { lock.withLock { changes } }

    func take(of display: CGDirectDisplayID, size: CGSize) async throws -> CGImage {
        try await within(6, "Taking a picture of Glide's own screen took too long. Try again.") {
            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: self.source(display), configuration: config)
        }
    }

    private func source(_ display: CGDirectDisplayID) async throws -> SCContentFilter {
        guard CGPreflightScreenCaptureAccess() else {
            throw GlideError("Glide can't see the screen because Screen Recording is off. The user can turn it on in Glide's Settings > Permissions.")
        }
        let refused = GlideError("An app the user told Glide never to touch is on screen and could not be left out of the picture, so no picture was taken. Try again in a moment.")
        guard let shown = NeverTouch.shown() else { throw refused }
        if let filter = lock.withLock({ filter }), filter.display == display, shown.isSubset(of: filter.leavesOut) { return filter.value }
        // macOS lists a display that was just added a little later. `take` ends this wait.
        while true {
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let found = content.displays.first(where: { $0.displayID == display }) else {
                try await Task.sleep(nanoseconds: 150_000_000)
                continue
            }
            let untouchable = content.applications.filter { NeverTouch.blocks(bundle: $0.bundleIdentifier) }
            let pids = Set(untouchable.map(\.processID))
            guard shown.isSubset(of: pids) else { throw refused }
            let own = content.applications.filter { $0.processID == getpid() }
            let value = SCContentFilter(display: found, excludingApplications: own + untouchable, exceptingWindows: [])
            lock.withLock {
                filter = (display, pids, value)
                changes += 1
            }
            return value
        }
    }

    func forget() { lock.withLock { filter = nil } }

    /// Grey cells of a small picture, to see whether anything moved.
    static func cells(_ image: CGImage) -> [UInt8] {
        let width = 144, height = 90
        var out = [UInt8](repeating: 0, count: width * height)
        out.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return out
    }

    /// A blinking caret changes a cell or two.
    static func isSame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.count == b.count && zip(a, b).lazy.filter { abs(Int($0) - Int($1)) > 6 }.prefix(4).count < 4
    }
}
