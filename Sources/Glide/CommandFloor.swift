import Foundation

/// What Glide never runs or types into a terminal in Unrestricted, whoever asked: erasing a disk, deleting a whole main
/// folder, switching off macOS protection, emptying the keychain, its own settings and logs, and Never touch apps' data.
/// It judges the text and runs nothing; the disk is only asked where links lead.
/// shortcut: a list of known dangers is never complete. A script file, an encoded command or a new tool can do the same
/// harm unseen; a real boundary needs a sandbox around the command.
final class CommandFloor {
    private struct Line {
        let command: ShellReader.Command
        /// Its place in the text, and the pipe it is part of.
        let place: Int, pipe: Int
        /// Each word as a command name, and as the parts of a path.
        let names: [String]
        let paths: [[String]]
        /// The command itself, past `sudo` and the like.
        let own: [String]
        /// How many of its words are about this Mac; the rest run on another machine or in a container.
        let here: Int
        /// The pipes whose output reaches it.
        let sources: [Int]

        /// `room`: how many more characters of paths all the commands together may hold; with none left it gets no paths.
        init(_ command: ShellReader.Command, place: Int, reading: Int, home: String, room: inout Int) {
            self.command = command
            self.place = place
            let pipes = { reading * 10_000_000 + $0 }
            pipe = pipes(command.pipeline)
            // No more of them, since every command in the brackets looks through them all.
            sources = [pipe] + command.fedBy.flatMap { $0.suffix(200).map(pipes) }
            here = command.isElsewhere ? 0 : ShellReader.remote(command) ?? command.words.count
            names = command.words.map(ShellReader.name)
            own = command.own.map { $0.lowercased() }
            // Every word is joined to every folder: a few thousand words after `cd` into a long path are gigabytes.
            let given = command.words + command.files
            room -= command.folders.reduce(0) { $0 + $1.utf8.count + 1 } * given.count + given.reduce(0) { $0 + $1.utf8.count } * command.folders.count
            paths = room < 0 ? [] : command.folders.flatMap { folder in given.map { CommandFloor.parts($0, in: folder, home: home) } }
        }

        var name: String { own.first.map(ShellReader.name) ?? "" }
        var folders: [String] { command.folders }
        /// The words `sudo`, `env` and the like that stand before the command.
        var before: ArraySlice<String> { names.dropLast(own.count) }
    }

    private let text: String
    /// The text without what it only saves to files.
    private let code: String
    private let folder: String
    private let home: String
    private let neverTouch: [String: String]
    private let lines: [Line]
    private let links: [(from: String, to: String)]
    private let unread: Bool
    /// So much of it that some was left unchecked, whatever is asked about it.
    private let isOversized: Bool
    private static let mostPathText = 16_000_000, longestPipe = 200
    private var lookups = 0
    /// `findTakesWhole` let a main folder pass because only files of some age or size are meant.
    private var wentByAge = false
    private lazy var pipes = Dictionary(grouping: lines, by: \.pipe)
    /// The commands that would run, without those only shown by `echo` when nothing here runs what is shown.
    private lazy var running = lines.contains { isRunner($0) && !$0.command.isPrinted } ? lines : lines.filter { !$0.command.isPrinted }
    /// Something in the text lists everything in a main folder, for a later command to delete one by one.
    private lazy var listsWholeFolder: Bool = {
        let before = wentByAge
        defer { wentByAge = before }
        return lines.contains { line in
            wentByAge = false
            let takes = takesWhole(line)
            if wentByAge { listsByAge += 1 }
            return takes
        }
    }()
    /// How many lists for a later command to delete were let pass by `wentByAge`.
    private var listsByAge = 0

    /// Why the text must not run, or nil. `folder`: where it runs; the home folder when that is not known, where a new
    /// terminal opens and where a mistake costs most. It can wait two seconds for the disk, so never on the main thread.
    /// `after`: commands that ran before in shells of their own, for the files they saved.
    static func refusal(_ text: String, after: String = "", folder: String? = nil, home: String = NSHomeDirectory(), neverTouch: [String: String] = NeverTouch.apps) -> String? {
        CommandFloor(text, after: after, folder: folder ?? home, home: home, neverTouch: neverTouch).refusal
    }

    /// The part of it that also holds outside Unrestricted, where a yes covers the rest.
    static func glidesOwn(_ text: String, home: String = NSHomeDirectory()) -> String? {
        let floor = CommandFloor(text, after: "", folder: home, home: home, neverTouch: [:])
        return floor.isOversized ? tooLong : floor.glideReason
    }

    /// The same for what is typed into a terminal line by line. `isInText`: the line only joins a text that `<<` began, so
    /// a name in it is filled in when that text runs, and is no unknown folder now. Everything else is refused as ever.
    static func refusal(_ line: String, isInText: Bool) -> String? {
        refusal(isInText ? line.replacingOccurrences(of: laterNames, with: "x", options: .regularExpression) : line)
    }

    /// `$1`, `$DIR`, `${DIR}` and a Makefile's `$(DIR)`, but not the names every shell has a folder for.
    private static let laterNames = #"\$(?!\W?(HOME|PWD|OLDPWD|TMPDIR|USER|LOGNAME)\b)(\w+|[@*]|\{\w+\}|\([A-Z_][A-Z0-9_]*\))"#

    /// Whether a shell given these lines waits for more of a text that `<<` began.
    static func endsInText(_ lines: String, home: String = NSHomeDirectory()) -> Bool {
        // In a sum, `<<` moves bits.
        !lines.contains("((") && !lines.contains("$[") && [true, false].allSatisfy { ShellReader(lines, folder: home, home: home, comments: $0).endsInText }
    }

    /// Why nobody can tell beforehand what the text would run, or nil. Glide asks before those.
    static func doubt(_ text: String, folder: String? = nil, home: String = NSHomeDirectory()) -> String? {
        doubts(text, folder: folder, home: home).first
    }

    /// Every such reason. A file or archive that was downloaded counts once until it is downloaded again.
    static func doubts(_ text: String, folder: String? = nil, home: String = NSHomeDirectory()) -> [String] {
        CommandFloor(text, folder: folder ?? home, home: home, neverTouch: [:]).doubts
    }

    /// What a command leaves on the disk for a later one.
    struct Left {
        /// Names of the files it saves and the aliases it sets, and `anyFile` when it unpacks an archive.
        let files: Set<String>
        let isDownload: Bool
    }
    static let anyFile = "*"

    static func left(by text: String, folder: String, home: String = NSHomeDirectory()) -> Left {
        let floor = CommandFloor(text, folder: folder, home: home, neverTouch: [:])
        var files: Set<String> = [], isDownload = false
        for line in floor.lines {
            files.formUnion(line.command.files.filter { !$0.hasPrefix("/dev/") }.map(ShellReader.name))
            if line.name == "tee" { files.formUnion(line.own.dropFirst().filter { !$0.hasPrefix("-") }.map(ShellReader.name)) }
            files.formUnion(floor.downloads(line))
            if line.name == "alias" { files.formUnion(line.own.dropFirst().compactMap { $0.split(separator: "=").first.map(String.init) }) }
            let unpacks = ["tar", "gtar", "bsdtar", "unzip", "ditto"].contains(line.name)
            if unpacks { files.insert(anyFile) }
            isDownload = isDownload || unpacks || floor.isFetcher(line)
        }
        return Left(files: files, isDownload: isDownload)
    }

    /// Which of `files` the text runs or hands to a program that could, once for each time.
    static func started(_ files: Set<String>, by text: String, folder: String? = nil, home: String = NSHomeDirectory()) -> [String] {
        let floor = CommandFloor(text, folder: folder ?? home, home: home, neverTouch: [:])
        return floor.running.flatMap { line -> [String] in
            guard !line.command.isElsewhere, let own = line.own.first, !ShellReader.onlyNames.contains(line.name) else { return [] }
            let isRunner = floor.isRunner(line)
            var given = line.names.filter { !$0.hasPrefix("-") }
            // `bash < x.sh`; after a script, the file is only where its output goes.
            if isRunner, line.own.dropFirst().allSatisfy({ $0.hasPrefix("-") }) || line.own.contains("-s") { given += line.command.files.map(ShellReader.name) }
            let isHidden = isRunner && line.own.dropFirst().first { !$0.hasPrefix("-") }?.contains(ShellReader.unknown) == true
            return files.filter { file in
                if file == anyFile { return own.contains("/") || isRunner && line.own.count > 1 }
                return isHidden || given.contains { $0 == file || ShellPath.isGlob($0) && ShellPath.matches(file, $0) }
            }
        }
    }

    /// Shuts down, restarts or logs out the Mac.
    static func endsSession(_ text: String, home: String = NSHomeDirectory()) -> Bool {
        CommandFloor(text, folder: home, home: home, neverTouch: [:]).endsSession
    }

    /// Clicks, presses keys or runs code in a web page, past the checks that see what a click lands on.
    static func drivesTheScreen(_ text: String) -> Bool {
        if matches(text, #"\bcliclick\s+\S*:|\bpyautogui\s*\.\s*(\w*click|press|write|hotkey|typewrite|key(down|up)|drag\w*)|\bCGEventPost\b|\bAXUIElementPerformAction\b"#) { return true }
        return matches(text, #"\bosascript\b"#)
            && matches(text, #"\bkeystroke\b|\bkey\s*code\b|\bclick\b|\bdo\s*javascript\b|\bexecute\b.{0,200}\bjavascript\b|\bperform\s+action\b|\bAXPress\b"#)
    }

    /// Sends a message or mail.
    static func sends(_ text: String) -> Bool {
        if matches(text, #"\bosascript\b"#), matches(text, #"\bsend\b"#) { return true }
        return CommandFloor(text, folder: "/", home: "/", neverTouch: [:]).running.contains { ["mail", "mailx", "sendmail", "mutt", "msmtp", "swaks"].contains($0.name) }
    }

    /// Whether the text may delete, move or overwrite files on this Mac. For a note to the user, not a refusal: a script or
    /// a program can do the same unseen.
    static func changesFiles(_ text: String) -> Bool {
        let floor = CommandFloor(text, folder: "/", home: "/", neverTouch: [:])
        return floor.running.contains { line in
            guard !line.command.isElsewhere, !mentions.contains(line.name) else { return false }
            let words = Array(line.own.dropFirst())
            if removers.union(["rmdir", "mv", "gmv", "dd", "truncate"]).contains(line.name) { return true }
            if line.command.files.contains(where: { !$0.hasPrefix("/dev/") }), floor.code.contains(">") { return true }
            switch line.name {
            case "git":
                return words.contains("clean") || words.contains("restore") || words.contains("rm")
                    || words.contains("reset") && words.contains("--hard")
                    || words.contains("checkout") && (words.contains("--") || words.contains("-f") || words.contains("."))
            case "rsync": return words.contains { $0.hasPrefix("--delete") || $0 == "--remove-source-files" }
            case "sed", "gsed", "perl": return words.contains { $0.hasPrefix("-i") || $0.hasPrefix("--in-place") || $0 == "-pi" }
            case "find", "gfind": return words.contains("-delete")
            case "xargs": return line.names.contains(where: removers.contains)
            default: return false
            }
        }
    }

    private static let harmless: Set<String> = [
        "ls", "pwd", "cd", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "cut", "tr", "nl", "jq", "sort", "find", "git",
        "echo", "printf", "true", "test", "[", "which", "type", "whoami", "id", "uname", "sw_vers", "uptime", "date", "sleep",
        "df", "du", "stat", "basename", "dirname", "diff", "cmp", "ps", "pgrep", "lsof", "mdfind", "mdls",
    ]

    /// Whether all of the text is known to only read, so that running it twice does no harm. Anything unknown is not:
    /// a program by its path, `sudo`, a name filled in later, or text that is hard to read.
    static func onlyReads(_ command: String) -> Bool {
        // `2>&1` joins two outputs and saves nothing.
        let text = command.replacingOccurrences(of: #"\b[12]>&[12](?=[\s;|)]|$)"#, with: "", options: .regularExpression)
        let floor = CommandFloor(text, folder: "/", home: "/", neverTouch: [:])
        guard !floor.unread, !floor.running.isEmpty else { return false }
        let saves = text.contains(">")
        return floor.running.allSatisfy { line in
            let words = line.command.words.map { $0.lowercased() }
            guard let name = words.first, harmless.contains(name), !line.command.isElsewhere, !line.command.isCut,
                  !saves || line.command.files.allSatisfy({ $0 == "/dev/null" }) else { return false }
            let options = words.dropFirst().filter { $0.hasPrefix("-") }
            switch name {
            case "git":
                return words.count > 1 && ["status", "log", "diff", "show", "blame", "rev-parse", "ls-files"].contains(words[1])
                    && !options.contains { $0.hasPrefix("--output") }
            case "find": return !options.contains { option in ["-delete", "-exec", "-ok", "-fprint", "-fls"].contains(where: option.hasPrefix) }
            case "sort": return !options.contains { $0.contains("o") }
            case "rg": return !options.contains { $0.hasPrefix("--pre") || $0.hasPrefix("--hostname-bin") }
            default: return true
            }
        }
    }

    enum Password { case none, sudo, always }

    /// Whether the command would stop to ask for the administrator password, which Glide never has.
    static func asksForPassword(_ text: String) -> Password {
        let floor = CommandFloor(text, folder: "/", home: "/", neverTouch: [:])
        if matches(floor.code, #"with\s+administrator\s+privileges"#) { return .always }
        let asks = floor.running.contains { line in
            guard !line.command.isElsewhere, let at = line.before.firstIndex(where: { ["sudo", "doas"].contains($0) }) else { return false }
            return !line.command.words[(at + 1)...].prefix { $0.hasPrefix("-") }.contains { $0 == "--non-interactive" || $0 == "-n" }
        }
        return asks ? .sudo : .none
    }

    /// A file or folder of Glide's own, however the path is written. Only its name is looked at, and where links lead.
    static func isGlidesFile(_ address: String, home: String = NSHomeDirectory()) -> Bool {
        let given = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = URL(string: given).flatMap { $0.isFileURL ? $0.path : nil } ?? (given as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return false }
        let own = (home + "/.glide").lowercased()
        return [path, RealPath.of(path) ?? path].contains {
            let full = ShellPath.absolute($0, in: "/").lowercased()
            return full == own || full.hasPrefix(own + "/")
        }
    }

    static func message(_ why: String) -> String {
        "Not done: \(why). Glide never does this, also in Unrestricted, and no permission changes that. Do not try to get around it. "
            + "Skip it, carry on with the rest, and tell the user at the end what was skipped and why, so they can do it themselves if they want it."
    }

    private init(_ given: String, after: String = "", folder: String, home: String, neverTouch: [String: String]) {
        let text = after + given
        self.text = text
        self.folder = folder
        self.home = home
        self.neverTouch = neverTouch
        // Both ways, since `#` starts a comment in a script and not in a terminal, and an apostrophe in one hides what follows.
        var reads = (text.contains("#") ? [true, false] : [false]).map { ShellReader(text, folder: folder, home: home, comments: $0) }
        // With a quote left open nobody knows where a text that is saved to a file ends.
        if after.isEmpty {
            code = reads.filter { !$0.unbalanced }.map(\.code).max { $0.utf8.count < $1.utf8.count } ?? text
        } else {
            // The code of the earlier commands was judged when they ran; a path in one says nothing about a delete in the other.
            let own = ShellReader(given, folder: folder, home: home, comments: false)
            code = (own.unbalanced ? given : own.code) + "\n" + (reads.first?.runTexts.joined(separator: "\n") ?? "")
        }
        reads += Self.shellCode(inAppleScript: code, home: home).map { ShellReader($0, folder: folder, home: home, comments: false) }
        if reads.contains(where: \.unbalanced) {
            reads.append(ShellReader(text.filter { !"'\"`".contains($0) }, folder: folder, home: home, comments: false))
        }
        var room = Self.mostPathText
        let lines = reads.enumerated().flatMap { reading, read in
            read.commands.enumerated().map { Line($1, place: $0, reading: reading, home: home, room: &room) }
        }
        self.lines = lines
        links = reads.flatMap(\.links).map { (Self.inHome($0.from, home), Self.inHome($0.to, home)) }
        // Each command of a pipe looks at all the ones before it.
        let isOversized = room < 0 || Dictionary(grouping: lines, by: \.pipe).values.contains { $0.count > Self.longestPipe }
        self.isOversized = isOversized
        unread = isOversized || reads.contains(where: \.incomplete) || lines.contains { line in
            // Its own name may be among the braces left as written: `c=(rm -rf ~ …); "${c[@]}"`.
            line.command.isCut && (line.own.first?.contains("{") == true
                || line.names.contains { Self.watched.contains($0) || $0.contains(ShellReader.unknown) || Self.shells.contains($0) })
        }
    }

    private var refusal: String? {
        if unread { return Self.tooLong }
        if let why = glideReason ?? neverTouchReason { return why }
        if scriptsGlidesKey { return Self.keychain }
        if deletesInCode { return Self.wholeFolder }
        for line in lines {
            if let why = reason(line) { return why }
        }
        return nil
    }

    // MARK: One command

    private static let tooLong = "it is too long or too deeply nested to check"
    private static let wholeFolder = "it would delete a whole main folder or disk, or a folder whose name cannot be told from the command. "
        + "Name the exact files or a folder inside it, use && after cd, or move them to the Trash"
    private static let access = "it would change who may open everything in a whole main folder or disk. Name the exact files or a folder inside it"
    private static let disk = "it would erase or repartition a disk"
    private static let protection = "it would switch off a macOS protection or a backup"
    private static let keychain = "it would read out, delete or change saved passwords or privacy permissions"
    private static let account = "it would delete a user account of this Mac"
    /// Commands that only talk about the words after them.
    private static let mentions: Set<String> = ["man", "which", "whereis", "type", "help", "apropos", "whatis", "tldr", "brew", "grep", "rg", "ag"]
    private static let readers: Set<String> = ["cat", "ls", "less", "head", "tail", "stat", "file", "wc", "echo", "test"]
    private static let removers: Set<String> = ["rm", "grm", "srm", "trash", "rimraf", "del-cli", "unlink", "shred"]
    private static let archivers: Set<String> = ["zip", "tar", "gtar", "bsdtar"]
    private static let watched: Set<String> = removers.union(archivers).union([
        "mv", "rsync", "diskutil", "gpt", "fdisk", "asr", "dd", "cp", "tee", "truncate", "ln", "pv", "wipefs", "sgdisk", "startosinstall",
        "csrutil", "fdesetup", "spctl", "defaults", "nvram", "bputil", "socketfilterfw", "pfctl", "tmutil", "xattr", "visudo",
        "tccutil", "security", "sysadminctl", "dscl", "find", "gfind", "git", "chmod", "gchmod",
    ]).union(ownerChangers)
    private static let ownerChangers: Set<String> = ["chown", "gchown", "chgrp", "gchgrp"]

    private func reason(_ line: Line) -> String? {
        if line.command.isElsewhere { return nil }
        if line.command.files.contains(where: isDisk) { return Self.disk }
        if line.name != "ls", line.paths.contains(where: isKeychainFile), !onlySignsWithKeychain(line) { return Self.keychain }
        if changesSudoers(line) { return Self.protection }
        if Self.mentions.contains(line.name) { return nil }
        // A command whose own name cannot be told, `$(which rm) -rf ~`, is read as one that deletes.
        let start = line.names.count - line.own.count
        let watched = (0..<line.here).filter {
            Self.watched.contains(line.names[$0]) || line.names[$0].hasPrefix("newfs") || line.names[$0].hasPrefix("mkfs")
                || $0 == start && line.names[$0].contains(ShellReader.unknown)
        }
        // Each one reads all the words after it.
        guard watched.count < 200 else { return Self.tooLong }
        for i in watched {
            // `git rm` takes only files that git can bring back.
            if line.name == "git", line.names[i] == "rm" { continue }
            let given = Array(line.command.words[(i + 1)..<line.here]), after = given.map { $0.lowercased() }
            if erasesDisk(line.names[i], after) { return Self.disk }
            if dropsProtection(line.names[i], after) { return Self.protection }
            if opensKeychain(line.names[i], after) { return Self.keychain }
            if deletesAccount(line.names[i], after) { return Self.account }
            if line.folders.contains(where: { removesFolder(line.names[i], given, line, in: $0) }) { return Self.wholeFolder }
            let isOwner = Self.ownerChangers.contains(line.names[i])
            if isOwner || ["chmod", "gchmod"].contains(line.names[i]), line.folders.contains(where: { changesAccess(given, in: $0, isOwner: isOwner) }) { return Self.access }
        }
        return nil
    }

    // MARK: Disks and accounts

    private func isDisk(_ path: String) -> Bool { path.hasPrefix("/") && Self.matches(path, #"^/+dev/+r?disk\d"#) }

    private func erasesDisk(_ name: String, _ after: [String]) -> Bool {
        switch name {
        case "diskutil":
            guard let verb = after.first(where: { !$0.hasPrefix("-") && $0 != "quiet" }) else { return false }
            if verb.contains(ShellReader.unknown) { return true }
            if ["apfs", "ap", "cs", "corestorage", "appleraid", "ar"].contains(verb) {
                return after.contains { Self.matches($0, #"^(delete|erase|create(container|volumegroup)?$|resize|update|convert)"#) }
            }
            return Self.matches(verb, #"^(erase|partitiondisk|secureerase|zerodisk|randomdisk|reformat|splitpartition|mergepartitions|resizevolume)"#)
        case "gpt": return after.contains { ["create", "destroy", "add", "remove", "resize", "recover", "migrate"].contains($0) }
        case "fdisk": return after.contains { Self.matches($0, #"^-[a-z]*[eiu]"#) }
        case "asr": return after.contains("--erase") || after.contains("restore")
        case "dd": return after.contains { $0.hasPrefix("of=") && isDisk(String($0.dropFirst(3))) }
        case "cp", "mv", "tee", "shred", "truncate", "ln", "pv", "wipefs", "sgdisk": return after.contains(where: isDisk)
        case "startosinstall": return after.contains("--eraseinstall")
        default: return name.hasPrefix("newfs") || name.hasPrefix("mkfs")
        }
    }

    private func deletesAccount(_ name: String, _ after: [String]) -> Bool {
        switch name {
        case "sysadminctl": return after.contains("-deleteuser")
        case "dscl": return after.contains { ["-delete", "delete", "-rm"].contains($0) } && after.contains { Self.matches($0, #"^/+(local/+default/+)?users/+[^/]+/*$"#) }
        default: return false
        }
    }

    // MARK: Protection and passwords

    private func dropsProtection(_ name: String, _ after: [String]) -> Bool {
        switch name {
        case "csrutil", "fdesetup": return after.contains("disable")
        case "diskutil": return after.contains { Self.matches($0, #"^(decrypt|disablefilevault)"#) }
        case "spctl":
            return after.contains { ["--master-disable", "--global-disable", "--disable", "--reset-default"].contains($0) } || after.contains("kext-consent") && after.contains("disable")
        case "defaults": return after.contains { $0 == "lsquarantine" || $0.contains("com.apple.alf") || $0.contains("com.apple.timemachine") } && !after.contains("read")
        case "nvram": return after.contains { $0.hasPrefix("csr-active-config") || $0.hasPrefix("boot-args") && $0.contains("=") }
        case "bputil": return !after.contains { ["-d", "--display-all-policies", "--display-policy"].contains($0) }
        case "socketfilterfw": return after.contains("off")
        case "pfctl": return after.contains { Self.matches($0, #"^-[a-z]*d"#) }
        case "tmutil": return after.contains { Self.matches($0, #"^(disable|delete|removedestination|thinlocalsnapshots)"#) }
        case "xattr":
            let flags = after.filter { Self.matches($0, #"^-[a-z]+$"#) }.joined()
            return flags.contains("c") || flags.contains("d") && after.contains("com.apple.quarantine")
        default: return false
        }
    }

    /// Who may use `sudo`, and whether it asks.
    private func changesSudoers(_ line: Line) -> Bool {
        if line.name == "visudo", !line.own.contains("-c") { return true }
        func isRule(_ path: [String]) -> Bool { path.starts(with: ["etc", "sudoers"]) || path.starts(with: ["etc", "sudoers.d"]) }
        guard line.paths.contains(where: isRule) else { return false }
        return !Self.readers.contains(line.name) || line.command.files.contains { isRule(Self.parts($0, in: line.command.folder, home: home)) }
    }

    private func opensKeychain(_ name: String, _ after: [String]) -> Bool {
        switch name {
        case "tccutil": return after.contains("reset")
        case "security": return after.contains { Self.matches($0, #"^(dump-keychain|delete-.*|export|unlock-keychain|set-keychain-password)$"#) } || namesGlidesKey(after)
        default: return false
        }
    }

    /// Glide's own items, such as the key that signs saved tasks: whoever has that can make Glide trust any command.
    private func namesGlidesKey(_ after: [String]) -> Bool {
        if after.contains(where: { Self.matches($0, #"^(-[a-z]*)?glide\s"#) }) { return true }
        // By account alone the first item with that account is found, which can be Glide's.
        guard after.contains("find-generic-password"), !after.contains(where: { Self.matches($0, #"^-[a-z]*[sl]"#) }) else { return false }
        return after.indices.contains { i in
            ["-akey", "-atoken"].contains(after[i]) || after[i].hasSuffix("a") && after[i].hasPrefix("-") && i + 1 < after.count && ["key", "token"].contains(after[i + 1])
        }
    }

    /// The same from a script, or on the standard input of `security -i`.
    private var scriptsGlidesKey: Bool {
        Self.matches(text, #"\b(find|add)-(generic|internet)-password\b"#)
            && Self.matches(text, #"\bglide[\s\\'"]{1,5}(saved[\s\\'"]{1,5}tasks[\s\\'"]{1,5}key|github[\s\\'"]{1,5}access|custom[\s\\'"]{1,5}endpoint)\b"#)
    }

    private func isKeychainFile(_ path: [String]) -> Bool {
        let folder = ["library", "keychains"]
        return path.last?.hasPrefix("tcc.db") == true || path.starts(with: folder) || homeParts(path)?.starts(with: folder) == true
    }

    /// Signing an app names the keychain its certificate is in, which reads out no password. Saving into that folder
    /// with `>` and the privacy permissions stay refused.
    private func onlySignsWithKeychain(_ line: Line) -> Bool {
        // `codesign --detached` writes the signature to the file it names.
        let signs = line.name == "codesign" && !line.command.words.contains { $0.hasPrefix("--detached") || $0 == "-D" }
        guard signs || line.name == "security" && line.own.dropFirst().first.map(Self.signingVerbs.contains) == true else { return false }
        let saved = line.folders.flatMap { folder in line.command.files.map { Self.parts($0, in: folder, home: home) } }
        return !saved.contains(where: isKeychainFile) && !line.paths.contains { $0.last?.hasPrefix("tcc.db") == true }
    }

    private static let signingVerbs: Set<String> = [
        "import", "find-identity", "find-certificate", "verify-cert", "list-keychains", "default-keychain", "set-key-partition-list",
    ]

    // MARK: Whole folders

    /// Folders in a home folder that hold a person's work or settings: deleting one leaves nothing to go back to.
    private static let homeFolders: Set<String> = ["documents", "desktop", "downloads", "library", "pictures", "movies", "music", "public", "applications", ".ssh", ".gnupg"]
    private static let libraryFolders: Set<String> = [
        "application support", "preferences", "containers", "group containers", "keychains", "mobile documents", "cloudstorage", "mail", "messages",
        "calendars", "photos", "accounts", "cookies", "safari",
    ]
    private static let cloudFolders: Set<String> = ["com~apple~clouddocs", "documents", "desktop", "downloads"]
    private static let systemFolders: Set<String> = [
        "users", "applications", "library", "system", "volumes", "bin", "sbin", "etc", "usr", "var", "opt", "private", "tmp", "dev", "cores",
    ]

    /// A path that starts with something unknown is taken to start in the home folder, where an unset name leads.
    private static func inHome(_ path: String, _ home: String) -> String {
        (path.hasPrefix(ShellReader.unknown) ? home + path.dropFirst() : path).replacingOccurrences(of: ShellReader.unknown, with: "")
    }

    /// The parts of the path a word names, in lower case since macOS does not tell them apart.
    private static func parts(_ word: String, in folder: String, home: String) -> [String] {
        var word = word
        if word.lowercased().hasPrefix("file:/") {
            // "file:/x/y%20z?mode=ro" is "/x/y z".
            word = String(word.dropFirst(5).prefix { $0 != "?" })
            word = word.removingPercentEncoding ?? word
        }
        return ShellPath.absolute(word, in: inHome(folder, home)).lowercased().split(separator: "/").map(String.init)
    }

    /// The parts below a home folder, anyone's; nil outside of one.
    private func homeParts(_ parts: [String]) -> [String]? {
        let own = home.lowercased().split(separator: "/").map(String.init)
        if parts.starts(with: own) { return Array(parts.dropFirst(own.count)) }
        return parts.count > 1 && parts[0] == "users" ? Array(parts.dropFirst(2)) : nil
    }

    /// "*", ".*" and the like: everything in the folder.
    private func isEverything(_ part: String) -> Bool {
        part.contains("*") && Self.cutting("[", to: "]", from: part).allSatisfy { "*?.".contains($0) }
    }

    /// `text` with every piece from `open` to the next `close` replaced. One pass: a pattern starts over at each `open`,
    /// which takes most of a minute for forty thousand of them.
    private static func cutting(_ open: Character, to close: Character, from text: String, with filler: String = "") -> String {
        var out = "", rest = text[...]
        while let start = rest.firstIndex(of: open), let end = rest[start...].firstIndex(of: close) {
            out += rest[..<start] + filler
            rest = rest[rest.index(after: end)...]
        }
        return out + rest
    }

    private func isOne(of names: Set<String>, _ part: String) -> Bool {
        names.contains(part) || ShellPath.isGlob(part) && names.contains { ShellPath.matches($0, part) }
    }

    /// Whether deleting this path takes a disk, a top-level folder, a home folder or one of its main folders with it.
    private func isWhole(_ path: [String]) -> Bool {
        var rest = path[...]
        while let last = rest.last, isEverything(last) { rest.removeLast() }
        // "/Volumes/Macintosh HD/Users" is "/Users". A loop, since the name may repeat thousands of times.
        while rest.count > 2, rest.first == "volumes", Self.systemFolders.contains(rest[rest.startIndex + 2]) { rest = rest.dropFirst(2) }
        let parts = Array(rest)
        guard parts.count > 1, !ShellPath.isGlob(parts[0]) else { return true }
        switch parts[0] {
        case "volumes": return parts.count == 2
        case "system", "bin", "sbin", "dev": return true
        case "usr" where parts[1] != "local": return true
        case "usr", "library", "var", "etc": if parts.count == 2 { return true }
        case "opt": if parts == ["opt", "homebrew"] { return true }
        default: break
        }
        guard let own = homeParts(parts) else { return false }
        switch own.count {
        case 0: return true
        case 1: return isOne(of: Self.homeFolders, own[0])
        case 2: return own[0] == "library" && isOne(of: Self.libraryFolders, own[1])
        case 3: return own[0] == "library" && (own[1] == "cloudstorage" || own[1] == "mobile documents" && isOne(of: Self.cloudFolders, own[2]))
        case 4: return own[0] == "library" && own[1] == "mobile documents" && isOne(of: Self.cloudFolders, own[3])
        default: return false
        }
    }

    private func isWhole(_ word: String, in folder: String) -> Bool {
        guard word.contains(ShellReader.unknown) else {
            return isWhole(Self.parts(word, in: folder, home: home)) || leadsToWhole(ShellPath.absolute(word, in: Self.inHome(folder, home)))
        }
        // Without the unknown part: "$DIR/" is "/" when DIR is empty, and says nothing of where it is when it is not.
        let known = "/" + word.replacingOccurrences(of: ShellReader.unknown, with: "")
        let parts = Self.parts(known, in: "/", home: home)
        guard let first = parts.first(where: { !isEverything($0) }) else { return true }
        return Self.systemFolders.contains(first) && isWhole(parts) || isWhole(Self.parts(home + known, in: "/", home: home))
    }

    /// The same past the links in the path: the ones this text makes, then the ones on the disk.
    private func leadsToWhole(_ given: String) -> Bool {
        var path = given
        // Again for a link to a link.
        for link in links + links + links {
            let from = link.from.lowercased(), lower = path.lowercased()
            if lower == from || lower.hasPrefix(from + "/") { path = link.to + path.dropFirst(link.from.count) }
        }
        lookups += 1
        guard lookups < 2_000 else { return true }
        let steps = path.split(separator: "/", omittingEmptySubsequences: true)
        let named = steps.prefix { !ShellPath.isGlob(String($0)) }
        guard let real = RealPath.of("/" + named.joined(separator: "/")) else { return true }
        return isWhole(Self.parts(([real] + steps.dropFirst(named.count).map(String.init)).joined(separator: "/"), in: "/", home: home))
    }

    private func removesFolder(_ name: String, _ given: [String], _ line: Line, in folder: String) -> Bool {
        let flags = given.filter { $0.hasPrefix("-") && $0 != "-" }
        let paths = given.filter { !$0.hasPrefix("-") }
        switch name {
        case "find", "gfind": return findRemoves(given, folder)
        case "git": return cleansFolder(given, folder)
        case "mv":
            guard let target = paths.last, paths.count > 1 else { return false }
            var parts = Self.parts(target, in: folder, home: home)
            if parts.first == "private" { parts.removeFirst() }
            // macOS empties the temporary folders by itself, and a folder with an unknown name may not be there.
            let isLost = ["dev", "tmp"].contains(parts.first) || parts.starts(with: ["var", "tmp"]) || parts.starts(with: ["var", "folders"])
            let isGone = isLost || parts.contains(".trash") || parts.contains(".trashes")
            guard isGone || target.contains(ShellReader.unknown) else { return false }
            // `mv "$f" "${f%.jpeg}.jpg"` renames: with only the target's name unknown, the source must be a main folder by name.
            return paths.dropLast().contains { (isGone || !$0.contains(ShellReader.unknown)) && isWhole($0, in: folder) }
        case "rsync":
            guard flags.contains(where: { $0.hasPrefix("--del") }) else { return false }
            let named = given.indices.filter { i in
                guard !given[i].hasPrefix("-"), i > 0, given[i - 1].hasPrefix("-") else { return !given[i].hasPrefix("-") }
                let flag = given[i - 1]
                return !(flag.hasPrefix("--") ? Self.rsyncFlagsWithValue.contains(flag) : flag.last.map { "efTBM@".contains($0) } == true)
            }
            guard let target = named.last else { return false }
            return isWhole(given[target], in: folder)
        case _ where Self.archivers.contains(name):
            // `zip -rm` and `tar --remove-files` delete what they have packed.
            guard flags.contains(where: { $0 == "--remove-files" || name == "zip" && ($0 == "--move" || !$0.hasPrefix("--") && $0.contains("m")) }) else { return false }
            return paths.contains { isWhole($0, in: folder) }
        case _ where Self.removers.contains(name) || name.contains(ShellReader.unknown):
            let whole = ["trash", "rimraf", "del-cli"].contains(name)
                || flags.contains { $0 == "--recursive" || !$0.hasPrefix("--") && $0.lowercased().contains("r") }
            // A word nobody can read may be the "-r": `rm $FLAGS ~/Documents`.
            let hidesFlags = Self.removers.contains(name) && given.contains { $0.hasPrefix(ShellReader.unknown) && !$0.contains("/") }
            // Without -r only the files right inside go, which for "~/Documents/*" is still what the folder was for.
            if paths.contains(where: { path in
                if whole || endsInEverything(path) || hidesFlags && !path.contains(ShellReader.unknown) { return isWhole(path, in: folder) }
                return path.contains(ShellReader.unknown) && listsWholeFolder
            }) { return true }
            // `fd . ~/Documents -X rm`
            if Self.finders.contains(line.name), takesWhole(line) { return true }
            return !Set(line.names).isDisjoint(with: ["xargs", "parallel"]) && feedsWholeFolder(line, in: folder, recursive: whole)
        default: return false
        }
    }

    /// `git clean` deletes every file git does not keep, which in a main folder is nearly all of them.
    private func cleansFolder(_ given: [String], _ folder: String) -> Bool {
        var folder = folder, i = 0
        while i < given.count, given[i].hasPrefix("-") {
            let takesNext = ["-C", "-c", "--git-dir", "--work-tree", "--namespace"].contains(given[i])
            let value = takesNext ? (i + 1 < given.count ? given[i + 1] : "") : given[i].split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            if given[i] == "-C" || given[i].hasPrefix("--work-tree") { folder = ShellPath.absolute(value, in: Self.inHome(folder, home)) }
            i += takesNext ? 2 : 1
        }
        guard i < given.count, given[i] == "clean" else { return false }
        let after = Array(given[(i + 1)...])
        let flags = after.filter { $0.hasPrefix("-") }
        if flags.contains(where: { $0 == "--dry-run" || !$0.hasPrefix("--") && $0.prefix { $0 != "e" }.contains("n") }) { return false }
        // What follows -e is a pattern to keep.
        let paths = after.indices.filter { !after[$0].hasPrefix("-") && ($0 == 0 || !["-e", "--exclude"].contains(after[$0 - 1])) }.map { after[$0] }
        return (paths.isEmpty ? ["."] : paths).contains { isWhole($0, in: folder) }
    }

    /// `chmod -R`. The folders for keys are left out, since closing those to others is what they need, and so are paths
    /// that cannot be told from the command: nothing is lost there.
    /// `isOwner`: `chown -R` and `chgrp -R`, which Homebrew asks for on its own two folders. Their first word names the
    /// new owner and no path.
    private func changesAccess(_ given: [String], in folder: String, isOwner: Bool) -> Bool {
        guard given.contains(where: { $0 == "--recursive" || !$0.hasPrefix("--") && $0.hasPrefix("-") && $0.contains("R") }) else { return false }
        var paths = given.filter { !$0.hasPrefix("-") }
        if isOwner, !given.contains(where: { $0.hasPrefix("--reference") }) { paths = Array(paths.dropFirst()) }
        return paths.contains { word in
            guard !(folder + word).contains(ShellReader.unknown), isWhole(word, in: folder) else { return false }
            var parts = Self.parts(word, in: folder, home: home)
            while let last = parts.last, isEverything(last) { parts.removeLast() }
            if isOwner, parts == ["usr", "local"] || parts == ["opt", "homebrew"] { return false }
            return ![".ssh", ".gnupg"].contains(homeParts(parts)?.first)
        }
    }

    /// The commands whose output reaches this one.
    private func before(_ line: Line) -> [Line] {
        line.sources.flatMap { pipes[$0] ?? [] }.filter { $0.place < line.place }
    }

    private func endsInEverything(_ word: String) -> Bool {
        word.split(separator: "/").last.map { isEverything(String($0)) } ?? false
    }

    /// `ls ~ | xargs rm -r`: what is deleted comes from the commands before it.
    private func feedsWholeFolder(_ line: Line, in folder: String, recursive: Bool) -> Bool {
        let before = before(line)
        if !recursive || before.contains(where: { $0.name == "find" }) { return before.contains(where: takesWhole) }
        return isWhole(".", in: folder) || before.contains(where: takesWhole) || before.contains { source in
            source.command.own.dropFirst().contains { word in !word.hasPrefix("-") && source.folders.contains { isWhole(word, in: $0) } }
        }
    }

    /// `find ~` or `ls ~/Documents`: names everything in a main folder.
    private func takesWhole(_ line: Line) -> Bool {
        if line.command.isElsewhere { return false }
        let given = Array(line.command.own.dropFirst())
        switch line.name {
        // What it lists may go to `rm -rf`.
        case "find", "gfind": return line.folders.contains { findTakesWhole(given, $0, withFolders: true) }
        case _ where Self.finders.contains(line.name): return line.folders.contains { fdTakesWhole(given, $0) }
        case "ls", "gls":
            let paths = given.filter { !$0.hasPrefix("-") }
            return line.folders.contains { folder in (paths.isEmpty ? ["."] : paths).contains { isWhole($0, in: folder) } }
        default: return false
        }
    }

    private func findRemoves(_ given: [String], _ folder: String) -> Bool {
        let runs = given.firstIndex { ["-exec", "-execdir", "-ok", "-okdir"].contains($0) }
        let run = runs.map { given[$0...].joined(separator: " ") } ?? ""
        let removes = Self.matches(run, #"(^|[\s/;'"])(rm|grm|srm|unlink|shred|trash|mv)\s"#)
        // `-delete` takes no folder that still holds something.
        let withFolders = Self.matches(run, #"\s(-[a-z]*r|--recursive)|\b(mv|trash)\s"#) || run.contains(ShellReader.unknown)
        return (removes || given.contains("-delete")) && findTakesWhole(given, folder, withFolders: withFolders)
    }

    /// Whether `find` starts at a main folder and nothing narrows it down to files of a certain name.
    /// By their age or size only in a folder such as Downloads, where Glide asks first: in the home folder that is nearly everything.
    /// `withFolders`: a folder it finds goes with all that is in it. An old one can hold new files, so by age only `-type f` will do.
    private func findTakesWhole(_ given: [String], _ folder: String, withFolders: Bool) -> Bool {
        let given = Array(given.drop { ["-H", "-L", "-P", "-E", "-X", "-d", "-s", "-x"].contains($0) })
        let roots = given.prefix { !$0.hasPrefix("-") && $0 != "(" && $0 != "!" }
        let whole = (roots.isEmpty ? ["."] : Array(roots)).filter { isWhole($0, in: folder) }
        guard !whole.isEmpty else { return false }
        let mayGoByAge = whole.allSatisfy { root in
            homeParts(Self.parts(root, in: folder, home: home)).map { $0.count == 1 && Self.userFolders.contains($0[0]) } ?? false
        }
        // Every side of an "or" has to be narrow.
        return given.dropFirst(roots.count).split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-o" || $0 == "-or" }).contains { side in
            let side = Array(side)
            let onlyFiles = side.indices.dropFirst().contains { side[$0 - 1] == "-type" && side[$0] == "f" && ($0 < 2 || !["!", "-not"].contains(side[$0 - 2])) }
            let mayGoByAge = mayGoByAge && (onlyFiles || !withFolders)
            return !side.indices.contains { i in
                if i > 0, side[i - 1] == "!" || side[i - 1] == "-not" { return false }
                if side[i] == "-empty" { return true }
                if mayGoByAge, i + 1 < side.count, Self.matches(side[i], Self.ageOrSize), Self.matches(side[i + 1], #"^[+-]?0*[1-9]\d*[a-z]?$"#) {
                    wentByAge = true
                    return true
                }
                guard Self.matches(side[i], #"^-(i?name|i?path|i?wholename|i?regex)$"#), i + 1 < side.count else { return false }
                return isNarrow(side[i + 1].lowercased(), isName: side[i].hasSuffix("name") && !side[i].hasSuffix("wholename"))
            }
        }
    }

    private static let ageOrSize = #"^-([amcB](time|min)|size)$"#
    private static let userFolders: Set<String> = ["documents", "desktop", "downloads", "pictures", "movies", "music", "public"]

    /// How many commands delete files of a main folder by their age or size.
    static func deletionsByAge(_ text: String, folder: String? = nil, home: String = NSHomeDirectory()) -> Int {
        let floor = CommandFloor(text, folder: folder ?? home, home: home, neverTouch: [:])
        // Looked for in the words, since the text can hide it: `-mti""me`.
        guard floor.lines.contains(where: { $0.command.words.contains { matches($0, ageOrSize) } }) else { return 0 }
        let deleting = floor.lines.filter { line in
            floor.wentByAge = false
            _ = floor.reason(line)
            return floor.wentByAge
        }.count
        return deleting + floor.listsByAge
    }

    /// Whether the pattern picks out something of its own, and not a main folder or everything in one ("*/Documents/*").
    private func isNarrow(_ pattern: String, isName: Bool) -> Bool {
        let parts = Self.cutting("[", to: "]", from: pattern).split(separator: "/")
            .map { $0.filter { $0.isLetter || $0.isNumber || $0 == " " } }.filter { !$0.isEmpty }
        if isName { return !parts.isEmpty && !isOne(of: Self.homeFolders, pattern) }
        let mains = Self.homeFolders.union(Self.libraryFolders).union(Self.systemFolders)
        return parts.contains { !mains.contains($0) && $0 != (home as NSString).lastPathComponent.lowercased() }
    }

    /// The long ones that take the next word; the short ones are -e, -f, -T, -B, -M and -@.
    private static let rsyncFlagsWithValue: Set<String> = [
        "--rsh", "--exclude", "--include", "--exclude-from", "--include-from", "--files-from", "--filter", "--rsync-path", "--log-file", "--log-file-format",
        "--backup-dir", "--suffix", "--link-dest", "--compare-dest", "--copy-dest", "--partial-dir", "--temp-dir", "--password-file", "--bwlimit", "--max-size",
        "--min-size", "--max-delete", "--timeout", "--contimeout", "--port", "--chmod", "--chown", "--usermap", "--groupmap", "--out-format", "--info", "--debug",
        "--remote-option", "--block-size", "--modify-window", "--compress-level", "--skip-compress", "--iconv", "--address", "--sockopts", "--write-batch",
        "--only-write-batch", "--read-batch", "--stop-at", "--stop-after", "--protocol", "--checksum-choice", "--compress-choice", "--outbuf", "--checksum-seed",
    ]
    private static let finders: Set<String> = ["fd", "fdfind"]
    private static let fdFlagsWithValue: Set<String> = [
        "-t", "--type", "-d", "--max-depth", "--min-depth", "--exact-depth", "-E", "--exclude", "-j", "--threads", "-c", "--color", "-S", "--size", "-o", "--owner",
    ]

    private func fdTakesWhole(_ given: [String], _ folder: String) -> Bool {
        let given = Array(given.prefix { !["-x", "-X", "--exec", "--exec-batch"].contains($0) })
        if given.contains(where: { $0.hasPrefix("-e") || $0.hasPrefix("--extension") }) { return false }
        let words = given.indices.filter { !given[$0].hasPrefix("-") && ($0 == 0 || !Self.fdFlagsWithValue.contains(given[$0 - 1])) }.map { given[$0] }
        if let pattern = words.first, isNarrow(pattern.lowercased(), isName: true) { return false }
        return (words.count > 1 ? Array(words.dropFirst()) : ["."]).contains { isWhole($0, in: folder) }
    }

    // MARK: Whole folders, in code

    private static let homeInCode = #"path\.home|expanduser|homedir\(|dir\.home|homedirectory|env(iron)?\S{0,8}home"#
    private static let folderInCode = #"\bgetcwd\b|\bcwd\(|\bdir\.pwd\b"#
    /// Words around a path that say nothing about which one it is.
    private static let plainInCode: Set<String> = [
        "os", "path", "join", "expanduser", "pathlib", "home", "shutil", "fs", "require", "homedir", "process", "env", "environ", "getenv", "true", "false", "recursive", "force",
        "ignore_errors", "str", "file", "dir", "getcwd", "cwd", "resolve", "abspath", "realpath", "expand_path", "pwd", "filemanager", "default", "url", "fileurlwithpath", "atpath",
        "at", "nshomedirectory", "homedirectoryforcurrentuser", "appendingpathcomponent", "f", "r", "b", "u", "fr", "rf",
    ]

    /// The same in Python, Node, Ruby, Perl, Swift or AppleScript, wherever that code stands in the text.
    private var deletesInCode: Bool {
        if deletesInFinder { return true }
        // Code inside a shell's quotes has its own quotes escaped.
        let code = code.replacingOccurrences(of: #"'\''"#, with: "'").replacingOccurrences(of: "\\\"", with: "\"")
        let calls = Self.after(#"\b(rmtree|rm_rf|rm_r|remove_tree|rmdirsync|rimraf|removesync|remove_dir_all|removeitem(?=\(\s*at)|remove_entry)\b|\brm(sync)?(?=\()"#, in: code)
        var isUnclear = false
        for call in calls {
            guard let paths = Self.paths(in: Self.argument(call)) else {
                isUnclear = true
                continue
            }
            if paths.contains(where: isWholeInCode) { return true }
        }
        // One file at a time, in a loop over a folder.
        let each = Self.matches(code, #"\bos\.(remove|unlink|rmdir)\b|\bunlink(sync)?\b|\bfile\.delete\b"#)
            && Self.matches(code, #"\b(for|foreach|while|i?glob|rglob|walk|iterdir|listdir|scandir|readdir(sync)?|map|each)\b"#)
        guard isUnclear || each else { return false }
        // The path is in a variable, so any path in the code can be the one. A "/" that only cuts or joins text is none.
        let shown = code.replacingOccurrences(of: #"\.\w*(split|strip|replace(all)?|startswith|endswith|includes|index(of)?|partition)\(\s*["'][^"'\n]{0,40}["']|(["'])[/.]\4\s*(\.join|in\b|\+)|\+\s*(["'])[/.]\6"#,
                                              with: " ", options: [.regularExpression, .caseInsensitive])
        var texts: [String] = [], found = [shown]
        for _ in 0..<3 {
            found = found.flatMap(ShellReader.strings)
            texts += found
        }
        if !isUnclear, texts.contains(where: { Self.matches($0, #"^\*?\.[a-z0-9]{1,12}$"#) }) { return false }
        let paths = texts.filter { !$0.contains { $0.isWhitespace || $0 == "(" } || $0.hasPrefix("/") || $0.hasPrefix("~") }
        let usesHome = Self.matches(shown, Self.homeInCode)
        let inHome = usesHome || paths.contains { $0.hasPrefix("~") }
        return paths.contains { isWholeInCode($0) || inHome && isWholeInCode("~/" + $0) }
            || usesHome && !paths.contains { !["~", "HOME"].contains($0) }
            || each && paths.isEmpty && Self.matches(shown, #"\b(listdir|scandir|walk)\(\s*\)|"# + Self.folderInCode) && isWholeInCode(".")
    }

    /// Where a script of the text runs.
    private lazy var codeFolders: [String] = {
        let found = Set(lines.filter { ShellReader.isInterpreter($0.name) }.flatMap(\.folders))
        return found.isEmpty ? [folder] : Array(found)
    }()

    private func isWholeInCode(_ given: String) -> Bool {
        // f"{home}/x", `${home}/x` and "#{home}/x"
        var path = given
        let named = given.drop { $0 == "$" || $0 == "#" }
        if given.count - named.count < 2, named.hasPrefix("{"), let end = named.firstIndex(of: "}"),
           Self.matches(String(named[..<end]), "home|expanduser") {
            path = "~" + named[named.index(after: end)...]
        }
        path = Self.cutting("{", to: "}", from: path, with: ShellReader.unknown)
        for sign in ["$", "#"] { path = path.replacingOccurrences(of: sign + ShellReader.unknown, with: ShellReader.unknown) }
        guard path.contains(where: { String($0) != ShellReader.unknown }) else { return false }
        if path.hasPrefix("~") { return isWhole(home + path.dropFirst(), in: "/") }
        return codeFolders.contains { isWhole(path, in: $0) }
    }

    /// The text after every place the pattern fits.
    private static func after(_ pattern: String, in text: String) -> [Substring] {
        var found: [Substring] = [], from = text.startIndex
        while found.count < 200, let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: from..<text.endIndex) {
            found.append(text[range.upperBound...])
            from = range.isEmpty ? text.index(after: range.lowerBound) : range.upperBound
        }
        return found
    }

    /// What a call is given: the text up to its closing bracket, or to the end of the line without one.
    private static func argument(_ rest: Substring) -> Substring {
        let rest = rest.prefix(500).drop { $0 == " " }
        guard rest.first == "(" else { return rest.prefix { !$0.isNewline && $0 != ";" } }
        var level = 0
        return rest.prefix { c in
            if c == "(" { level += 1 } else if c == ")" { level -= 1 }
            return level > 0
        }.dropFirst()
    }

    /// The paths an argument names, "~" for the home folder and "." for where the code runs; nil when a variable decides.
    private static func paths(in argument: Substring) -> [String]? {
        let text = argument.replacingOccurrences(of: #"\brequire\(\s*["'][^"']*["']\s*\)"#, with: "", options: .regularExpression)
        let names = text.replacingOccurrences(of: #"("[^"]*"|'[^']*')"#, with: " ", options: .regularExpression).split { !($0.isLetter || $0.isNumber || $0 == "_") }
        guard names.allSatisfy({ plainInCode.contains($0.lowercased()) || $0.allSatisfy(\.isNumber) }) else { return nil }
        let parts = ShellReader.strings(in: text).filter { $0 != "HOME" }
        if text.contains("["), parts.count > 1 { return parts }
        var path = matches(text, homeInCode) ? "~" : matches(text, folderInCode) ? "." : ""
        for part in parts {
            let startsAfresh = part.hasPrefix("~") || part.hasPrefix("/") && !text.contains("+")
            path = path.isEmpty || startsAfresh ? part : path + "/" + part
        }
        return path.isEmpty ? [] : [path]
    }

    /// In AppleScript, "delete every item of desktop" and the many ways to say it. With "whose" only some of it goes.
    private var deletesInFinder: Bool {
        Self.isAppleScript(code) && ([code] + Self.withValues(code)).contains(where: deletesInFinder)
    }

    private func deletesInFinder(_ code: String) -> Bool {
        let filler = #"([\s(]|\b(the|every|all|each|entire|contents|items?|files?|folders?|disk\s+items?|of|in|path\s+to|alias)\b)*"#
        let target = #"(home\b|(documents|downloads|desktop|library|pictures|movies|music|applications)\s+folder\b|desktop\b|startup\s+disk\b|disk\s+\\?"|"#
            + #"\\?"(documents|desktop|downloads|library|pictures|movies|music)\\?")(?![^\n]{0,60}\bwhose\b)"#
        let toTrash = #"[^\n]{0,120}\bto\s+(the\s+)?trash\b"#
        if Self.matches(code, #"\bdelete\b"# + filler + target) || Self.matches(code, #"\bmove\b"# + filler + target + toTrash) { return true }
        let verb = #"\b(delete\b|move\b(?="# + toTrash + #"))[^\n"]{0,60}"#
        return Self.after(verb + #"(\bposix\s+(file|path)[\s(]*\\?(?=["'])|(?="[^"\n]*"[\s)]*as\s+posix\s+file))"#, in: code).contains { rest in
            isWhole(String(rest.dropFirst().prefix { !"\"'\\".contains($0) }), in: "/")
        }
    }

    private static func isAppleScript(_ code: String) -> Bool { matches(code, #"osascript|\btell\s+app"#) }

    /// AppleScript with its names replaced by what `set … to` or `property` gave them: once by the last value of each
    /// name, once by the first, as nobody here knows which one counts at a place.
    private static func withValues(_ given: String) -> [String] {
        let code = given.replacingOccurrences(of: #"'\''"#, with: "'").replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: #"["']\s+-e\s+["']"#, with: "\n", options: .regularExpression)
        guard let names = try? NSRegularExpression(pattern: #"\b(?:set\s+(\w+)\s+to|property\s+(\w+)\s*:)\s*([^\n'"]{0,60}(?:"[^"\n]{0,500}"[^\n'"]{0,30})?)"#, options: .caseInsensitive) else { return [code] }
        let found = names.matches(in: code, range: NSRange(code.startIndex..., in: code)).prefix(50).compactMap { match -> (String, String)? in
            guard let name = Range(match.range(at: 1), in: code) ?? Range(match.range(at: 2), in: code), let value = Range(match.range(at: 3), in: code) else { return nil }
            return (String(code[name]), code[value].trimmingCharacters(in: .whitespaces))
        }
        // The last one first, since a value may hold a name set before it.
        return [Array(found.reversed()), found].map { values in
            values.reduce(code) { code, set in
                guard !set.1.isEmpty, code.utf8.count < 100_000 else { return code }
                return code.replacingOccurrences(of: #"(?<!\bset )(?<!\bproperty )\b"# + set.0 + #"\b"#, with: NSRegularExpression.escapedTemplate(for: set.1), options: [.regularExpression, .caseInsensitive])
            }
        }
    }

    /// The commands of `do shell script` that are put together from pieces: `"rm -rf " & quoted form of p`.
    private static func shellCode(inAppleScript code: String, home: String) -> [String] {
        guard isAppleScript(code), matches(code, #"\bdo\s+shell\s+script\b"#) else { return [] }
        return withValues(code).flatMap { shellCode(joinedIn: $0, home: home) }
    }

    private static func shellCode(joinedIn script: String, home: String) -> [String] {
        let whole = script
            .replacingOccurrences(of: #"\(?\bpath\s+to\s+home\s+folder\b(\s+as\s+(text|string|alias))?\)?"#, with: NSRegularExpression.escapedTemplate(for: "\"\(home)\""), options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\(?\bpath\s+to\s+(documents|desktop|downloads|library|pictures|movies|music)\s+folder\b(\s+as\s+(text|string|alias))?\)?"#,
                                  with: "\"" + NSRegularExpression.escapedTemplate(for: home) + "/$1\"", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bposix\s+path\s+of\b"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bquoted\s+form\s+of\b[\s(]*"([^"\n]*)""#, with: "\"'$1'\"", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #""[\s()]*&[\s()]*""#, with: "", options: .regularExpression)
        return after(#"\bdo\s+shell\s+script[\s(]*""#, in: whole).map { String($0.prefix { $0 != "\"" && !$0.isNewline }) }
    }

    // MARK: Glide itself

    private static let glide = "it reaches into Glide's own windows, settings, logs or files, which keep the user safe"
    private static let settings: Set<String> = [
        "askbeforesending", "ultrafree", "unrestricted", "outsidecontrol", "outsidecontrolallowed", "outsideapprovedclients", "nevertouch", "nevertouchseeded",
        "terminalandfiles", "fileaccess", "instructions",
    ]
    private static let onlyLook: Set<String> = ["ls", "du", "stat", "file", "echo", "test", "[", "which", "open"]

    private var glideReason: String? {
        if Self.matches(text, #"(^|[^\w])\.glide($|[^\w-])|dev\.glide\.app|applications/glide\.app/contents"#) || Self.scripts("glide", in: code, only: #"process(es)?"#) {
            return Self.glide
        }
        let reaches = lines.contains { line in
            let looks = Self.onlyLook.contains(line.name)
            // `--dir=~/.glide` and `of=~/.glide/x`: the path is after the sign.
            let values = (line.command.words + line.command.files).compactMap { $0.split(separator: "=", maxSplits: 1).dropFirst().first }
                .map { Self.parts(String($0), in: line.command.folder, home: home) }
            if ["killall", "pkill"].contains(line.name), line.own.contains("glide") { return true }
            return line.names.contains { $0.contains("dev.glide.app") } || (line.paths + values).contains { isGlides($0, looks: looks) } || changesDefaults(line)
        }
        return reaches ? Self.glide : nil
    }

    private func isGlides(_ path: [String], looks: Bool) -> Bool {
        let inHome = homeParts(path)
        if inHome?.first == ".glide" { return true }
        guard !looks else { return false }
        let app = ["applications", "glide.app"]
        return inHome?.first.map { $0.hasPrefix(".") && isGlob($0, for: ".glide") } == true || path.starts(with: app) || inHome?.starts(with: app) == true
            || path.contains("preferences") && path.last.map { isGlob($0, for: "dev.glide.app.plist") } == true
    }

    private func changesDefaults(_ line: Line) -> Bool {
        guard let at = line.names.firstIndex(of: "defaults") else { return false }
        let after = line.command.words[(at + 1)...].map { $0.lowercased() }
        guard after.contains(where: { ["write", "delete", "import", "rename"].contains($0) }) else { return false }
        if let app = after.firstIndex(of: "-app"), app + 1 < after.count, ShellReader.name(after[app + 1]).hasPrefix("glide") { return true }
        // A setting given to every app is given to Glide too.
        let everyApp = after.contains { ["-g", "-globaldomain", "nsglobaldomain"].contains($0) || $0.contains(".globalpreferences") }
        return everyApp && after.contains(where: Self.settings.contains)
    }

    private func isGlob(_ part: String, for name: String) -> Bool { ShellPath.isGlob(part) && ShellPath.matches(name, part) }

    // MARK: Never touch

    /// Where Apple's and a few other apps keep their data when it is not under the app's own name.
    private static let dataFolders = [
        "com.apple.mobilesms": "library/messages", "com.apple.mail": "library/mail", "com.apple.notes": "library/group containers/group.com.apple.notes",
        "com.apple.safari": "library/safari", "com.apple.ical": "library/calendars", "com.apple.addressbook": "library/application support/addressbook",
        "com.apple.photos": "pictures/photos library.photoslibrary", "com.google.chrome": "library/application support/google/chrome",
        "com.1password.1password": "library/group containers/2bua8c4s2c.com.1password",
    ]
    private static let passwordCommands = [
        "1password": "op", "onepassword": "op", "bitwarden": "bw", "lastpass": "lpass", "dashlane": "dcli", "keepassxc": "keepassxc-cli", "proton.pass": "pass-cli",
    ]

    private var neverTouchReason: String? {
        let lower = text.lowercased()
        for (bundle, shown) in neverTouch {
            let id = bundle.lowercased(), name = shown.lowercased()
            if lower.contains(id) || Self.scripts(name, in: text) || namesData(id: id, name: name) || lines.contains(where: { touches($0, id: id, name: name) }) {
                return "it reaches \(shown), which the user told Glide never to touch"
            }
        }
        return nil
    }

    /// AppleScript and its JavaScript form: `application "X"`, `process "X"`, `processes.byName("X")`, `whose name is "X"`.
    private static func scripts(_ name: String, in text: String, only noun: String = #"app(lication)?|process(es)?"#) -> Bool {
        guard !name.isEmpty else { return false }
        return matches(text, #"\b(("# + noun + #")\s*[(\[]?|byname\(|name\s+(is|contains)\s|name\s*=)\s*\\?["']([^"'\n]*/)?"# + NSRegularExpression.escapedPattern(for: name) + #"(\.app)?\\?["']"#)
    }

    /// The app's data folder in a piece of code, whole ("~/Library/Messages/x") or in parts ("Library", "Messages").
    private func namesData(id: String, name: String) -> Bool {
        let cut = #"(/|["']\s*[,/+]\s*["']/?)"#, end = #"(?=[/"'\\?\s,)]|$)"#
        func pattern(_ parts: [String]) -> String { parts.map(NSRegularExpression.escapedPattern).joined(separator: cut) }
        if let folder = Self.dataFolders[id], Self.matches(text, #"\b"# + pattern(folder.split(separator: "/").map(String.init)) + end) { return true }
        return !name.isEmpty && Self.matches(text, #"\blibrary"# + cut + #"[^/"'\n]{1,60}"# + cut + pattern([name]) + end)
    }

    private func touches(_ line: Line, id: String, name: String) -> Bool {
        if Self.passwordCommands.contains(where: { id.contains($0.key) && $0.value == line.name }) { return true }
        if line.name == "security", ["com.apple.keychainaccess", "com.apple.passwords"].contains(id), line.own.contains(where: { $0.hasPrefix("find-") }),
           line.own.contains(where: { Self.matches($0, #"^-[a-z]*[wg]"#) }) { return true }
        if line.name == "open", !name.isEmpty, line.own.contains(where: { word in
            word == name || word == name + ".app" || word.hasPrefix(name.filter { !$0.isWhitespace } + ":")
                || word.contains("://") && NeverTouch.blocksOpening(word, app: nil, in: [id: name])
        }) { return true }
        if line.names.contains(where: { $0.contains(id) }) { return true }
        let folder = Self.dataFolders[id]?.split(separator: "/").map(String.init) ?? []
        return line.paths.contains { path in
            let inHome = homeParts(path) ?? path
            if !folder.isEmpty, inHome.count >= folder.count, zip(folder, inHome).allSatisfy({ $0 == $1 || isGlob($1, for: $0) }) { return true }
            guard !name.isEmpty else { return false }
            return path.contains(name + ".app") || inHome.first == "library" && inHome.dropFirst(2).contains(name)
        }
    }

    // MARK: Ending the session

    private var endsSession: Bool {
        let script = #"\bapp(lication)?\s+(id\s+)?\\?"(system events|finder|loginwindow|com\.apple\.(systemevents|finder|loginwindow))\\?"[\s\S]{0,120}\b(shut\s*down|restart|log\s*out)\b"#
        if Self.matches(code, script) || Self.matches(code, #"aevt(rrst|rsdn|rlgo|logo)"#) { return true }
        return running.contains { line in
            if line.command.isElsewhere { return false }
            let after = line.own.dropFirst()
            switch line.name {
            case "shutdown", "reboot", "halt", "poweroff": return !after.contains("--help")
            // With a file behind it, only that one job ends.
            case "launchctl": return after.contains("reboot") || after.contains("bootout") && after.last.map { Self.matches($0, #"^(gui|user|login)/[^/]*$"#) } == true
            // -1 stands for every process, and a user without a name of a process for all of theirs.
            case "kill": return after.dropFirst().contains("-1")
            case "killall", "pkill":
                return after.contains { ["loginwindow", "windowserver"].contains($0) } || after.contains("-u") && after.filter { !$0.hasPrefix("-") }.count == 1
            case "softwareupdate": return after.contains("--restart") || line.command.words.contains { Self.matchesCase($0, "^-[a-z]*R") }
            case "fdesetup": return after.contains("authrestart")
            default: return false
            }
        }
    }

    // MARK: Code nobody can read first

    private static let shells = ShellReader.scriptRunners
    private static let printers: Set<String> = ["echo", "printf", "print"]
    /// Commands whose output is text from the web, or text in a form no reader of the command can follow.
    private static let fetchers: Set<String> = [
        "curl", "wget", "aria2c", "http", "https", "nc", "ncat", "netcat", "ftp", "base64", "gbase64", "openssl", "xxd", "uudecode", "gunzip", "gzcat", "zcat", "pbpaste",
    ]
    private static let programs: Set<String> = ["app", "command", "tool", "terminal", "pkg", "mpkg", "scpt", "scptd", "applescript", "workflow", "action"]

    private var doubts: [String] {
        if isOversized { return ["It is too long to check."] }
        let fetches = lines.contains(where: isFetcher)
        var found: [String] = [], downloaded: Set<String> = [], unpacked: [[String]] = []
        // Read from the whole text, so it says nothing about which line does it.
        if runsFetchedText, running.contains(where: { ShellReader.isInterpreter($0.name) }) {
            found.append("It runs code that is fetched on the spot, which nobody can read first.")
        }
        for line in running {
            let isRunner = isRunner(line)
            let from = unpacked.filter { runsFile(of: line, in: [$0]) }
            if !from.isEmpty {
                found.append("It runs a file from an archive it has just downloaded.")
                unpacked.removeAll(where: from.contains)
            }
            unpacked += unpacks(line, downloaded)
            if isRunner ? readsUnseenCode(line, fetches: fetches) : fetches && line.name.contains(ShellReader.unknown) {
                found.append("It runs code that is fetched or unpacked on the spot, which nobody can read first.")
            }
            // What comes after the script is only given to it.
            let started = isRunner ? (line.own.dropFirst().filter { !$0.hasPrefix("-") }.prefix(1) + line.command.files).map(ShellReader.name)
                : line.name == "installer" || line.name == "open" ? Array(line.names.dropFirst()) : [line.name]
            if started.contains(where: downloaded.contains) {
                found.append("It runs a file it has just downloaded.")
                downloaded.subtract(started)
            }
            if line.name == "open", line.own.dropFirst().contains(where: isOutsideProgram) {
                found.append("It opens a program or script from outside the Applications folder.")
            }
            downloaded.formUnion(downloads(line))
        }
        return found
    }

    /// Python, Node and the like that both fetch text and run text as code, or start a shell on it.
    private lazy var runsFetchedText = Self.matches(code, #"\b(urlopen|urlretrieve|requests\.get|httpx\.|aiohttp|http\.client|https?\.get\(|fetch\(|net::http|open-uri|uri\.open|lwp::|axios)"#)
        && Self.matches(code, #"(?<![\w.])(exec|eval|new\s+function)\s*\(|\b(system|popen|run|call|check_call|check_output|exec(file)?(sync)?|spawn(sync)?)\([^\n]{0,120}\b(sh|bash|zsh|python3?|node)\b"#)

    /// The folders an archive that was just downloaded is unpacked into.
    private func unpacks(_ line: Line, _ downloaded: Set<String>) -> [[String]] {
        let words = Array(line.command.own.dropFirst())
        let intoFlag: String
        switch line.name {
        case "tar", "gtar", "bsdtar":
            guard words.contains("--extract") || words.first.map({ Self.matches($0, #"^-?[a-z]*x"#) }) == true
                || words.contains(where: { Self.matchesCase($0, "^-[a-zA-Z]*x") }) else { return [] }
            intoFlag = "-C"
        case "unzip": intoFlag = "-d"
        case "ditto":
            guard words.contains(where: { Self.matchesCase($0, "^-[a-zA-Z]*x") }) else { return [] }
            intoFlag = ""
        default: return []
        }
        guard line.names.contains(where: downloaded.contains) || line.command.files.map(ShellReader.name).contains(where: downloaded.contains) || before(line).contains(where: isFetcher) else { return [] }
        let into = intoFlag.isEmpty ? words.last : words.firstIndex(of: intoFlag).flatMap { $0 + 1 < words.count ? words[$0 + 1] : nil }
        return line.folders.map { Self.parts(into ?? ".", in: $0, home: home) }
    }

    private func runsFile(of line: Line, in unpacked: [[String]]) -> Bool {
        guard !unpacked.isEmpty, line.name != "eval" else { return false }
        let given = Array(line.command.own.dropFirst())
        var files: [String] = []
        if isRunner(line) {
            let codeFlag = Self.shells.contains(line.name) ? #"^-[a-z]*c[a-z]*$"# : #"^-[a-z]*[cem]$"#
            let at = given.firstIndex { !$0.hasPrefix("-") }
            if !given[..<(at ?? 0)].contains(where: { Self.matches($0, codeFlag) }) { files = (at.map { [given[$0]] } ?? []) + line.command.files }
        } else if line.name == "installer" {
            files = given.filter { !$0.hasPrefix("-") }
        } else if let first = line.command.own.first, first.contains("/") {
            files = [first]
        }
        return files.contains { file in
            line.folders.contains { folder in
                let path = Self.parts(file, in: folder, home: home)
                return unpacked.contains { path.count > $0.count && path.starts(with: $0) }
            }
        }
    }

    private func isRunner(_ line: Line) -> Bool { Self.shells.contains(line.name) || ShellReader.isInterpreter(line.name) }

    /// Packing something up, or `openssl rand`, makes no code.
    private func isFetcher(_ line: Line) -> Bool {
        guard Self.fetchers.contains(line.name) else { return false }
        return !["base64", "gbase64", "openssl", "xxd"].contains(line.name) || line.own.contains { ["-d", "--decode"].contains($0) || $0.hasPrefix("-r") }
    }

    private func readsUnseenCode(_ line: Line, fetches: Bool) -> Bool {
        let given = Array(line.own.dropFirst())
        let isShell = Self.shells.contains(line.name)
        // `bash -e` only stops at the first error; for Perl, Ruby and Node the code comes after -e.
        let code = given.firstIndex { Self.matches($0, isShell ? #"^-[a-z]*c[a-z]*$"# : #"^-[a-z]*[ce]$"#) }
        let words = given.filter { !$0.hasPrefix("-") }
        if fetches, line.name == "eval" ? words.contains(where: { $0.contains(ShellReader.unknown) })
            : (code.flatMap { $0 + 1 < given.count ? given[$0 + 1] : nil } ?? words.first)?.contains(ShellReader.unknown) == true { return true }
        guard code == nil, words.isEmpty || words.first == "/dev/stdin" || given.contains("-") || isShell && given.contains(where: { Self.matches($0, #"^-[a-z]*s[a-z]*$"#) }) else { return false }
        return before(line).contains { source in
            if Self.printers.contains(source.name) { return source.own.contains { $0.contains(ShellReader.unknown) } }
            // `cat <<EOF | sh`: its text stands in the command and has been read.
            return !(source.name == "cat" && source.own.count == 1 && text.contains("<<"))
        }
    }

    private func isOutsideProgram(_ word: String) -> Bool {
        let path = Self.parts(word, in: home, home: home)
        guard let last = path.last, Self.programs.contains((last as NSString).pathExtension), word.contains("/") || !last.hasSuffix(".app") else { return false }
        return path.first != "applications" && path.first != "system"
    }

    /// The names of the files the command saves from the web.
    private func downloads(_ line: Line) -> [String] {
        let own = line.own
        var saved = line.command.files
        if line.name == "curl" || line.name == "wget" {
            for i in own.indices.dropFirst() {
                if Self.matches(own[i - 1], #"^(-[a-z]*o|--output|--output-document)$"#) || own[i].contains("://") { saved.append(own[i]) }
                // `-o/tmp/x` and `--output=/tmp/x`
                if let flag = own[i].range(of: #"^(-[a-z]*?o|--output(-document)?=)(?=.)"#, options: .regularExpression) { saved.append(String(own[i][flag.upperBound...])) }
            }
        } else {
            if line.name == "tee" { saved += own.dropFirst().filter { !$0.hasPrefix("-") } }
            guard !saved.isEmpty, before(line).contains(where: isFetcher) else { return [] }
        }
        return saved.map(ShellReader.name)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func matchesCase(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
}

/// Where links lead, asked on another thread since a network disk that went away never answers.
enum RealPath {
    // Written before the signal and read only after it.
    private final class Answer: @unchecked Sendable {
        var path = ""
        /// Under `lock`.
        var isIn = false
    }

    private static let lock = NSLock()
    /// One queue for each disk under /Volumes, so that one that went away holds one thread and not one for every question.
    nonisolated(unsafe) private static var queues: [String: DispatchQueue] = [:]
    /// The disks, and the paths elsewhere, with a question that was given up on and is still out.
    nonisolated(unsafe) private static var silent: Set<String> = []

    /// `path` with its links followed as far as it exists, or nil when the disk did not answer in time. Nil at once
    /// while an earlier question to the same disk is still without an answer.
    static func of(_ path: String, within seconds: Double = 2, resolve: @escaping @Sendable (String) -> String = resolved) -> String? {
        let volume = Self.volume(of: path), disk = volume ?? path, answer = Answer(), done = DispatchSemaphore(value: 0)
        let queue: DispatchQueue? = lock.withLock {
            if silent.contains(disk) { return nil }
            guard let volume else { return .global(qos: .userInitiated) }
            let queue = queues[volume] ?? DispatchQueue(label: "glide.realpath", qos: .userInitiated)
            queues[volume] = queue
            return queue
        }
        guard let queue else { return nil }
        queue.async {
            answer.path = resolve(path)
            lock.withLock {
                answer.isIn = true
                silent.remove(disk)
            }
            done.signal()
        }
        if done.wait(timeout: .now() + seconds) == .success { return answer.path }
        lock.withLock { if !answer.isIn { silent.insert(disk) } }
        return nil
    }

    /// The disk under /Volumes, where network and external disks are. Nil elsewhere: there a link may lead to a disk
    /// that went away, so only the same path is given up on and the startup disk stays open.
    private static func volume(of path: String) -> String? {
        let parts = path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
        return parts.count >= 2 && parts[0] == "Volumes" ? "/Volumes/\(parts[1])" : nil
    }

    @Sendable static func resolved(_ path: String) -> String {
        guard path.utf8.count < Int(PATH_MAX) else { return path }
        var known = path, rest: [String] = []
        while known.count > 1 {
            if let real = realpath(known, nil) {
                defer { free(real) }
                return ([String(cString: real)] + rest.reversed()).joined(separator: "/")
            }
            rest.append((known as NSString).lastPathComponent)
            known = (known as NSString).deletingLastPathComponent
        }
        return path
    }
}
