import Foundation
import Testing
@testable import Glide

/// Every key here is made up.
struct RedactTests {
    @Test(arguments: [
        ("error: invalid x-api-key sk-ant-api03-abcDEF123456_ghiJKL-789", "error: invalid x-api-key [key]"),
        ("using AIzaSyA1234567890abcdefghijklmnopqrstu now", "using [key] now"),
        ("AKIAABCDEFGHIJKLMNOP rejected", "[key] rejected"),
        ("ghp_abcdefghijklmnopqrstuvwxyz0123456789", "[key]"), ("github_pat_11ABCDEFG0abcdefghijkl_mnop", "[key]"),
        ("jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abcDEF123 end", "jwt [key] end"),
        ("Authorization: Bearer abc.def.ghi", "Authorization: Bearer [key]"), ("sent bearer 0a1b2c3d4e5f6a7b", "sent bearer [key]"),
        (#"{"access_token":"abcdefgh","user":"me"}"#, #"{"access_token":"[key]","user":"me"}"#),
        ("GET https://a.example/x?api_key=abcd1234&page=2", "GET https://a.example/x?api_key=[key]&page=2"),
        ("ANTHROPIC_API_KEY=abcdefgh", "ANTHROPIC_API_KEY=[key]"), ("my password is hunter2", "my password is [key]"),
        ("Password: hunter22", "Password: [key]"), ("git clone https://me:pa55@git.example/x.git", "git clone https://[key]@git.example/x.git"),
        ("PGPASSWORD=correcthorse", "PGPASSWORD=[key]"), (#"userPassword: "abcdefgh""#, #"userPassword: "[key]""#),
        (#"password="correct horse battery" ok"#, #"password="[key]" ok"#), ("mysql --password hunter2 -h db", "mysql --password [key] -h db"),
        (#"mysql --password "correct horse battery""#, #"mysql --password "[key]""#), ("docker login --password 'hunter22secret'", "docker login --password '[key]'"),
        (#"the password is "correct horse battery" ok"#, #"the password is "[key]" ok"#), ("PASSWORD=abcd,efgh", "PASSWORD=[key]"),
        ("sk_live_abcdefghij0123456789", "[key]"), ("ya29.a0AfH6SMBabcdefghij0123456789", "[key]"),
        ("glpat-abcdefghij0123456789", "[key]"), ("npm_abcdefghij0123456789abcdefghij012345", "[key]"),
        ("-----BEGIN RSA PRIVATE KEY-----\nMIIEow\nabc\n-----END RSA PRIVATE KEY-----", "[key]"),
    ])
    func secretsAreTakenOut(text: String, clean: String) {
        #expect(Redact.clean(text) == clean)
        #expect(Redact.clean(clean) == clean)
    }

    @Test(arguments: [
        "Send Priya the notes and say the key is under the mat.", "The password is incorrect. Token: expired.", "max_tokens=4096, 12 tokens used", "npm_package_devDependencies_typescript failed",
        "Open https://example.com:8080/a@b?page=2", "The bearer of good news", "Ask for a task-based skill review at 10:30", "",
    ])
    func ordinaryTextIsUnchanged(text: String) {
        #expect(Redact.clean(text) == text)
    }

    @Test(arguments: [
        ("use this 3f9a1c7be2048d56a7f0c3e9b81d24653f9a1c7be2048d56a7f0c3e9b81d2465 for the api", "use this [key] for the api"),
        ("here: 3f9a1c7be2048d56a7f0c3e9b81d2465.", "here: [key]."), ("it is qT7vR2mXk9LpZ4wNc8YhB3sD now", "it is [key] now"),
        ("sign in with me@site.example use password: Maple@Tree and go", "sign in with me@site.example use password: [key] and go"),
        ("use password: sunflower", "use password: [key]"), ("Password: Maple@Tree", "Password: [key]"),
        ("change the password to Maple2Tree, then save", "change the password to [key], then save"),
        ("the password for the wifi is Maple2Tree", "the password for the wifi is [key]"),
        ("id me@site.example password Maple@123", "id me@site.example password [key]"), ("user: me pass: Maple@123", "user: me pass: [key]"),
        ("the password is: Maple@Tree", "the password is: [key]"), ("the password is - Maple2Tree", "the password is - [key]"),
        (#"{"url":"https://a.example","k":"qT7vR2mXk9LpZ4wNc8YhB3sD"}"#, #"{"url":"https://a.example","k":"[key]"}"#),
        ("Set my wifi password to Maple2Tree", "Set my wifi password to [key]"), ("the password was changed to Maple2Tree", "the password was changed to [key]"),
        ("change the password for the wifi to Maple2Tree", "change the password for the wifi to [key]"), ("password Office365!x", "password [key]"),
        ("reset the password to Office365!x", "reset the password to [key]"), ("the password is Office365", "the password is [key]"),
        ("guest pass: Maple@123", "guest pass: [key]"),
        ("hf_" + "abcdefghijklmnopqrstuvwxyzabcdefgh", "[key]"), ("https://hooks.slack.com/services/T000/B000/abcdefghijklmnopqrstuvwx", "https://hooks.slack.com/services/[key]"),
    ])
    func aBareKeyAndAPasswordInAnyWordingAreTakenOut(text: String, clean: String) {
        #expect(Redact.clean(text) == clean)
        #expect(Redact.clean(clean) == clean)
    }

    @Test(arguments: [
        "Open AcmeSalesSearch2026FinalV2 and Q3-Sales-Report-Final-V2-2026-December", "chat 0B8F2C61-9D3E-4A7B-8C15-2E6F7A9B0C1D was saved",
        "Read ~/Work/3f9a1c7be2048d56a7f0c3e9b81d2465/notes.txt", "Open https://notes.example/Plan-3f9a1c7be2048d56a7f0c3e9b81d2465?v=2",
        "commit 3f9a1c7be2048d56a7f0c3e9b81d24653f9a1c7b", "sha256:3f9a1c7be2048d56a7f0c3e9b81d24653f9a1c7be2048d56a7f0c3e9b81d2465",
        "claude-haiku-4-5-20251001 and freeze-20260102-030405.zip", "NSCompoundPredicate andPredicateWithSubpredicates",
        "Reset the password for me@site.example", "Use the password: from the Keychain", "The password must have 8 characters", "Password: required",
        "The password manager is open", "my password is wrong!", "Tests pass: 1204", "Password: 8-16 characters",
        "Save the password to 1Password", "move the password to LastPass", "Set up LastPass and move the password to Vault2",
        "Update the password to 1Password.", "Forgot password Office365", "Boarding pass: BA2490", "ski pass: AB1234", "Day pass: AB1234",
        "Enter password: then press Return", "git checkout 3f9a1c7be2048d56a7f0c3e9b81d24653f9a1c7b", "Call +91 98765 43210",
    ])
    func namesPathsAndIdsAreNoKeys(text: String) {
        #expect(Redact.clean(text) == text)
    }

    @Test func aChatIsSavedWithoutItsPasswords() throws {
        let home = TestSetup.workdir(), folder = home.appendingPathComponent("chats")
        var turn = ChatLog.Turn(request: "use password: Maple@Tree", spoken: false)
        turn.steps = [ChatLog.Step(text: "I used password: Maple@Tree", said: true)]
        turn.outcome = .replied("Signed in, the password is Maple@Tree")
        #expect(PastChats.add([turn], in: folder))
        let saved = try #require(PastChats.load(in: folder).first?.turns.first)
        #expect(saved.request == "use password: [key]" && saved.steps[0].text == "I used password: [key]")
        #expect(saved.outcome == .replied("Signed in, the password is [key]"))
    }

    @Test func oldActivityIsCleanedOnceAndKeepsEverythingElse() async throws {
        let home = TestSetup.workdir(), fm = FileManager.default, chats = home.appendingPathComponent("chats")
        try fm.createDirectory(at: chats, withIntermediateDirectories: true)
        let journal = home.appendingPathComponent("journal.jsonl"), chat = chats.appendingPathComponent("0001.json")
        let current = home.appendingPathComponent("chat.json")
        let plain = #"{"at":"2026-12-29T10:00:00Z","seconds":1.5,"request":"open notes"}"#
        try (plain + "\n" + #"{"request":"use password: Maple@Tree","seconds":3}"# + "\nnot json\n").write(to: journal, atomically: true, encoding: .utf8)
        let turns = #"[{"request":"use password: Maple@Tree","spoken":false,"steps":[],"outcome":{"replied":{"_0":"Done"}},"files":["/tmp/use password: Maple@Tree"],"later":true}]"#
        try turns.write(to: chat, atomically: true, encoding: .utf8)
        try turns.write(to: current, atomically: true, encoding: .utf8)
        try "- the password is Maple@Tree\n".write(to: home.appendingPathComponent("playbook.md"), atomically: true, encoding: .utf8)
        let defaults = TestSetup.defaults()
        SecretsCleanup.runOnce(in: home, defaults: defaults)

        let lines = try String(contentsOf: journal, encoding: .utf8).components(separatedBy: "\n")
        #expect(lines == [plain, #"{"request":"use password: [key]","seconds":3}"#, "not json", ""])
        #expect(try String(contentsOf: home.appendingPathComponent("playbook.md"), encoding: .utf8) == "- the password is [key]\n")
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: chat)) as? [[String: Any]]).first
        #expect(saved?["request"] as? String == "use password: [key]" && saved?["later"] as? Bool == true)
        #expect(saved?["files"] as? [String] == ["/tmp/use password: Maple@Tree"], "a path still has to lead to its file")
        #expect(try fm.attributesOfItem(atPath: journal.path)[.posixPermissions] as? Int == 0o600)

        let log = await MainActor.run { ChatLog(file: current) }
        #expect(await TestSetup.until(5) { (try? String(contentsOf: current, encoding: .utf8))?.contains(#""request":"use password: [key]""#) == true })
        #expect(await MainActor.run { log.turns.first?.request } == "use password: Maple@Tree", "whole until Glide closes")

        try "- the password is Maple@Tree\n".write(to: home.appendingPathComponent("playbook.md"), atomically: true, encoding: .utf8)
        SecretsCleanup.runOnce(in: home, defaults: defaults)
        #expect(try String(contentsOf: home.appendingPathComponent("playbook.md"), encoding: .utf8).contains("Maple"), "once only")
    }

    @Test func whatIsCleanedIsFirstCopiedAndTheCopyGoesAfterAWeek() throws {
        let home = TestSetup.workdir(), fm = FileManager.default, chats = home.appendingPathComponent("chats")
        try fm.createDirectory(at: chats, withIntermediateDirectories: true)
        let journal = #"{"request":"use password: Maple@Tree"}"# + "\n", chat = #"[{"request":"use password: Maple@Tree"}]"#
        let name = "1700000000000-\(UUID().uuidString).json"
        try journal.write(to: home.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        try chat.write(to: chats.appendingPathComponent(name), atomically: true, encoding: .utf8)
        try "- Use the File menu\n".write(to: home.appendingPathComponent("playbook.md"), atomically: true, encoding: .utf8)
        let start = Date(timeIntervalSince1970: 1_800_000_000), defaults = TestSetup.defaults()
        SecretsCleanup.runOnce(in: home, defaults: defaults, at: start)

        let backup = home.appendingPathComponent("cleanup-backup/1800000000000")
        #expect(try String(contentsOf: backup.appendingPathComponent("journal.jsonl"), encoding: .utf8) == journal)
        #expect(try String(contentsOf: backup.appendingPathComponent("chats/\(name)"), encoding: .utf8) == chat)
        #expect(!fm.fileExists(atPath: backup.appendingPathComponent("playbook.md").path), "nothing in it was changed")
        func mode(_ url: URL) throws -> Int? { try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        for folder in [backup.deletingLastPathComponent(), backup, backup.appendingPathComponent("chats")] { #expect(try mode(folder) == 0o700) }
        for file in ["journal.jsonl", "chats/\(name)"] { #expect(try mode(backup.appendingPathComponent(file)) == 0o600) }

        PastChats.remove(name, in: chats)
        #expect(!fm.fileExists(atPath: backup.appendingPathComponent("chats/\(name)").path), "a deleted chat leaves no copy")

        SecretsCleanup.runOnce(in: home, defaults: defaults, at: start.addingTimeInterval(7 * 86400 - 1))
        #expect(fm.fileExists(atPath: backup.path))
        SecretsCleanup.runOnce(in: home, defaults: defaults, at: start.addingTimeInterval(7 * 86400))
        #expect(!fm.fileExists(atPath: backup.path))
    }

    @Test func nothingIsCleanedWhenItCannotBeCopiedFirst() throws {
        let home = TestSetup.workdir(), journal = home.appendingPathComponent("journal.jsonl")
        try #"{"request":"use password: Maple@Tree"}"#.write(to: journal, atomically: true, encoding: .utf8)
        try Data().write(to: home.appendingPathComponent("cleanup-backup"))
        #expect(!SecretsCleanup.run(in: home))
        #expect(try String(contentsOf: journal, encoding: .utf8).contains("Maple"))
    }

    @Test func cleaningKeepsTheIdsOfSteps() throws {
        let home = TestSetup.workdir(), folder = home.appendingPathComponent("chats")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = "toolu_01qT7vR2mXk9LpZ4wNc8YhB3sD", chat = folder.appendingPathComponent("0001.json")
        #expect(Redact.clean(id) != id)
        try #"[{"request":"use password: Maple@Tree","steps":[{"id":"\#(id)","text":"Looked","said":false}]}]"#.write(to: chat, atomically: true, encoding: .utf8)
        #expect(SecretsCleanup.run(in: home))
        let saved = try String(contentsOf: chat, encoding: .utf8)
        #expect(saved.contains(id) && !saved.contains("Maple"))
    }

    @Test func theJournalWaitsWhileItsFileIsCleaned() async throws {
        let mark = UUID().uuidString, url = Journal.home.appendingPathComponent("journal.jsonl")
        func isWritten() -> Bool { (try? String(contentsOf: url, encoding: .utf8))?.contains(mark) == true }
        var early = true
        #expect(Journal.withReviewLock(in: TestSetup.workdir()) {
            Thread.detachNewThread {
                let journal = Journal()
                journal.request("\(mark) open notes")
                journal.end("finished", "")
            }
            Thread.sleep(forTimeInterval: 0.5)
            early = isWritten()
        })
        #expect(!early)
        #expect(await TestSetup.until(5) { isWritten() })
    }

    @Test func aChatDeletedBeforeItsTurnToBeCleanedStaysDeleted() async throws {
        let home = TestSetup.workdir(), folder = home.appendingPathComponent("chats")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let chat = folder.appendingPathComponent("0001.json")
        try #"[{"request":"use password: Maple@Tree"}]"#.write(to: chat, atomically: true, encoding: .utf8)
        let deleted = DispatchSemaphore(value: 0)
        ChatLog.disk.async {
            deleted.wait()
            try? FileManager.default.removeItem(at: chat)
        }
        async let cleaned = Task.detached { SecretsCleanup.run(in: home) }.value
        try await Task.sleep(for: .seconds(0.3))
        #expect(try String(contentsOf: chat, encoding: .utf8).contains("Maple"), "it waits for what the chat does with its files")
        deleted.signal()
        #expect(await cleaned)
        #expect(!FileManager.default.fileExists(atPath: chat.path))
    }

    @Test func theJournalKeepsOrdinaryTypedWordsAndHidesLikelySecrets() throws {
        let mark = UUID().uuidString, journal = Journal()
        journal.request("\(mark) open the Invoices folder")
        journal.toolUse(id: "1", name: "mcp__glide__act", input: ["actions": [["do": "type", "text": "Invoices"], ["do": "type", "text": "Maple@Tree9"], ["do": "type", "text": "quiet river"]]])
        ActionLog.shared.typedInPasswordField("quiet river")
        journal.toolError(id: "1", content: "could not type Invoices after Maple@Tree9 and quiet river")
        journal.end("ok", "I opened Invoices")
        let all = try String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        let line = try #require(all.split(separator: "\n").first { $0.contains(mark) })
        #expect(line.contains("could not type Invoices") && line.contains("I opened Invoices"), "\(line)")
        #expect(!line.contains("Maple@Tree9") && !line.contains("quiet river"))
    }

    @Test func aSavedTaskWithAPasswordInItIsNotProposed() async throws {
        let tasks = await MainActor.run { SavedTasks(url: TestSetup.workdir().appendingPathComponent("tasks.json"), key: .temporary()) }
        func proposed(_ text: String) async -> Bool {
            await MainActor.run { (try? tasks.proposal(["name": "Sign in", "steps": [["kind": "ask", "text": text]]])) != nil }
        }
        #expect(await !proposed("Sign in as me@site.example, use password: Maple@Tree"))
        #expect(await proposed("Sign in as me@site.example, use password: [password]"))
        #expect(await proposed("export TOKEN=$(security find-generic-password -w -s report)"))
        #expect(await proposed("curl -H \"Authorization: Bearer $TOKEN\" https://site.example"))
        #expect(await proposed("git checkout 3f9a1c7be2048d56a7f0c3e9b81d24653f9a1c7b"))
    }

    @Test func whatGlideTypedIsLeftOutButShortWordsStay() {
        #expect(Redact.clean("Signed in with correct horse, ok", typed: ["correct horse", "horse", "ok"]) == "Signed in with [typed 13 characters], ok")
    }

    @Test func theJournalKeepsNoSecret() throws {
        let mark = UUID().uuidString, journal = Journal()
        journal.request("\(mark) sign in, my password is hunter2")
        journal.toolUse(id: "1", name: "mcp__glide__act", input: ["actions": [["do": "type", "text": "correct horse"]]])
        journal.toolError(id: "1", content: "could not type correct horse")
        journal.toolError(id: "1", content: "step 1: after typing, the field holds \"12 Elm \"Rose\" Street\", which is not what was typed.")
        journal.toolError(id: "1", content: "text field \"To\" holds \"Elm Street\", not \"Rose\"")
        journal.end("ok", "I typed correct horse")
        let all = try String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        let line = try #require(all.split(separator: "\n").first { $0.contains(mark) })
        #expect(!line.contains("hunter2"))
        #expect(!line.contains("correct horse"))
        #expect(!line.contains("Elm") && !line.contains("Rose") && !line.contains("Street"))
        #expect(line.contains("the field holds something else"))
    }

    @Test func aStoppedCallIsNotLoggedAsAnError() throws {
        let mark = UUID().uuidString, journal = Journal()
        let stopped = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file)."
        journal.request("\(mark) open the page")
        journal.toolUse(id: "1", name: "mcp__glide__act", input: [:])
        journal.toolUse(id: "2", name: "Bash", input: [:])
        journal.toolError(id: "1", content: [["type": "text", "text": stopped]])
        journal.toolError(id: "2", content: stopped)
        journal.end("stopped by the user", "")
        let all = try String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        let line = try #require(all.split(separator: "\n").first { $0.contains(mark) })
        #expect(!line.contains("\"errors\""), "\(line)")
    }

    @Test(arguments: [
        ("Bash", "Exit code 127\nzsh: command not found: pdftotext", "Bash failed (command not found, exit code 127): zsh: command not found: pdftotext"),
        ("Bash", "Exit code 2\nname,phone\nPriya,555 0100\ncat: b.csv: No such file or directory", "Bash failed (file not found, exit code 2): cat: b.csv: No such file or directory"),
        ("Bash", "Exit code 1\nerror: login failed for token=abcdefgh1234", "Bash failed (exit code 1): error: login failed for token=[key]"),
        ("Read", "<tool_use_error>File does not exist.</tool_use_error>", "Read failed (file not found): File does not exist."),
        ("Read", "EACCES: permission denied, open '\(NSHomeDirectory())/a.pdf'", "Read failed (not allowed): EACCES: permission denied, open '~/a.pdf'"),
        ("Bash", "Exit code 1\nDB_PASS=hunter22abc", "Bash failed (exit code 1)"), ("Agent", "", "Agent failed"),
    ])
    func aFailedToolSaysWhy(tool: String, output: String, logged: String) {
        #expect(Journal.failure(of: tool, output) == logged)
    }

    @Test func theReasonOfAFailedCommandReachesTheJournal() throws {
        let mark = UUID().uuidString, journal = Journal()
        journal.request("\(mark) convert it")
        journal.toolUse(id: "1", name: "Bash", input: [:])
        journal.toolError(id: "1", content: [["type": "text", "text": "Exit code 127\nzsh: command not found: pdftotext"]])
        journal.end("finished", "")
        let all = try String(contentsOf: Journal.home.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        let line = try #require(all.split(separator: "\n").first { $0.contains(mark) })
        #expect(line.contains("exit code 127") && line.contains("pdftotext"), "\(line)")
    }

    @Test func aLongLogLineIsCleanedQuickly() {
        for text in [String(repeating: "a-", count: 20_000), String(repeating: "eyJabcde.", count: 5_000), String(repeating: "token ", count: 8_000),
                     String(repeating: "password for ", count: 3_000), String(repeating: "set password for ", count: 3_000), String(repeating: "aB3", count: 13_000), "https://" + String(repeating: "aB3dE5gH7jK9mN2pQ4sT6vX8,", count: 800)] {
            let start = Date()
            _ = Redact.clean(text)
            #expect(Date().timeIntervalSince(start) < 3, "\(text.prefix(10))")
        }
    }
}
