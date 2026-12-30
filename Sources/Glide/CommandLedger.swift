import Foundation

/// The commands Glide has running, one small file each, so the next launch can end what a crash or a force quit left
/// behind without its time limit, output limit and Stop button.
struct CommandLedger: Sendable {
    struct Entry: Codable, Equatable {
        /// The id of its process group too.
        let pid: Int32
        /// Nil when it had ended before this could be read.
        let started: Int64?
        let owner: Int32
        let ownerStarted: Int64?
        let log: String
        let deletesLog: Bool
        let outputCap: UInt64
        /// The command itself ended, and what it left in the background may go on, also without Glide.
        var stays = false

        init(pid: Int32, log: URL, deletesLog: Bool, outputCap: UInt64, owner: Int32 = getpid()) {
            self.pid = pid
            started = CommandLedger.startTime(of: pid)
            self.owner = owner
            ownerStarted = CommandLedger.startTime(of: owner)
            self.log = log.path
            self.deletesLog = deletesLog
            self.outputCap = outputCap
        }
    }

    var folder: URL = Journal.home.appendingPathComponent("commands")

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    func write(_ entry: Entry, as id: UUID) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file(id), options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(id).path)
    }

    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }

    /// Ends the commands of a Glide that is gone. Off the main thread, as each may take two seconds to end.
    func cleanUp() async {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let id = UUID(uuidString: (name as NSString).deletingPathExtension) else { continue }
            guard let data = try? Data(contentsOf: file(id)), let entry = try? JSONDecoder().decode(Entry.self, from: data) else {
                remove(id)
                continue
            }
            // Another copy of Glide may be running, and this one may have started a command already.
            if let owner = entry.ownerStarted, Self.startTime(of: entry.owner) == owner { continue }
            if entry.stays {
                Task.detached(priority: .utility) { await watch(entry, as: id) }
            } else {
                if Self.isRunning(entry) { await Self.end(entry) }
                forget(entry, as: id)
            }
        }
    }

    /// Holds what a command left in the background to the output limit, until it ends.
    func watch(_ entry: Entry, as id: UUID) async {
        while Self.isRunning(entry) {
            var info = stat()
            if stat(entry.log, &info) == 0, UInt64(max(info.st_size, 0)) > entry.outputCap {
                await Self.end(entry)
                break
            }
            try? await Task.sleep(for: .seconds(1))
        }
        forget(entry, as: id)
    }

    private func forget(_ entry: Entry, as id: UUID) {
        if entry.deletesLog, URL(fileURLWithPath: entry.log).lastPathComponent.hasPrefix(TaskRunner.capturePrefix) {
            try? FileManager.default.removeItem(atPath: entry.log)
        }
        remove(id)
    }

    /// A process id is used again after a while, so it counts only with the same start time. Once the command itself has
    /// ended, what is left of its group counts only while it writes to the command's own log. A server that writes
    /// elsewhere is then left alone, as nothing proves whose it is.
    static func isRunning(_ entry: Entry) -> Bool {
        if let now = startTime(of: entry.pid) { return now == entry.started }
        return groupWrites(entry.pid, to: entry.log)
    }

    private static func end(_ entry: Entry) async {
        killpg(entry.pid, SIGTERM)
        for _ in 0..<20 where killpg(entry.pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        let now = startTime(of: entry.pid)
        if now == nil || now == entry.started { killpg(entry.pid, SIGKILL) }
    }

    /// In microseconds; nil when there is no such process.
    static func startTime(of pid: Int32) -> Int64? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid], info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
    }

    private static func groupWrites(_ group: Int32, to log: String) -> Bool {
        var file = stat()
        guard stat(log, &file) == 0 else { return false }
        var pids = [Int32](repeating: 0, count: 1_024)
        let found = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(max(0, Int(found))).contains { holds($0, file) }
    }

    private static func holds(_ pid: Int32, _ file: stat) -> Bool {
        var open = [proc_fdinfo](repeating: proc_fdinfo(), count: 1_024)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &open, Int32(open.count * MemoryLayout<proc_fdinfo>.stride))
        return open.prefix(max(0, Int(bytes)) / MemoryLayout<proc_fdinfo>.stride).contains { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
            var info = vnode_fdinfo()
            let size = Int32(MemoryLayout<vnode_fdinfo>.stride)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEINFO, &info, size) == size else { return false }
            return info.pvi.vi_stat.vst_ino == file.st_ino && info.pvi.vi_stat.vst_dev == UInt32(bitPattern: file.st_dev)
        }
    }
}
