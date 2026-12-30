import Foundation

/// Reads shell text into the commands it would run, for `CommandFloor`: quotes, backslashes, variables, `~`, braces,
/// substitutions, subshells, `cd`, and code handed to another shell (`sh -c`, `eval`, `echo … | sh`) are all followed.
/// Text saved to a file with `<<` counts as run only when a later command names that file.
/// It runs nothing and reads no file. What it cannot know is marked `unknown` rather than guessed.
/// shortcut: a downloaded or encoded script, and one that was on the disk before, are not seen; no reader of text can see those.
final class ShellReader {
    struct Command {
        var words: [String] = []
        /// What it writes to or reads from with `>` and `<`.
        var files: [String] = []
        /// Where it runs; starts with `unknown` when that cannot be told.
        var folder: String
        /// Where it runs instead if a `cd` before it failed.
        var otherFolders: [String] = []
        var folders: [String] { [folder] + otherFolders }
        /// Commands joined by `|` share one.
        var pipeline: Int
        /// The pipelines whose output reaches it through brackets: `a | (b)` and `(a) | b`.
        var fedBy: [ClosedRange<Int>] = []
        /// Only printed by `echo` and the like, so it runs only if something else runs that text.
        var isPrinted = false
        /// Runs on another machine or in a container.
        var isElsewhere = false
        /// Its braces make too many words, so they were left as they are written.
        var isCut = false

        /// The command's own name and what follows, after words such as `sudo` and `env` that only start another one.
        var own: ArraySlice<String> {
            var i = 0
            // The flags that take the next word with them: `sudo -u root rm`, `nice -n 10 rm`.
            while i < words.count, let withValue = ShellReader.starters[ShellReader.name(words[i])] {
                i += 1
                while i < words.count, words[i].hasPrefix("-") || ShellReader.assignment(words[i]) != nil || words[i].first?.isNumber == true {
                    i += withValue.contains(words[i]) ? 2 : 1
                }
            }
            return words[min(i, words.count)...]
        }
    }

    /// Stands for text only the running shell would know.
    static let unknown = "\u{FFFC}"
    // Unquoted braces and commas, told apart from quoted ones until the word is whole. Taken out of the text first.
    private static let open: Unicode.Scalar = "\u{E000}", close: Unicode.Scalar = "\u{E001}", comma: Unicode.Scalar = "\u{E002}"
    /// A space inside the value of a name: zsh keeps such a word whole and other shells cut it there, so it is read both ways.
    private static let space: Unicode.Scalar = "\u{E003}"
    private static let openers: Set<String> = ["if", "while", "until", "case"], closers: Set<String> = ["fi", "done", "esac"]
    private static let starters: [String: [String]] = [
        "sudo": ["-u", "-g", "-p", "-C", "-D", "-h", "-r", "-t", "-U"], "doas": ["-u", "-C"], "env": ["-u", "-P", "-C"], "nice": ["-n"], "caffeinate": ["-t", "-w"],
        "timeout": ["-s", "-k"], "gtimeout": ["-s", "-k"], "exec": ["-a"], "stdbuf": ["-i", "-o", "-e"], "nohup": [], "command": [], "builtin": [],
        "time": [], "gtime": [], "noglob": [], "nocorrect": [], "setsid": [], "arch": [],
    ]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish", "su", "ssh", "xargs", "watch", "parallel", "script",
                                              "tmux", "screen", "expect", "eval", "trap", "fc", "find", "gfind", "fd"]
    private static let printers: Set<String> = ["echo", "printf", "print"]
    private static let interpreters: Set<String> = ["python", "perl", "ruby", "node", "deno", "bun", "php", "osascript", "swift", "awk", "gawk"]
    private static let reserved: Set<String> = ["if", "then", "else", "elif", "fi", "do", "done", "while", "until", "!", "case", "esac", "function", "coproc",
                                                "{", "}", "[[", "]]", "always"]
    private static let deepest = 12
    private static let mostCommands = 100_000
    private static let mostChoices = 500, mostRounds = 100
    private static let mostFolders = 8, mostSaved = 50

    /// Commands that only take in the text `<<` gives them.
    private static let textTakers: Set<String> = ["cat", "tee", "git", "gh", "jq", "psql", "mysql", "kubectl", "curl", "grep", "wc", "pbcopy"]
    /// Commands that may name a file without running it.
    private static let onlyNames: Set<String> = textTakers.union([
        "ls", "chmod", "chown", "rm", "head", "tail", "less", "more", "bat", "rg", "diff", "stat", "file", "test", "[", "echo", "printf", "print", "touch",
        "mkdir", "cd", "docker", "podman", "code", "sed",
    ])
    /// Commands that run a file of shell commands, or their own words.
    static let scriptRunners: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish", "source", ".", "eval"]
    /// Files the next shell runs by itself.
    private static let startupFiles: Set<String> = [".zshrc", ".zshenv", ".zprofile", ".zlogin", ".bashrc", ".bash_profile", ".bash_login", ".profile"]

    /// What stands between a command and the next one.
    private enum Joint { case next, and, or, pipe }

    /// `<<EOF`: text for a command, on the lines after it up to one that is only `word`.
    private struct Here {
        let word: [Unicode.Scalar]
        /// The word was quoted, so the shell changes nothing in the text.
        let isRaw: Bool
        let dropsTabs: Bool
        /// The pipeline it is for, and where that starts in `commands`.
        var pipeline = 0, first = 0
    }

    /// `( … )` or `{ …; }`.
    private struct Group {
        let scope: Scope?
        let fed: [ClosedRange<Int>]
        let start: Int
    }

    private struct Scope {
        var folder: String
        var otherFolders: [String] = []
        /// The folders from before a `cd` that something after `&&` may still rely on.
        var leftFolders: [String] = []
        /// The command now read runs only when the one before it failed.
        var isFallback = false
        /// `set -e`: a failed `cd` ends the script.
        var stopsOnError = false
        /// How many `if`, `while`, `for` and `case` are open, and whether the command now read follows `&&` or `||`: a
        /// value given to a name there may never be given.
        var nesting = 0
        var isConditional = false
        var folders: [String] { [folder] + otherFolders }
        var variables: [String: String] = [:]
        var aliases: [String: String] = [:]
        var arguments: [String] = []
    }

    private(set) var commands: [Command] = []
    /// Links the text itself makes with `ln -s`.
    private(set) var links: [(from: String, to: String)] = []
    /// Too long, too deeply nested or too much of it: not everything was read.
    private(set) var incomplete = false
    /// A quote was never closed, so what follows it was taken for text.
    private(set) var unbalanced = false
    /// It stops inside a text that `<<` began, so a line after it would belong to that text.
    private(set) var endsInText = false

    private let home: String
    private let comments: Bool
    private var scope: Scope
    private var budget: Int
    private var pipelines = 0
    private var printing = false
    private var isElsewhere = false
    /// Texts saved to files, which nothing has run so far.
    private var saved: [(file: String, text: String)] = []
    /// Those that a command did run.
    private(set) var runTexts: [String] = []
    /// The whole text, and where the ones saved stand in it.
    private var all: [Unicode.Scalar] = []
    private var held: [(range: Range<Int>, text: String)] = []
    /// The text without what it only saves to files.
    private(set) var code = ""

    /// `comments`: `#` starts one, which is not so in a shell a person types into.
    init(_ text: String, folder: String, home: String, comments: Bool, budget: Int = 100_000) {
        self.home = home
        self.comments = comments
        self.budget = budget
        scope = Scope(folder: folder)
        read(text, depth: 0)
        readSaved()
        var from = 0
        for part in held where saved.contains(where: { $0.text == part.text }) {
            code += Self.text(all[from..<part.range.lowerBound])
            from = part.range.upperBound
        }
        code += Self.text(all[from...])
    }

    static func name(_ word: String) -> String {
        let name = (word as NSString).lastPathComponent.lowercased()
        // zsh runs "=rm" as the `rm` it finds.
        return name.hasPrefix("=") ? String(name.dropFirst()) : name
    }

    /// "python3.12" too.
    static func isInterpreter(_ name: String) -> Bool {
        interpreters.contains(name.last?.isNumber == true ? name.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.")) : name)
    }

    /// "NAME=value" as its two halves.
    static func assignment(_ word: String) -> (name: String, value: String)? {
        guard let equals = word.firstIndex(of: "=") else { return nil }
        var name = word[..<equals]
        if name.hasSuffix("+") { name = name.dropLast() }
        guard let first = name.first, first.isASCII, first.isLetter || first == "_",
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
        return (String(name), String(word[word.index(after: equals)...]))
    }

    // MARK: Reading

    private func read(_ text: String, depth: Int) {
        let s = text.unicodeScalars.filter { $0 != Self.open && $0 != Self.close && $0 != Self.comma && $0 != Self.space }.map { $0 }
        guard depth <= Self.deepest, s.count <= budget, commands.count < Self.mostCommands else {
            incomplete = true
            return
        }
        if depth == 0 { all = s }
        budget -= s.count
        pipelines += 1
        var command = Command(folder: scope.folder, pipeline: pipelines)
        var word = String.UnicodeScalarView()
        var hasWord = false
        /// What the next word is for: nil for an ordinary one.
        var redirect: String?
        var here: [Here] = []
        /// Where the pipeline now read starts in `commands`.
        var first = commands.count
        var groups: [Group] = []
        /// What feeds every command of the group now read, and what feeds only this pipeline.
        var fed: [ClosedRange<Int>] = [], piped: [ClosedRange<Int>] = []
        var closed: ClosedRange<Int>?
        var isPiped = false
        /// `name=(` that is still open, and where its values start in the command's words.
        var array: (word: String, from: Int)?
        var i = 0

        func endWord() {
            guard hasWord else { return }
            if word.count == 1, word.first == Self.open || word.first == Self.close {
                // "{ rm -rf x; }" groups commands; "{a,b}" makes words.
                let opens = word.first == Self.open
                word = String.UnicodeScalarView()
                hasWord = false
                if opens { openGroup(isSubshell: false) } else { closeGroup() }
                return
            }
            let pieces = word.split(separator: Self.space, omittingEmptySubsequences: false).map(Self.text)
            var (words, isCut) = expanded(pieces.joined(separator: " "))
            if pieces.count > 1 {
                // "d=$x" at the start of a command takes the whole value in every shell.
                let isSet = words.first.flatMap(Self.assignment) != nil && command.words.allSatisfy { Self.assignment($0) != nil }
                if !isSet {
                    // The pieces first, so that a command or a verb in the value is still found where it would stand.
                    var cut: [String] = []
                    for piece in pieces where !piece.isEmpty {
                        let more = expanded(piece)
                        cut += more.words
                        isCut = isCut || more.isCut
                    }
                    words = cut + words
                }
                words.removeAll { $0.allSatisfy(\.isWhitespace) }
            }
            command.isCut = command.isCut || isCut
            word = String.UnicodeScalarView()
            hasWord = false
            switch redirect {
            // The word after `<<` only marks where the text ends, and the lines of that text are read as commands.
            case "<<": break
            case nil, "<<<": command.words += words
            default: command.files += words
            }
            redirect = nil
        }
        func endCommand(_ joint: Joint = .next) {
            endWord()
            // A list that a command cuts short holds nobody knows what.
            let cut = array.flatMap { Self.assignment($0.word) }?.name
            array = nil
            defer { if let cut { scope.variables[cut] = Self.unknown } }
            redirect = nil
            let isEmpty = command.words.isEmpty && command.files.isEmpty
            finish(command, joint, depth: depth, isGrouped: !groups.isEmpty)
            // Not `pipelines` after a pipe: a substitution in the command has taken numbers of its own since.
            var pipeline = command.pipeline
            if joint != .pipe {
                pipelines += 1
                pipeline = pipelines
                first = commands.count
                piped = []
            } else if isEmpty, let closed {
                piped.append(closed)
            }
            closed = nil
            isPiped = joint == .pipe
            command = Command(folder: scope.folder, pipeline: pipeline, fedBy: fed + piped)
        }
        func openGroup(isSubshell: Bool) {
            let input = isPiped && command.words.isEmpty ? [command.pipeline...command.pipeline] + piped : []
            endCommand()
            groups.append(Group(scope: isSubshell ? scope : nil, fed: fed, start: pipelines))
            fed = (fed + input).suffix(Self.mostFolders)
            command.fedBy = fed
        }
        func closeGroup() {
            endCommand()
            guard let group = groups.popLast() else { return }
            fed = group.fed
            closed = group.start...max(group.start, pipelines - 1)
            command.fedBy = fed
        }
        func append(_ value: String, splitting: Bool) {
            // Cut at its spaces, a list of values would no longer be one: `t=("a b" ~); rm -rf ${t[@]}`.
            if splitting, value.unicodeScalars.contains(Self.open), value.contains(where: \.isWhitespace) {
                word.append(contentsOf: Self.unknown.unicodeScalars)
                hasWord = true
                return
            }
            guard splitting, value.contains(where: \.isWhitespace) else {
                word.append(contentsOf: value.unicodeScalars)
                hasWord = hasWord || !value.isEmpty
                return
            }
            word.append(contentsOf: value.unicodeScalars.map { $0.properties.isWhitespace ? Self.space : $0 })
            hasWord = true
        }

        while i < s.count {
            let c = s[i]
            switch c {
            case "\\":
                if i + 1 < s.count, s[i + 1] != "\n" {
                    word.append(s[i + 1])
                    hasWord = true
                }
                i += 2
            case "'":
                let end = s[(i + 1)...].firstIndex(of: "'") ?? s.count
                if end == s.count { unbalanced = true }
                word.append(contentsOf: s[(i + 1)..<end])
                hasWord = true
                i = end + 1
            case "\"":
                let (text, next) = quoted(s, from: i + 1, depth: depth)
                append(text, splitting: false)
                hasWord = true
                i = next
            case "$":
                let (text, next) = dollar(s, at: i, depth: depth)
                append(text, splitting: true)
                i = next
            case "`":
                let next = backticks(s, from: i + 1, depth: depth)
                append(Self.unknown, splitting: false)
                i = next
            case "#" where comments && !hasWord:
                while i < s.count, s[i] != "\n" { i += 1 }
            case ";":
                endCommand()
                i += 1
            case "\n" where array != nil:
                endWord()
                i += 1
            case "\n":
                // A line that ends with `|` goes on in the next one.
                if !isPiped || hasWord || !command.words.isEmpty || !command.files.isEmpty { endCommand() }
                i += 1
                guard !here.isEmpty else { break }
                for text in here {
                    let closed = Self.lines(s, from: i, until: text)
                    if depth == 0, closed == nil { endsInText = true }
                    let (lines, next) = closed ?? (s[min(i, s.count)...], s.count)
                    let body = Self.text(lines), before = saved.count
                    take(body, for: text, depth: depth)
                    if depth == 0, saved.count > before { held.append((lines.startIndex..<lines.endIndex, body)) }
                    i = next
                }
                here = []
            case "&" where i + 1 < s.count && s[i + 1] == ">":
                endWord()
                redirect = ">"
                i += 2
                // "&>|" and "&>!" save over a file that is there.
                while i < s.count, ">|!".unicodeScalars.contains(s[i]) { i += 1 }
            case "&":
                let and = i + 1 < s.count && s[i + 1] == "&"
                endCommand(and ? .and : .next)
                i += and ? 2 : 1
            case "|":
                let twoLong = i + 1 < s.count && (s[i + 1] == "|" || s[i + 1] == "&")
                endCommand(twoLong && s[i + 1] == "|" ? .or : .pipe)
                i += twoLong ? 2 : 1
            case "<", ">":
                // "2>file": the number is not a word.
                if hasWord, String(word).allSatisfy(\.isNumber) {
                    word = String.UnicodeScalarView()
                    hasWord = false
                }
                endWord()
                if i + 1 < s.count, s[i + 1] == "(" {
                    let end = closing(s, from: i + 2)
                    nested(Self.text(s[min(i + 2, s.count)..<end]), depth: depth)
                    append(Self.unknown, splitting: false)
                    i = end + 1
                    break
                }
                var sign = ""
                while i < s.count, "<>&|-!".unicodeScalars.contains(s[i]), sign.count < 3 {
                    sign.unicodeScalars.append(s[i])
                    i += 1
                }
                if sign == "<<" || sign == "<<-", let found = Self.here(s, from: i, dropsTabs: sign == "<<-") {
                    here.append(found.text)
                    here[here.count - 1].pipeline = command.pipeline
                    here[here.count - 1].first = first
                    i = found.next
                    break
                }
                redirect = sign.hasPrefix("<<<") ? "<<<" : sign.hasPrefix("<<") ? "<<" : sign
                // Its lines are read as commands, where an apostrophe would hide the ones after it.
                if redirect == "<<" { unbalanced = true }
            case "(" where hasWord && word.last == "=" && redirect == nil && array == nil && Self.assignment(String(word)) != nil:
                // "t=(a b)": every value the name takes, like the ones of `for`.
                array = (String(word), command.words.count)
                word = String.UnicodeScalarView()
                hasWord = false
                i += 1
            case ")" where array != nil:
                endWord()
                if let open = array, let set = Self.assignment(open.word), open.from <= command.words.count {
                    var values = Array(command.words[open.from...])
                    command.words.removeSubrange(open.from...)
                    let before = scope.variables[set.name] ?? Self.unknown
                    if open.word.hasSuffix("+="), !before.isEmpty { values.insert(before, at: 0) }
                    command.words.append(set.name + "=" + Self.choices(values))
                }
                array = nil
                i += 1
            case "(":
                endWord()
                openGroup(isSubshell: true)
                i += 1
            case ")":
                endWord()
                // One `{` that was never closed must not keep the folder of the brackets around it.
                while let last = groups.last, last.scope == nil { groups.removeLast() }
                let before = groups.last?.scope
                closeGroup()
                if let before { scope = before }
                command.folder = scope.folder
                i += 1
            case "{", "}", ",":
                word.append(c == "{" ? Self.open : c == "}" ? Self.close : Self.comma)
                hasWord = true
                i += 1
            default:
                if !c.properties.isWhitespace {
                    word.append(c)
                    hasWord = true
                } else {
                    endWord()
                }
                i += 1
            }
        }
        endCommand()
    }

    // MARK: Text on the lines after `<<`

    /// The mark after `<<`, and where the line goes on; nil for one written in an unusual way.
    private static func here(_ s: [Unicode.Scalar], from start: Int, dropsTabs: Bool) -> (text: Here, next: Int)? {
        var i = start
        while i < s.count, s[i] == " " || s[i] == "\t" { i += 1 }
        let quote = i < s.count && "'\"\\".unicodeScalars.contains(s[i]) ? s[i] : nil
        if quote != nil { i += 1 }
        let from = i
        while i < s.count, inName(s[i]) || s[i] == "-" || s[i] == "." { i += 1 }
        let word = Array(s[from..<i])
        if let quote, quote != "\\" {
            guard i < s.count, s[i] == quote else { return nil }
            i += 1
        }
        guard !word.isEmpty, i == s.count || " \t\n;|&<>)".unicodeScalars.contains(s[i]) else { return nil }
        return (Here(word: word, isRaw: quote != nil, dropsTabs: dropsTabs), i)
    }

    /// The lines before the one that is only the mark, and where the text goes on after that one.
    private static func lines(_ s: [Unicode.Scalar], from start: Int, until here: Here) -> (body: ArraySlice<Unicode.Scalar>, next: Int)? {
        var i = start
        while i < s.count {
            let end = s[i...].firstIndex(of: "\n") ?? s.count
            let line = here.dropsTabs ? s[i..<end].drop { $0 == "\t" } : s[i..<end]
            if line.count == here.word.count, line.elementsEqual(here.word) { return (s[start..<i], min(end + 1, s.count)) }
            i = end + 1
        }
        return nil
    }

    /// The text runs when what it goes to can run it. Saved to a file, it waits for a command that names the file.
    private func take(_ body: String, for here: Here, depth: Int) {
        let readers = commands[min(here.first, commands.count)...].filter { $0.pipeline == here.pipeline }
        // The shell itself runs what is in `$(…)` there.
        if !here.isRaw { _ = quoted(Array(body.unicodeScalars.map { $0 == "\"" ? " " : $0 }) + ["\""], from: 0, depth: depth) }
        guard !readers.isEmpty, readers.allSatisfy({ $0.own.first.map(Self.name).map(Self.textTakers.contains) == true }) else {
            // The shell that writes the text takes the backslash off "\$HOME", and the one that runs it fills the name in.
            let code = here.isRaw ? body : body.replacingOccurrences(of: #"\\([$`\\])"#, with: "$1", options: .regularExpression)
            return elsewhere(isElsewhere || readers.last.map { Self.remote($0) != nil } == true) { nested(code, depth: depth) }
        }
        let files = readers.flatMap { $0.files + ($0.own.first.map(Self.name) == "tee" ? $0.own.dropFirst().filter { !$0.hasPrefix("-") } : []) }.map(Self.name)
        if files.contains(where: Self.startupFiles.contains) || saved.count + files.count >= Self.mostSaved { return nested(body, depth: depth) }
        // Shown rather than saved, it can still go to any shell: `sh -c "$(cat <<EOF …)"`.
        saved += (files.isEmpty ? [Self.unknown] : files).map { ($0, body) }
    }

    /// Reads the saved texts that a command runs, or could, one after the other since one may run the next.
    private func readSaved() {
        var i = 0
        while i < commands.count, !saved.isEmpty {
            let command = commands[i]
            i += 1
            guard let first = command.own.first.map(Self.name), !Self.onlyNames.contains(first) else { continue }
            let given = (command.words + command.files).map(Self.name)
            let runsAny = Self.scriptRunners.contains(first) || given.contains { Self.isInterpreter($0) || $0 != "." && Self.scriptRunners.contains($0) }
            let isHidden = runsAny && command.own.dropFirst().first { !$0.hasPrefix("-") }?.contains(Self.unknown) == true
            for file in saved where isHidden || runsAny && file.file.contains(Self.unknown)
                || given.contains(where: { $0 == file.file || ShellPath.isGlob($0) && ShellPath.matches(file.file, $0) }) {
                saved.removeAll { $0.file == file.file && $0.text == file.text }
                scope.folder = command.folder
                scope.otherFolders = command.otherFolders
                runTexts.append(file.text)
                let at = command.words.firstIndex { Self.name($0) == file.file }
                nested(file.text, depth: 0, arguments: at.map { Array(command.words[$0...].prefix(50)) })
            }
        }
    }

    private func elsewhere(_ value: Bool, _ read: () -> Void) {
        let before = isElsewhere
        isElsewhere = value
        read()
        isElsewhere = before
    }

    /// Text inside double quotes, from just after the opening one, and where it goes on after the closing one.
    private func quoted(_ s: [Unicode.Scalar], from start: Int, depth: Int) -> (String, Int) {
        var out = String.UnicodeScalarView()
        var i = start
        while i < s.count, s[i] != "\"" {
            if s[i] == "\\", i + 1 < s.count {
                if s[i + 1] != "\n" {
                    if !"$`\"\\".unicodeScalars.contains(s[i + 1]) { out.append("\\") }
                    out.append(s[i + 1])
                }
                i += 2
            } else if s[i] == "$" {
                let (text, next) = dollar(s, at: i, depth: depth, inQuotes: true)
                out.append(contentsOf: text.unicodeScalars)
                i = next
            } else if s[i] == "`" {
                i = backticks(s, from: i + 1, depth: depth)
                out.append(contentsOf: Self.unknown.unicodeScalars)
            } else {
                out.append(s[i])
                i += 1
            }
        }
        if i >= s.count { unbalanced = true }
        return (String(out), i + 1)
    }

    /// Where the text goes on after the closing backtick.
    private func backticks(_ s: [Unicode.Scalar], from start: Int, depth: Int) -> Int {
        var inner = String.UnicodeScalarView()
        var i = start
        while i < s.count, s[i] != "`" {
            if s[i] == "\\", i + 1 < s.count, "`$\\".unicodeScalars.contains(s[i + 1]) { i += 1 }
            inner.append(s[i])
            i += 1
        }
        if i >= s.count { unbalanced = true }
        nested(String(inner), depth: depth)
        return i + 1
    }

    /// What `$…` at `i` stands for, and where the text goes on.
    private func dollar(_ s: [Unicode.Scalar], at i: Int, depth: Int, inQuotes: Bool = false) -> (String, Int) {
        guard i + 1 < s.count else { return ("$", i + 1) }
        guard depth <= Self.deepest else {
            incomplete = true
            return (Self.unknown, s.count)
        }
        switch s[i + 1] {
        case "'" where !inQuotes: return escapes(s, from: i + 2)
        case "\"" where !inQuotes: return ("", i + 1)
        case "(":
            let end = closing(s, from: i + 2)
            let inner = Self.text(s[min(i + 2, s.count)..<end])
            // "$((1 + 2))" is a sum. "$((ls) 2>&1)" is not.
            if inner.hasPrefix("("), inner.hasSuffix(")") {
                _ = quoted(inner.unicodeScalars + ["\""], from: 0, depth: depth + 1)
                return ("1", end + 1)
            }
            nested(inner, depth: depth)
            return (output(of: inner.trimmingCharacters(in: .whitespacesAndNewlines)), end + 1)
        case "{":
            var end = i + 2, level = 1
            while end < s.count {
                if s[end] == "{" { level += 1 } else if s[end] == "}" { level -= 1 }
                if level == 0 { break }
                end += 1
            }
            if end >= s.count { unbalanced = true }
            return (parameter(Array(s[(i + 2)..<min(end, s.count)]), depth: depth), end + 1)
        case let c where Self.startsName(c):
            var end = i + 1
            while end < s.count, Self.inName(s[end]) { end += 1 }
            if let after = Self.zshSuffix(s, from: end) { return (Self.unknown, after) }
            return (charged(value(Self.text(s[(i + 1)..<end]))), end)
        case let c where ("0"..."9").contains(c) || "@*".unicodeScalars.contains(c):
            if let after = Self.zshSuffix(s, from: i + 2) { return (Self.unknown, after) }
            return (charged(value(String(Character(c)))), i + 2)
        case let c where "~=^".unicodeScalars.contains(c):
            // zsh: "$~x" reads the value as a pattern, "$=x" cuts it at its spaces and "$^x" joins every value.
            var at = i + 1
            while at < s.count, "~=^".unicodeScalars.contains(s[at]) { at += 1 }
            guard at < s.count, Self.inName(s[at]) || "{@*".unicodeScalars.contains(s[at]) else { return ("$", i + 1) }
            return (Self.unknown, dollar(s, at: at - 1, depth: depth, inQuotes: inQuotes).1)
        case let c where "$?#!-".unicodeScalars.contains(c): return ("1", i + 2)
        default: return ("$", i + 1)
        }
    }

    private static func startsName(_ c: Unicode.Scalar) -> Bool { c == "_" || ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
    private static func inName(_ c: Unicode.Scalar) -> Bool { startsName(c) || ("0"..."9").contains(c) }

    /// Where what zsh reads right after a name without braces ends, or nil when there is none: "$t[2]" is one value or a
    /// piece of it and "$d:h" the folder above, neither of which is told here.
    private static func zshSuffix(_ s: [Unicode.Scalar], from start: Int) -> Int? {
        var end = start
        if end < s.count, s[end] == "[" { end = (s[end...].firstIndex(of: "]") ?? s.count - 1) + 1 }
        while end + 1 < s.count, s[end] == ":", startsName(s[end + 1]) || s[end + 1] == "&" {
            let letters = end + 1
            end = letters
            while end < s.count, inName(s[end]) || s[end] == "&" { end += 1 }
            // ":s/old/new/" goes on to the end of the word.
            guard ["s", "gs"].contains(text(s[letters..<end])) else { continue }
            while end < s.count, !" \t\n\"';|&)".unicodeScalars.contains(s[end]) { end += 1 }
        }
        return end == start ? nil : end
    }

    /// What a few harmless commands print, so the paths made with them stay known.
    private func output(of command: String) -> String {
        if command.hasPrefix("mktemp") { return NSTemporaryDirectory() + "mktemp" }
        switch command {
        case "pwd": return scope.folder
        case "whoami", "id -un": return (home as NSString).lastPathComponent
        default: return Self.unknown
        }
    }

    /// The inside of `${…}`.
    private func parameter(_ s: [Unicode.Scalar], depth: Int) -> String {
        if s.first == "#" { return "1" }
        let name = Self.text(s.prefix { Self.inName($0) || $0 == "@" || $0 == "*" })
        let rest = s.dropFirst(name.unicodeScalars.count)
        guard !name.isEmpty else { return Self.unknown }
        guard let sign = rest.first else { return charged(value(name)) }
        // One value by its number is taken for any of them.
        if sign == "[" {
            // "[1,-3]" on a text is a piece of it, which can be the folder above.
            let isPlain = rest.dropFirst().dropLast().allSatisfy { ("0"..."9").contains($0) || $0 == "@" || $0 == "*" }
            return isPlain && rest.firstIndex(of: "]") == rest.indices.last ? charged(value(name)) : Self.unknown
        }
        if sign == "%" || sign == "#" { return trimmed(name, by: Array(rest), depth: depth) }
        guard let test = sign == ":" ? rest.dropFirst().first : sign, "-=+?".unicodeScalars.contains(test) else { return Self.unknown }
        let other = quoted(Array(rest.dropFirst(sign == ":" ? 2 : 1)) + ["\""], from: 0, depth: depth + 1).0
        let known = value(name)
        // With the colon an empty value counts as none.
        let set = known.flatMap { sign == ":" && $0.isEmpty ? nil : $0 }
        if test == "?" { return charged(set) }
        // A name not given in this text may be set outside it, so it stands for its value and for the other text.
        guard let known, !known.contains(Self.unknown) else { return charged(Self.choices([Self.unknown, other])) }
        if test == "+" { return set == nil ? "" : other }
        return charged(set ?? other)
    }

    /// `${name%pattern}` and `${name#pattern}`: the value without its end or its start, when both can be told.
    private func trimmed(_ name: String, by rest: [Unicode.Scalar], depth: Int) -> String {
        let sign = rest[0], isLongest = rest.count > 1 && rest[1] == sign
        let written = rest.dropFirst(isLongest ? 2 : 1)
        // A pattern with quotes, `~` or `[:alpha:]` in it is not read here, nor one with zsh's `<->`, `|`, `^` or `#`.
        guard let value = value(name), value.utf8.count <= 256, written.count <= 64, !written.contains(where: { "'\"\\~(:<>|^#".unicodeScalars.contains($0) }) else { return Self.unknown }
        let pattern = quoted(Array(written) + ["\""], from: 0, depth: depth + 1).0
        guard !(value + pattern).unicodeScalars.contains(where: { [Self.open, Self.close, Self.comma].contains($0) }),
              !(value + pattern).contains(Self.unknown), pattern.count <= 64 else { return Self.unknown }
        // Every cut is tried against the pattern, which costs more than the text is long.
        budget -= value.utf8.count * 16
        let text = Array(value)
        let rising = Array(0...text.count)
        for cut in isLongest == (sign == "%") ? rising : rising.reversed() {
            let piece = String(sign == "%" ? text[cut...] : text[..<cut])
            guard piece == pattern || ShellPath.isGlob(pattern) && ShellPath.matches(piece, pattern) else { continue }
            return charged(String(sign == "%" ? text[..<cut] : text[cut...]))
        }
        return charged(value)
    }

    /// Text put in by the shell counts like text that was written: "a=$a$a" a few dozen times would fill the memory.
    private func charged(_ text: String?) -> String {
        guard let text else { return Self.unknown }
        budget -= text.utf8.count
        guard budget > 0 else {
            incomplete = true
            return Self.unknown
        }
        return text
    }

    private func value(_ name: String) -> String? {
        if let known = scope.variables[name] { return known }
        switch name {
        case "HOME": return home
        case "PWD": return scope.folder
        case "USER", "LOGNAME": return (home as NSString).lastPathComponent
        case "TMPDIR": return NSTemporaryDirectory()
        case "IFS": return " "
        case "RANDOM", "SECONDS", "UID", "EUID", "LINENO": return "1"
        case "@", "*": return scope.arguments.isEmpty ? nil : scope.arguments.dropFirst().joined(separator: " ")
        default:
            guard let n = Int(name), scope.arguments.indices.contains(n) else { return nil }
            return scope.arguments[n]
        }
    }

    /// `$'…'`, where `\x72` is "r".
    private func escapes(_ s: [Unicode.Scalar], from start: Int) -> (String, Int) {
        var out = String.UnicodeScalarView()
        var i = start
        func number(_ digits: Int, radix: Int, from at: Int) {
            var end = at
            while end < s.count, end - at < digits, Int(String(Character(s[end])), radix: radix) != nil { end += 1 }
            if let code = UInt32(Self.text(s[at..<end]), radix: radix), let scalar = Unicode.Scalar(code) { out.append(scalar) }
            i = end
        }
        while i < s.count, s[i] != "'" {
            guard s[i] == "\\", i + 1 < s.count else {
                out.append(s[i])
                i += 1
                continue
            }
            switch s[i + 1] {
            case "x": number(2, radix: 16, from: i + 2)
            case "u": number(4, radix: 16, from: i + 2)
            case "U": number(8, radix: 16, from: i + 2)
            case "0"..."7": number(3, radix: 8, from: i + 1)
            case "n", "t", "r":
                out.append(s[i + 1] == "n" ? "\n" : " ")
                i += 2
            default:
                out.append(s[i + 1])
                i += 2
            }
        }
        if i >= s.count { unbalanced = true }
        return (String(out), i + 1)
    }

    /// The `)` that ends what starts at `start`; the end of the text when there is none.
    private func closing(_ s: [Unicode.Scalar], from start: Int) -> Int {
        var level = 1, i = start
        var quote: Unicode.Scalar?
        var here: [Here] = []
        while i < s.count {
            let c = s[i]
            if c == "\\", quote != "'" {
                i += 2
                continue
            }
            if quote == nil, c == "<", i + 1 < s.count, s[i + 1] == "<" {
                let dropsTabs = i + 2 < s.count && s[i + 2] == "-"
                let isWord = i + 2 < s.count && s[i + 2] == "<"
                if !isWord, let found = Self.here(s, from: i + (dropsTabs ? 3 : 2), dropsTabs: dropsTabs) {
                    here.append(found.text)
                    i = found.next
                } else {
                    i += isWord ? 3 : 2
                }
                continue
            }
            if quote == nil, c == "\n", !here.isEmpty {
                // Quotes and brackets in those lines belong to the text.
                i += 1
                for text in here { i = Self.lines(s, from: i, until: text)?.next ?? i }
                here = []
                continue
            }
            if let open = quote {
                if c == open { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "(" {
                level += 1
            } else if c == ")" {
                level -= 1
                if level == 0 { return i }
            }
            i += 1
        }
        unbalanced = true
        return s.count
    }

    /// Commands inside the text, which change nothing for what comes after them.
    private func nested(_ text: String, depth: Int, arguments: [String]? = nil) {
        let before = scope
        if let arguments { scope.arguments = arguments }
        read(text, depth: depth + 1)
        scope = before
    }

    // MARK: Words

    /// A whole word: braces made into several, then `~` made into the home folder. `isCut`: they would make too many, so
    /// some are left as written.
    private func expanded(_ word: String) -> (words: [String], isCut: Bool) {
        var words = [word]
        var rounds = 0
        var isCut = false
        // Each round takes the innermost pair of the first word that has one. A very long word, such as packed JSON, is left as it is.
        while rounds < Self.mostRounds, word.utf16.count < 4_000, let at = words.firstIndex(where: { $0.unicodeScalars.contains(Self.close) }) {
            rounds += 1
            let s = Array(words[at].unicodeScalars)
            guard let end = s.firstIndex(of: Self.close) else { break }
            guard let start = s[..<end].lastIndex(of: Self.open) else {
                words[at] = Self.text(s[..<end]) + "}" + Self.text(s[(end + 1)...])
                continue
            }
            let before = Self.text(s[..<start]), after = Self.text(s[(end + 1)...])
            let choices = s[(start + 1)..<end].split(separator: Self.comma, omittingEmptySubsequences: false).map(Self.text)
            let cost = choices.count * (before.utf8.count + after.utf8.count)
            guard words.count + choices.count < Self.mostChoices, cost < budget else {
                isCut = true
                break
            }
            budget -= cost
            words.replaceSubrange(at...at, with: choices.count > 1 ? choices.map { before + $0 + after } : [before + "{" + choices.joined() + "}" + after])
        }
        // Braces still closed here were never made into words, so the words they stand for were not looked at.
        if words.contains(where: { word in
            guard let end = word.unicodeScalars.firstIndex(of: Self.close) else { return false }
            return word.unicodeScalars[..<end].contains(Self.open)
        }) { isCut = true }
        return (words.map { word in
            tilde(Self.text(word.unicodeScalars.map { $0 == Self.open ? "{" : $0 == Self.close ? "}" : $0 == Self.comma ? "," : $0 }))
        }, isCut)
    }

    /// Several values of one name, as if they had been written in braces.
    private static func choices(_ values: [String]) -> String {
        guard values.count > 1 else { return values.first ?? "" }
        let marks = [open, comma, close].map { String(Character($0)) }
        return marks[0] + values.joined(separator: marks[1]) + marks[2]
    }

    private static func text<S: Sequence>(_ s: S) -> String where S.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: s)
        return String(view)
    }

    private func tilde(_ word: String) -> String {
        if word.hasPrefix("~") {
            let user = word.dropFirst().prefix { $0 != "/" }
            let rest = word.dropFirst(1 + user.count)
            return (user.isEmpty ? home : user == "+" ? scope.folder : user == "-" ? Self.unknown : "/Users/" + user) + rest
        }
        // `--dir=~/x` and `X=~` too.
        guard let equals = word.firstIndex(of: "="), word[word.index(after: equals)...].hasPrefix("~") else { return word }
        return word[...equals] + tilde(String(word[word.index(after: equals)...]))
    }

    // MARK: Commands

    /// Takes a whole command in: what it changes for the ones after it, and the commands inside it.
    private func finish(_ read: Command, _ joint: Joint, depth: Int, isGrouped: Bool) {
        guard !read.words.isEmpty || !read.files.isEmpty else { return }
        let wasConditional = scope.isConditional
        scope.isConditional = joint == .and || joint == .or
        var command = read
        command.isPrinted = printing
        command.isElsewhere = isElsewhere
        command.folder = scope.folder
        command.otherFolders = scope.otherFolders + (scope.isFallback ? scope.leftFolders : [])
        // "cd x || exit": what comes later runs only in x.
        if scope.isFallback, let first = read.words.first, ["exit", "return"].contains(first) { scope.leftFolders = [] }
        scope.isFallback = joint == .or
        defer {
            if joint == .next || joint == .pipe {
                for folder in scope.leftFolders where !scope.folders.contains(folder) && scope.otherFolders.count < Self.mostFolders {
                    scope.otherFolders.append(folder)
                }
                scope.leftFolders = []
            }
        }
        var words = command.words[...]
        var used: Set<String> = []
        var sets: [(name: String, value: String)] = []
        while let first = words.first {
            if Self.reserved.contains(first) {
                if Self.openers.contains(first) { scope.nesting += 1 } else if Self.closers.contains(first) { scope.nesting = max(0, scope.nesting - 1) }
                words = words.dropFirst()
            } else if let set = Self.assignment(first) {
                // "x+=ments" adds to what the name held.
                let adds = first.dropLast(set.value.count + 1).hasSuffix("+")
                sets.append((set.name, adds ? (scope.variables[set.name] ?? Self.unknown) + set.value : set.value))
                words = words.dropFirst()
            } else if let alias = scope.aliases[first], !used.contains(first) {
                used.insert(first)
                words = charged(alias).split(whereSeparator: \.isWhitespace).map(String.init) + words.dropFirst()
            } else {
                break
            }
        }
        command.words = Array(words)
        // In a pipe, a function, a branch, after `&&` or before a command of its own ("d=x true"), the name may keep what it had.
        let isSure = joint != .pipe && !isGrouped && scope.nesting == 0 && !wasConditional
        for set in sets { assign(set.name, set.value, isSure: isSure && words.isEmpty) }
        guard let first = command.words.first else {
            if !command.files.isEmpty { commands.append(command) }
            return
        }
        let rest = Array(command.words.dropFirst())
        switch Self.name(first) {
        case "for", "select":
            // Every value the name takes, as if they had been written in braces.
            guard let name = rest.first else { break }
            let values = rest.dropFirst(rest.count > 1 && rest[1] == "in" ? 2 : 1)
            scope.variables[name] = values.isEmpty ? Self.unknown : Self.choices(Array(values))
            scope.nesting += 1
        case "read", "unset", "mapfile", "readarray":
            for name in rest where !name.hasPrefix("-") { scope.variables[name] = Self.unknown }
        case "export", "local", "declare", "typeset", "readonly":
            for case let set? in rest.map(Self.assignment) { assign(set.name, set.value, isSure: isSure) }
        case "alias":
            for word in rest {
                guard let equals = word.firstIndex(of: "=") else { continue }
                scope.aliases[String(word[..<equals])] = String(word[word.index(after: equals)...])
            }
        case "cd", "pushd", "chdir":
            let target = rest.first { !$0.hasPrefix("-") || $0 == "-" }
            func reached(from folder: String) -> String {
                guard let target else { return home }
                // A name that is not set makes `cd` go home, so only what follows the unknown part is kept.
                let known = target == "-" ? Self.unknown : target
                let path = known.hasPrefix(Self.unknown) ? String(ShellPath.absolute(known, in: "/").dropFirst()) : ShellPath.absolute(known, in: folder)
                // macOS opens no path longer than this.
                return path.utf8.count > 1_024 ? Self.unknown : charged(path)
            }
            if !scope.stopsOnError { scope.leftFolders += scope.folders }
            scope.otherFolders = scope.otherFolders.map(reached)
            scope.folder = reached(from: scope.folder)
        case "popd":
            scope.folder = Self.unknown
        case "set":
            if let flags = rest.first, flags.hasPrefix("-"), flags.contains("e") { scope.stopsOnError = true }
        case "ln":
            let paths = rest.filter { !$0.hasPrefix("-") }
            guard rest.contains(where: { $0.hasPrefix("-") && ($0.contains("s") || $0 == "--symbolic") }), let target = paths.first, links.count < Self.mostFolders else { break }
            let to = ShellPath.absolute(target, in: scope.folder), at = ShellPath.absolute(paths.count > 1 ? paths[1] : ".", in: scope.folder)
            // In a folder the link takes the target's name, and nobody here knows whether `at` is one.
            links += (paths.count > 1 ? [(at, to)] : []) + [(at + "/" + (to as NSString).lastPathComponent, to)]
        default:
            break
        }
        commands.append(command)
        inside(command, depth: depth)
    }

    /// `isSure`: nothing can keep it from running, so the value from before is gone. Otherwise the name stands for both.
    private func assign(_ name: String, _ value: String, isSure: Bool) {
        guard !isSure, let before = scope.variables[name], before != value else {
            scope.variables[name] = value
            return
        }
        scope.variables[name] = before.utf8.count + value.utf8.count > 4_096 ? Self.unknown : Self.choices([before, value])
    }

    /// Code handed on as text.
    private func inside(_ command: Command, depth: Int) {
        let words = command.words
        // A quoted string where a command belongs: os.system("…") in a script given as text.
        if let first = words.first, first.contains(where: \.isWhitespace) { nested(first, depth: depth) }
        if let at = words.firstIndex(where: { Self.printers.contains(Self.name($0)) }) {
            let before = printing
            printing = true
            nested(words[(at + 1)...].joined(separator: " "), depth: depth)
            printing = before
        } else if let at = words.firstIndex(where: { Self.shells.contains(Self.name($0)) }) {
            let given = Array(words[(at + 1)...]), away = Self.remote(command)
            if Self.name(words[at]) == "eval" { return nested(given.joined(separator: " "), depth: depth) }
            for (n, word) in given.enumerated() {
                let isCode = n > 0 && given[n - 1].hasPrefix("-") && given[n - 1].hasSuffix("c")
                guard isCode || word.contains(where: \.isWhitespace) else { continue }
                elsewhere(isElsewhere || away.map { at + 1 + n >= $0 } == true) {
                    nested(word, depth: depth, arguments: Array(given[(n + 1)...].prefix(50)))
                }
            }
        } else if let at = words.firstIndex(where: { Self.isInterpreter(Self.name($0)) }) {
            for code in words[(at + 1)...] {
                let texts = Self.strings(in: code)
                for text in texts where text.contains(where: \.isWhitespace) { nested(text, depth: depth) }
                // subprocess.run(["rm", "-rf", "…"])
                if texts.count > 1 { nested(texts.map { "\"\($0)\"" }.joined(separator: " "), depth: depth) }
            }
        }
    }

    /// Where in `words` the command begins that `ssh` runs on another machine or `docker exec` in a container; nil when all
    /// of it is about this Mac.
    static func remote(_ command: Command) -> Int? {
        let own = Array(command.own), skipped = command.words.count - own.count
        guard let first = own.first.map(name) else { return nil }
        switch first {
        case "ssh":
            var i = 1
            while i < own.count, own[i].hasPrefix("-") { i += sshFlagsWithValue.contains(own[i]) ? 2 : 1 }
            guard i < own.count, !isThisMac(own[i]) else { return nil }
            return skipped + i + 1
        case "docker", "podman", "nerdctl", "docker-compose", "kubectl":
            guard let verb = own.prefix(8).firstIndex(where: { $0 == "exec" || $0 == "run" }) else { return nil }
            // With a folder of this Mac in it, the container can delete that.
            let seesFiles = own[verb] == "run" && own.contains { word in
                ["-v", "--volume", "--volumes", "--mount", "--privileged", "--pid"].contains { word == $0 || word.hasPrefix($0 + "=") } || word.hasPrefix("-v")
            }
            return seesFiles ? nil : skipped + verb + 1
        case "vagrant": return own.count > 1 && own[1] == "ssh" ? skipped + 2 : nil
        default: return nil
        }
    }

    private static let sshFlagsWithValue: Set<String> = ["-b", "-c", "-D", "-E", "-e", "-F", "-I", "-i", "-J", "-L", "-l", "-m", "-O", "-o", "-p", "-Q", "-R", "-S", "-W", "-w"]
    private static let ownNames: Set<String> = {
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count - 1)
        return ["localhost", "127.0.0.1", "::1", "0.0.0.0", name.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }.lowercased()]
    }()

    private static func isThisMac(_ host: String) -> Bool {
        let name = (host.split(separator: "@").last.map(String.init) ?? host).lowercased()
        return name.contains(unknown) || ownNames.contains(name) || ownNames.contains(name + ".local")
    }

    /// The quoted strings in a piece of code, in any of the usual scripting languages.
    static func strings(in code: String) -> [String] {
        var found: [String] = []
        var text = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var escaped = false
        for c in code.unicodeScalars {
            if let open = quote {
                if escaped {
                    text.append(c)
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == open {
                    found.append(String(text))
                    quote = nil
                } else {
                    text.append(c)
                }
            } else if c == "\"" || c == "'" {
                quote = c
                text = String.UnicodeScalarView()
            }
        }
        if quote != nil { found.append(String(text)) }
        return found.filter { !$0.isEmpty }
    }
}

/// Paths as the shell would take them, worked out from their text alone.
enum ShellPath {
    /// `word` as a full path without "." and "..", for a command that runs in `folder`.
    static func absolute(_ word: String, in folder: String) -> String {
        let whole = word.hasPrefix("/") ? word : folder + "/" + word
        var parts: [Substring] = []
        for part in whole.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty, parts != [Substring(ShellReader.unknown)] { parts.removeLast() }
            default: parts.append(part)
            }
        }
        // The same places by their other names.
        if parts.count > 3, parts.prefix(3).map({ $0.lowercased() }) == ["system", "volumes", "data"] { parts.removeFirst(3) }
        if parts.count > 1, parts[0].lowercased() == "private", ["tmp", "var", "etc"].contains(parts[1].lowercased()) { parts.removeFirst() }
        let path = parts.joined(separator: "/")
        return whole.hasPrefix(ShellReader.unknown) ? path : "/" + path
    }

    static func isGlob(_ part: String) -> Bool { part.contains { "*?[".contains($0) } }

    /// Whether a file name fits a pattern with `*`, `?` and `[…]`. Never slower than the two lengths multiplied, whatever the pattern.
    static func matches(_ name: String, _ pattern: String) -> Bool {
        let n = Array(name), p = Array(pattern)
        /// How many characters of the pattern the character `c` uses up at `i`, or nil when it does not fit.
        func step(_ i: Int, _ c: Character) -> Int? {
            guard i < p.count else { return nil }
            if p[i] == "?" { return 1 }
            guard p[i] == "[", let end = p[(i + 1)...].dropFirst().firstIndex(of: "]") else { return p[i] == c ? 1 : nil }
            var set = Array(p[(i + 1)..<end])
            let not = set.first == "^" || set.first == "!"
            if not { set.removeFirst() }
            let has = set.contains(c) || set.indices.dropFirst().dropLast().contains { set[$0] == "-" && set[$0 - 1] <= c && c <= set[$0 + 1] }
            return has != not ? end - i + 1 : nil
        }
        var i = 0, j = 0
        var star: (pattern: Int, name: Int)?
        while j < n.count {
            if i < p.count, p[i] == "*" {
                star = (i, j)
                i += 1
            } else if let used = step(i, n[j]) {
                i += used
                j += 1
            } else if let last = star {
                star = (last.pattern, last.name + 1)
                i = last.pattern + 1
                j = last.name + 1
            } else {
                return false
            }
        }
        while i < p.count, p[i] == "*" { i += 1 }
        return i == p.count
    }
}
