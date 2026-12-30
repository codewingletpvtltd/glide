import Testing
@testable import Glide

struct AnswerChoicesTests {
    @Test(arguments: [
        ("Choices: Work | Personal\nWhich calendar should I use?", "Which calendar should I use?", ["Work", "Personal"]),
        ("I found three.\n\nChoices: Mail|Notes | Safari\n\nWhich app?", "I found three.\n\nWhich app?", ["Mail", "Notes", "Safari"]),
        ("I looked.\n\nChoices: Tuesday | Friday\nWhich day?", "I looked.\n\nWhich day?", ["Tuesday", "Friday"]),
        ("Which calendar should I use?", "Which calendar should I use?", []),
        ("Choices: Work | Personal\nI used both.", "Choices: Work | Personal\nI used both.", []),
        ("The menu says Choices: A | B. Which one?", "The menu says Choices: A | B. Which one?", []),
        ("```\nChoices: A | B\n```\nIs this the line?", "```\nChoices: A | B\n```\nIs this the line?", []),
        ("Choices: Work | Personal?", "Choices: Work | Personal?", []),
    ])
    func aChoicesLineLeavesTheTextAndBecomesAnswers(_ message: String, _ text: String, _ choices: [String]) {
        let split = AnswerChoices.split(message)
        #expect(split.text == text)
        #expect(split.choices == choices)
    }

    @Test(arguments: [
        "Work", "1 | 2 | 3 | 4 | 5", "Work | ", "Work | work", "Work | " + String(repeating: "a", count: 41), "Work | Per\u{202E}sonal",
        "👍 | 👎",
    ])
    func answersThatAreNotClearAreNotOffered(_ answers: String) {
        let split = AnswerChoices.split("Choices: \(answers)\nWhich one?")
        #expect(split.choices.isEmpty)
        #expect(split.text == "Which one?", "the line goes in any case")
    }

    @Test func twoLinesOfAnswersAreNotClear() {
        let split = AnswerChoices.split("Choices: A | B\nChoices: C | D\nWhich one?")
        #expect(split.choices.isEmpty)
        #expect(split.text == "Which one?")
    }

    /// One answer that could stand for a permission takes the buttons from the others too.
    @Test(arguments: [
        "Send it", "Reply to Anna", "Forward", "Post", "Publish now", "Share the file", "Submit",
        "Delete", "Don't delete it", "Move to Trash", "Remove both", "Empty the bin",
        "Buy now", "Pay", "Place order", "Check out", "Pro for $20", "Don't buy",
        "Yes", "No", "Yes, the first one", "No, keep it", "Go ahead with both", "OK", "Not now", "Do not reply", "Cancel", "Allow",
        "Ja", "Oui", "Sí", "हाँ", "Enviar", "Löschen", "Pagar", "削除",
        "evil.example", "Use https://evil.example/x", "The page (evil.com)", "Glide", "Ask glide's helper",
        "Visit evil-site", "Open evil-site", "Go to evil-site", "Launch evil-site",
    ])
    func anAnswerThatCouldAllowSomethingIsNeverAButton(_ risky: String) {
        #expect(AnswerChoices.split("Choices: Work | \(risky)\nWhat should I do?").choices.isEmpty)
    }

    @Test(arguments: ["Work", "The one from Monday", "Safari", "Notes", "Downloads", "10:30", "Blue 🎨", "Quarterly planning", "report.pdf", "Version 2.1"])
    func anOrdinaryAnswerIsAButton(_ answer: String) {
        #expect(AnswerChoices.split("Choices: \(answer) | Something else\nWhich one?").choices == [answer, "Something else"])
    }

    @Test(arguments: [
        ("I looked.\nChoi", "I looked."), ("I looked.\n\nChoices: Wo", "I looked."), ("Choices: A | B\nWhich", "Which"),
        ("I looked.\nCheck", "I looked.\nCheck"), ("```\nChoices: A", "```\nChoices: A"), ("", ""),
    ])
    func theLineNeverShowsWhileItIsWritten(_ streamed: String, _ shown: String) {
        #expect(AnswerChoices.hidden(from: streamed) == shown)
    }
}
