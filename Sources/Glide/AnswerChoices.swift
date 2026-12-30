import Foundation

/// The few fixed answers a question of Glide's offers as buttons. The AI writes them on a line of their own before the question:
/// "Choices: Work | Personal". A web page can influence what the AI writes and a click counts as the user's words, so an answer
/// that could stand for a permission is never a button.
enum AnswerChoices {
    private static let mark = "Choices:"

    /// The message without its choices line, and the answers to offer. Empty when any of them is not safe or not clear.
    static func split(_ message: String) -> (text: String, choices: [String]) {
        guard message.endsInQuestion else { return (message, []) }
        let (text, found) = read(message)
        // When the question mark ends the line itself, no question would be left.
        guard let line = found.first, text.endsInQuestion else { return (message, []) }
        return (text, found.count == 1 ? offered(line) : [])
    }

    /// Streamed text without the line, also while the line is only half there.
    static func hidden(from streamed: String) -> String {
        read(streamed, streaming: true).text
    }

    /// What is sent for a click. The words before the answer keep "Stop" or "Safari" from being taken as a command.
    static func reply(_ choice: String) -> String { "My choice: \(choice)" }

    /// The text without its choices lines, and those lines. One in a code block is the user's own text.
    /// `streaming`: the last line may be the start of one.
    private static func read(_ text: String, streaming: Bool = false) -> (text: String, found: [String]) {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var kept: [Substring] = [], found: [String] = []
        var inFence = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```"), !trimmed.drop(while: { $0 == "`" }).contains("`") { inFence.toggle() }
            let isLast = index == lines.count - 1
            guard !inFence, trimmed.hasPrefix(mark) || (streaming && isLast && !trimmed.isEmpty && mark.hasPrefix(trimmed)) else {
                kept.append(line)
                continue
            }
            found.append(trimmed)
            // With a blank line on both sides, one of them goes too.
            if !isLast, isBlank(lines[index + 1]), let above = kept.last, isBlank(above) { kept.removeLast() }
        }
        guard !found.isEmpty else { return (text, []) }
        return (kept.joined(separator: "\n").trimmingCharacters(in: .newlines), found)
    }

    private static func isBlank(_ line: Substring) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func offered(_ line: String) -> [String] {
        let answers = line.dropFirst(mark.count).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...4).contains(answers.count), Set(answers.map { $0.lowercased() }).count == answers.count,
              answers.allSatisfy({ (1...40).contains($0.count) && isSafe($0) }) else { return [] }
        return answers
    }

    /// Any form of these words, also where they only name something: a question without buttons is still answered by typing.
    private static let risky = #"\b(pay\w*|buy\w*|purchas\w*|(re)?order\w*|check[\s-]?out|donat\w*|subscri\w*|transfer\w*|spend\w*|"#
        + #"(re)?send\w*|(re)?sent|repl(y|ies)|forward\w*|submit\w*|post(s|ed|ing)?|repost\w*|publish\w*|tweet\w*|shar(e|ed|es|ing)|"#
        + #"delet\w*|remov\w*|eras\w*|trash\w*|discard\w*|empty\w*|allow\w*|approv\w*|accept\w*|agree\w*|confirm\w*|not|never)\b"#

    private static func isSafe(_ answer: String) -> Bool {
        let words = answer.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation && !"'’".contains($0) })
        // "Yes, the first one" says yes as well, and Glide may ask in another language than the chosen one.
        let answersAQuestion = words.indices.contains { last in
            let start = words[...last].joined(separator: " ")
            return SpokenWords.languages.contains { ConfirmReply(start, language: $0) != nil }
        }
        // A picture alone, such as a thumb up, can stand for yes.
        return answer.contains { $0.isLetter || $0.isNumber }
            && !TypedRules.hasHiddenCharacter(answer)
            && RiskRules.granted(by: answer, askBeforeSending: false, forbidden: false).isEmpty
            && RiskRules.wantsToPay(answer) == nil && !RiskRules.namesPrice(answer)
            && !RiskRules.labels.contains { matches(answer, $0.1) }
            && !matches(answer, risky) && !answersAQuestion
            // Words of the user that name a site or Glide itself let it be opened or changed without a card.
            && !namesSite(answer) && !matches(answer, #"\bglide\b"#)
    }

    private static func namesSite(_ answer: String) -> Bool {
        // After one of these words `WebAddress` takes any name for a site: "visit evil-site".
        matches(answer, #"\b(open|go to|visit|launch)\s"#) || answer.split { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
            .contains { WebAddress.host($0.trimmingCharacters(in: .punctuationCharacters)) != nil }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
