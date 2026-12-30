import Foundation

/// Takes out the keys and passwords that older versions left in the saved activity. The current chat is not here: it is
/// saved again, without them, when Glide starts.
enum SecretsCleanup {
    private static let key = "secretsCleaned"
    /// Raise it when `Redact` learns to find more, and what is saved is gone through once again.
    private static let rules = 1
    /// Files, steps and sessions are looked up by these, so they stay as they are.
    private static let kept: Set<String> = ["attachments", "files", "pictures", "skipped", "doing", "id", "session"]

    /// Holds a folder per clean, named by its time, with every file as it was before. "Delete activity" removes it.
    static let backups = "cleanup-backup"
    private static let backupDays = 7.0

    /// Tried again at the next start when something was in use.
    static func runOnce(in home: URL = Journal.home, defaults: UserDefaults = .standard, at date: Date = Date()) {
        removeOldBackups(in: home, at: date)
        guard defaults.integer(forKey: key) < rules, run(in: home, at: date) else { return }
        defaults.set(rules, forKey: key)
    }

    /// The copies still hold the keys and passwords, so they are not kept for long.
    private static func removeOldBackups(in home: URL, at date: Date) {
        let folder = home.appendingPathComponent(backups)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let made = Double(name), date.timeIntervalSince1970 - made / 1000 >= backupDays * 86400 else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// A chat the user deleted, or opened again as the current one, has no copy left either.
    static func removeBackups(ofChat name: String, in home: URL) {
        let folder = home.appendingPathComponent(backups)
        for made in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(made)/chats/\(name)"))
        }
    }

    static func run(in home: URL, at date: Date = Date()) -> Bool {
        let backup = home.appendingPathComponent("\(backups)/\(Int64(date.timeIntervalSince1970 * 1000))")
        var ok = true
        // The self-review counts the lines, so none is added or removed.
        let reviewed = Journal.withReviewLock(in: home) {
            for name in ["journal.jsonl", "outside.log", "playbook.md"] {
                ok = rewrite(home.appendingPathComponent(name), copy: backup.appendingPathComponent(name)) { text in
                    text.components(separatedBy: "\n").map { json($0) ?? Redact.clean($0) }.joined(separator: "\n")
                } && ok
            }
        }
        let chats = home.appendingPathComponent("chats")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: chats.path)) ?? [] where name.hasSuffix(".json") {
            // One that cannot be read may be from a newer Glide.
            ok = rewriteChat(chats.appendingPathComponent(name), copy: backup.appendingPathComponent("chats/\(name)")) { json($0) ?? $0 } && ok
        }
        for damaged in DamagedFile.copies(of: home.appendingPathComponent("chat.json")) {
            ok = rewriteChat(damaged, copy: backup.appendingPathComponent(damaged.lastPathComponent)) { json($0) ?? Redact.clean($0) } && ok
        }
        return reviewed && ok
    }

    /// One chat at a time, so that quitting never waits for all of them. A chat deleted meanwhile must not come back:
    /// single ones are deleted on the chat's own queue, all of them under the file lock.
    private static func rewriteChat(_ url: URL, copy: URL, _ clean: (String) -> String) -> Bool {
        ChatLog.disk.sync { Journal.withFileLock { rewrite(url, copy: copy, clean) } }
    }

    /// False when the file could not be copied or written, or grew meanwhile, and then it is left as it was.
    private static func rewrite(_ url: URL, copy: URL, _ clean: (String) -> String) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        guard let before = try? Data(contentsOf: url) else { return false }
        guard let text = String(data: before, encoding: .utf8) else { return true }
        let cleaned = clean(text)
        guard cleaned != text else { return true }
        guard (try? Data(contentsOf: url)) == before, keep(before, at: copy),
              (try? Data(cleaned.utf8).write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }

    private static func keep(_ data: Data, at copy: URL) -> Bool {
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
        else { return false }
        return fm.createFile(atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Nil when it is no JSON, and the same text when nothing in it is secret.
    private static func json(_ text: String) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return nil }
        let cleaned = clean(value)
        guard !(cleaned as AnyObject).isEqual(value) else { return text }
        guard let data = try? JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func clean(_ value: Any) -> Any {
        switch value {
        case let text as String: Redact.clean(text)
        case let list as [Any]: list.map(clean)
        case let object as [String: Any]:
            Dictionary(uniqueKeysWithValues: object.map { ($0, kept.contains($0) ? $1 : clean($1)) })
        default: value
        }
    }
}
