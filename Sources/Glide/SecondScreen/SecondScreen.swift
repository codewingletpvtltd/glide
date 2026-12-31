import AppKit
import VirtualDisplay

/// The hidden display Glide works on while the user keeps their own.
///
/// A process of its own holds it: macOS keeps a virtual display that was moved until the process that made it ends,
/// however it is let go of. That process ends when its input closes, so the display also goes when Glide quits or crashes.
final class SecondScreen: @unchecked Sendable {
    static let size = CGSize(width: 1440, height: 900)
    static var isAvailable: Bool { GlideVirtualDisplay.isAvailable }

    let id: CGDirectDisplayID
    private let holder: Process
    private let input: Pipe
    var bounds: CGRect { CGDisplayBounds(id) }

    /// Blocks for a moment while macOS adds the display, so never call it on the main thread.
    init() throws {
        let holder = Process(), input = Pipe(), output = Pipe()
        guard let program = Bundle.main.executableURL else { throw GlideError("Glide's second screen could not start.") }
        holder.executableURL = program
        holder.arguments = [Self.holderArgument]
        holder.standardInput = input
        holder.standardOutput = output
        holder.standardError = FileHandle.nullDevice
        do { try holder.run() } catch { throw GlideError("Glide's second screen could not start: \(error.localizedDescription)") }
        let answer = Self.line(from: output.fileHandleForReading, within: 8)
        guard let id = answer.flatMap(UInt32.init), Self.wait(3, until: { Self.isThere(id) }) else {
            try? input.fileHandleForWriting.close()
            holder.terminate()
            throw GlideError("Glide's second screen could not start: \(answer ?? "macOS did not answer in time").")
        }
        self.id = id
        self.holder = holder
        self.input = input
    }

    deinit { letGo() }

    private func letGo() {
        // Closed twice, a file handle raises an exception that Swift cannot catch.
        guard holder.isRunning else { return }
        holder.terminate()
    }

    /// True once macOS has taken the display away. Blocks for a moment, so never call it on the main thread.
    @discardableResult
    func remove() -> Bool {
        letGo()
        return Self.wait(4) {
            let all = Self.active()
            return !all.isEmpty && !all.contains(id)
        }
    }

    /// `CGDisplayIsActive` answers -1, not 0, for a display that has gone.
    static func isThere(_ id: CGDirectDisplayID) -> Bool { active().contains(id) }

    /// A hidden display of Glide's, also one that another copy of Glide holds, told by the numbers in `VirtualDisplay.m`.
    static func isHidden(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) == 0x474C && CGDisplayModelNumber(id) == 0x4944 }

    /// The first line, or nil when none comes in time.
    private static func line(from handle: FileHandle, within seconds: Double) -> String? {
        let end = Date().addingTimeInterval(seconds)
        var read = Data()
        while !read.contains(0x0A) {
            var ready = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let left = end.timeIntervalSinceNow
            guard left > 0, poll(&ready, 1, Int32(left * 1000)) > 0 else { return nil }
            let more = handle.availableData
            guard !more.isEmpty, read.count < 4096 else { return nil }
            read += more
        }
        return String(decoding: read.prefix { $0 != 0x0A }, as: UTF8.self)
    }

    // MARK: The process that holds it

    static let holderArgument = "--second-screen-holder"

    /// Prints the display's number, or why there is none, and stays until its input closes.
    static func hold() -> Never {
        func end(_ answer: String) -> Never {
            print(answer.replacingOccurrences(of: "\n", with: " "))
            fflush(stdout)
            exit(1)
        }
        let others = active()
        var reason: NSString?
        guard let display = GlideVirtualDisplay(named: "Glide", width: UInt32(size.width), height: UInt32(size.height), reason: &reason) else {
            end(reason as String? ?? "macOS gave no reason")
        }
        let id = display.displayID
        guard wait(3, until: { isThere(id) && !CGDisplayBounds(id).isEmpty }) else { end("it did not come up") }
        if let why = place(id, beside: others.map(CGDisplayBounds)) { end(why) }
        print(id)
        fflush(stdout)
        // Nothing is ever sent: the input is readable once Glide has closed its end, also by crashing.
        var closed = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        var alone = 0
        while poll(&closed, 1, 2000) == 0 {
            // With the lid closed or the last cable pulled, this one would be the main display and keep the Mac awake.
            let real = online().filter { !isHidden($0) }
            alone = real.isEmpty ? alone + 1 : 0
            if alone == 2 { break }
            // The user rearranged their displays, and the pointer could now slide onto this one.
            let beside = active().filter { !isHidden($0) }.map(CGDisplayBounds)
            if !beside.isEmpty, !touchesOnlyAtCorners(CGDisplayBounds(id), beside) { _ = place(id, beside: beside) }
        }
        withExtendedLifetime(display) {}
        exit(0)
    }

    private static func place(_ id: CGDirectDisplayID, beside displays: [CGRect]) -> String? {
        guard let origin = origin(for: size, beside: displays) else { return "there is no free place beside your displays" }
        let refused = "macOS would not arrange it"
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return refused }
        guard CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y)) == .success else {
            CGCancelDisplayConfiguration(config)
            return refused
        }
        // For this process only: the user's own arrangement is never saved over.
        guard CGCompleteDisplayConfiguration(config, .forAppOnly) == .success, wait(2, until: { CGDisplayBounds(id).origin == origin }) else { return refused }
        return nil
    }

    /// Where a display of `size` touches the others at one corner only, so that the pointer does not slide onto it.
    static func origin(for size: CGSize, beside displays: [CGRect]) -> CGPoint? {
        for d in displays {
            for origin in [CGPoint(x: d.maxX, y: d.maxY), CGPoint(x: d.minX - size.width, y: d.maxY),
                           CGPoint(x: d.maxX, y: d.minY - size.height), CGPoint(x: d.minX - size.width, y: d.minY - size.height)]
            where touchesOnlyAtCorners(CGRect(origin: origin, size: size), displays) { return origin }
        }
        return nil
    }

    static func touchesOnlyAtCorners(_ rect: CGRect, _ displays: [CGRect]) -> Bool {
        // One point wider on each side, a shared corner overlaps by one point each way and a shared edge by more.
        displays.allSatisfy { d in
            let shared = rect.insetBy(dx: -1, dy: -1).intersection(d)
            return shared.isNull || shared.width <= 1 && shared.height <= 1
        }
    }

    /// Empty also when macOS does not say.
    static func active() -> [CGDirectDisplayID] { list(CGGetActiveDisplayList) }

    /// Also those that are asleep.
    private static func online() -> [CGDirectDisplayID] { list(CGGetOnlineDisplayList) }

    private static func list(_ get: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError) -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard get(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func wait(_ seconds: Double, until ready: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if ready() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return ready()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }

    /// The displays the user can see. The hidden one is never offered, counted or drawn on.
    static var usersOwn: [NSScreen] { screens.filter { $0.displayID.map(SecondScreen.isHidden) != true } }
}
