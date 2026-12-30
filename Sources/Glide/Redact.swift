import Foundation

/// Takes keys, tokens and passwords out of text bound for a log, the saved activity or an error message.
enum Redact {
    /// "ANTHROPIC_API_KEY", "accessToken" and "PGPASSWORD" count, "tokens" does not.
    private static let name = #"(?:(?<![a-z0-9])(?:(?:api|access|secret|auth|refresh|session|client)[ _-]?(?:key|token|secret)|secret|token|pwd)|password|passwd|passphrase)"#

    private static let password = #"(?:password|passwd|passphrase|passcode|\bpwd)"#
    /// Ahead of a value that is no ordinary word: a digit, a mark inside it or a capital in the middle.
    private static let unusual = #"(?=[^\s"']{0,60}(?:\d|[!@#$%^&*?+]\w|(?-i:[a-z][A-Z])))"#
    /// "Password: 8-16 characters" is a rule for one.
    private static let lengthRange = #"(?!\d{1,2}[-–]\d{1,3}\s)"#
    /// A password can hold a comma or a dot, but does not end with one.
    private static let value = #"[^\s"'\[][^\s"']{2,200}[^\s"',;.]"#

    private static let whose = #"(?:\s{1,3}(?:for|of|on)\s[^\n]{1,60}?)?"#
    private static let changes = #"\b(?:chang(?:e|ed|es|ing)|updat(?:e|ed|es|ing)|(?:re)?set(?:s|ting)?)\b(?!\s{1,3}up\b)"#
    /// Where a password is kept or used, not one: "Forgot password Office365".
    private static let appName = #"(?!(?:1password\d?|lastpass|nordpass|protonpass|keepass(?:xc)?|(?:office|microsoft|[mo])365|icloud|github|gitlab|youtube|linkedin|whatsapp|paypal|onedrive|wordpress)(?!\w|[!@#$%^&*?+-]\w))"#

    /// Every repeat is bounded: the text comes from other programs.
    private static let rules: [(regex: NSRegularExpression?, template: String)] = [
        (#"-----BEGIN [A-Z ]{0,30}PRIVATE KEY-----[\s\S]{0,8000}?-----END [A-Z ]{0,30}PRIVATE KEY-----"#, "[key]"),
        (#"\b(?:sk-|sk_live_|sk_test_|rk_live_|glpat-|ya29\.)[\w-]{16,300}"#, "[key]"),
        (#"\bhf_[A-Za-z0-9]{30,60}\b"#, "[key]"),
        (#"\bSG\.[\w-]{16,40}\.[\w-]{30,60}"#, "[key]"),
        (#"(\bhooks\.slack\.com/services/)[\w/]{20,120}"#, "$1[key]"),
        // The exact length: "npm_config_…" and "npm_package_…" are ordinary names.
        (#"\bnpm_[A-Za-z0-9]{36}\b"#, "[key]"),
        (#"\bAIza[\w-]{30,60}"#, "[key]"),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, "[key]"),
        (#"\b(?:ABSK|bedrock-api-key-)[\w+/=-]{20,4000}"#, "[key]"),
        (#"\b(?:gh[pousr]_|github_pat_|xox[abeoprs]-)[\w-]{16,300}"#, "[key]"),
        (#"\beyJ[\w-]{5,4000}\.[\w-]{5,4000}(?:\.[\w-]{0,4000})?"#, "[key]"),
        (#"(\bauthorization["']?\s{0,3}[:=]\s{0,3}["']?(?:(?:basic|bearer|token)\s{1,3})?)[^\s"',;]{4,4000}"#, "$1[key]"),
        (#"(\b(?:bearer|basic)\s{1,3})(?=\S{0,300}\d)[\w.~+/=-]{12,4000}"#, "$1[key]"),
        (#"([a-z][a-z0-9+.-]{1,20}://)[^\s/@:]{1,200}:[^\s/@]{1,400}@"#, "$1[key]@"),
        // After "=" or in quotes it is a value. After ":" or "is" it can be an ordinary word ("The password is wrong"),
        // so there it needs a digit.
        // A quoted value runs to its closing quote, spaces included.
        ("(" + name + #"(?:["']?\s{0,2}[:=]\s{0,2}|\s(?:is|as)\s))(["'])(?:(?!\2).){4,4000}\2"#, "$1$2[key]$2"),
        // A password can hold a comma.
        ("(" + name + #"["']?\s{0,2}(?:=\s{0,2}["']?|:\s{0,2}["']))[^\s"';&]{4,4000}"#, "$1[key]"),
        (#"(--(?:password|passwd|token|secret|api-key)\s{1,3})(["'])(?:(?!\2).){4,4000}\2"#, "$1$2[key]$2"),
        (#"(--(?:password|passwd|token|secret|api-key)\s{1,3})[^\s"'-][^\s"']{3,4000}"#, "$1[key]"),
        (#"(\bkey=)[^\s"',;&]{8,4000}"#, "$1[key]"),
        // "use password: sunflower": told as a value, so any word counts.
        (#"(\b(?:use|using|with|enter|type|my|our|login)\s{1,3}(?:(?:the|this|my|our|following|new)\s{1,3})?"# + password
            + #"\s{0,3}:\s{0,3})(?!(?:from|stored|saved|same|that|this|given|above|below|then|your|press|click|when|leave|must|with)\b)"# + value, "$1[key]"),
        // "password: Abc@xyz", "the password for the wifi is Abc1234". A boarding pass has a number, not a password.
        ("(" + password + whose + #"(?:\s{0,3}(?::|=>|→)\s{0,3}|\s{1,3}(?:is|as|-|–)(?:\s{0,2}:|\s{1,2}[-–])?\s{1,3})|(?<![\w-])(?<!\b(?:boarding|ski|day)\s{1,3})pass\s{0,3}:\s{0,3}(?=[^\s"']{0,60}[a-z]))"#
            + lengthRange + unusual + value, "$1[key]"),
        // "change the password to Abc1234", "the password was reset to Abc1234". Without such a word it can be a place: "move the password to Vault2".
        ("((?:" + changes + #"[^\n.,;]{0,40}?"# + password + whose + "|" + password + whose + #"\s{1,3}(?:(?:is|was|has been)\s{1,3})?"# + changes
            + #")\s{1,3}to(?:\s{0,2}:|\s{1,2}[-–])?\s{1,3})"# + appName + lengthRange + unusual + value, "$1[key]"),
        // "password Abc1234", with nothing in between: letters and digits, or a mark inside, but no email address.
        ("(" + password + #"\s{1,3})"# + appName + #"(?=[^\s"']{0,60}[a-z])(?=[^\s"']{0,60}(?:\d|[!#$%^&*]\w))(?![^\s"'/]{1,60}[/(])[^\s"'\[(][^\s"']{4,200}[^\s"',;.]"#, "$1[key]"),
        ("(" + name + #"(?:\s{0,2}:\s{0,2}|\s(?:is|as)\s))"# + lengthRange + #"(?=\S{0,300}\d)[^\s"',;&]{4,4000}"#, "$1[key]"),
    ].map { (TypedRules.compiled($0.0, options: [.caseInsensitive]), $0.1) }

    /// Text that is saved again and again, such as a chat, is gone through once.
    static func remembered(_ text: String) -> String {
        if let known = cleaned.object(forKey: text as NSString) { return known as String }
        let clean = clean(text)
        cleaned.setObject(clean as NSString, forKey: text as NSString)
        return clean
    }

    private static let cleaned: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 5000
        return cache
    }()

    private static let secretTalk = TypedRules.compiled(
        password + #"|\b(?:pin|secret|token|otp|api[ -]?key|credentials?|sign(?:ing|ed)?[ -]?in|log(?:ging|ged)?[ -]?in|login)\b"#, options: [.caseInsensitive])

    /// A request about signing in: whatever is typed for it may be the password.
    static func speaksOfSecret(_ text: String) -> Bool {
        guard let secretTalk else { return true }
        return secretTalk.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// One word of letters with a digit or a mark, as a password has. A name with spaces, a path and an email address are not.
    static func looksSecret(_ piece: String) -> Bool {
        guard piece.count >= 6, !piece.contains(where: { $0.isWhitespace || $0 == "/" }),
              piece.range(of: #"^[^@]+@[\w-]+(\.[\w-]+)+$"#, options: .regularExpression) == nil else { return false }
        return piece.contains(where: \.isLetter) && piece.contains { $0.isNumber || "!@#$%^&*".contains($0) }
    }

    /// `typed`: text Glide was told to type, which can be a password the user gave it. Very short pieces are left,
    /// or ordinary words would lose their letters.
    static func clean(_ text: String, typed: [String] = []) -> String {
        var out = text
        for piece in Set(typed).sorted(by: { $0.count > $1.count }) where piece.count >= 4 {
            out = out.replacingOccurrences(of: piece, with: "[typed \(piece.count) characters]")
        }
        for (regex, template) in rules {
            guard let regex else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return withoutBareKeys(out)
    }

    /// Letters and digits long enough to be a key. Not in the middle of a name or path.
    private static let bareKey = TypedRules.compiled(#"(?<![\w./~%-])[A-Za-z0-9][\w+/-]{22,300}[A-Za-z0-9]={0,2}(?![\w/-]|\.\w)"#, options: [])
    private static let checksum = TypedRules.compiled(#"(?:\b(?:sha-?\d{1,3}|md5|commit|checksum|digest|revision|checkout|merge|revert|rebase|cherry-pick|reset(?: --\w{4,5})?|git show)[ :=]{1,3})$"#, options: [.caseInsensitive])

    /// A key pasted without a word that says so.
    private static func withoutBareKeys(_ text: String) -> String {
        guard let bareKey else { return text }
        let whole = text as NSString
        var out = "", end = 0
        for match in bareKey.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let range = match.range
            guard looksRandom(whole.substring(with: range)), !isInAddress(range, whole), !isChecksum(range, whole) else { continue }
            out += whole.substring(with: NSRange(location: end, length: range.location - end)) + "[key]"
            end = NSMaxRange(range)
        }
        return end == 0 ? text : out + whole.substring(from: end)
    }

    /// Names are words with a number here and there; a key changes between capitals, small letters and digits all the time.
    static func looksRandom(_ token: String) -> Bool {
        let marks = token.unicodeScalars.filter { !CharacterSet.alphanumerics.contains($0) }.count
        if marks == 0, token.count >= 32, token.count.isMultiple(of: 8), token.allSatisfy(\.isHexDigit) {
            return token.contains(where: \.isNumber) && token.contains(where: \.isLetter)
        }
        guard token.range(of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-"#, options: .regularExpression) == nil else { return false }
        let kinds = token.utf8.compactMap { c -> Int? in
            switch c {
            case 48...57: 0
            case 65...90: 1
            case 97...122: 2
            default: nil
            }
        }
        let changes = zip(kinds, kinds.dropFirst()).filter { $0 != $1 }.count
        let digits = kinds.filter { $0 == 0 }.count
        let mixed = kinds.contains(1) && kinds.contains(2)
        guard digits >= 2, digits < kinds.count, marks * 6 <= token.count else { return false }
        return Double(changes) >= Double(kinds.count) * (mixed ? 0.42 : 0.3)
    }

    /// An address without its long ids opens nothing. The rules above take out the keys in it that have a name.
    private static func isInAddress(_ range: NSRange, _ whole: NSString) -> Bool {
        let from = max(0, range.location - 2000)
        var before = NSRange(location: from, length: range.location - from)
        let gap = whole.rangeOfCharacter(from: addressEnds, options: .backwards, range: before)
        if gap.location != NSNotFound { before = NSRange(location: NSMaxRange(gap), length: range.location - NSMaxRange(gap)) }
        return whole.range(of: "://", options: .literal, range: before).location != NSNotFound
    }

    private static let addressEnds = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>{}|"))

    private static func isChecksum(_ range: NSRange, _ whole: NSString) -> Bool {
        let from = max(0, range.location - 20)
        return checksum?.firstMatch(in: whole as String, range: NSRange(location: from, length: range.location - from)) != nil
    }
}
