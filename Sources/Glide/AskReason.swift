import Foundation

/// Why Glide puts a question to the user, in one line under it. Only Glide's own words: nothing from a page, the AI or a
/// terminal agent may stand where the user looks for the reason.
enum AskReason {
    /// Set while a question is put to the user, for whoever draws it.
    @TaskLocal static var current: String?

    static let pay = "Glide always asks before paying."
    static let unseen = "You cannot see the screen Glide works on, so it asks every time."
    static let careful = "You chose to approve every send and post."
    static let heldBack = "You told Glide not to send this."
    static let again = "Glide asks before it sends the same thing twice."
    static let runsProgram = "Opening this can run a program on your Mac."
    static let runsOtherProgram = "Opening this can run a program that is not in the Applications folder."
    static let address = "You did not say this address. It came from the AI or a page."
    static let typing = "This app can run what is typed into it."
    static let pasting = "This app can run what is pasted into it."
    static let danger = "Glide always asks before this, also in Unrestricted."
    static let model = "The AI wants your OK before this step."
    static let saving = "Nothing is saved without your yes."
    static let changingTasks = "Glide changes your saved tasks only with your yes."
    static let manyFiles = "Glide asks before it moves more than \(FilesTool.mostUnasked) files to the Trash at once."
    static let resuming = "Glide closed before this was finished."
    static let changedTask = "Glide only runs steps you have seen."
    static let markedStep = "You set this step to ask first."
    static let dangerousStep = "This command can do damage that can't be undone."
    static let newAgent = "This agent isn't allowed yet."
    static let turnOn = "Only you can turn this on."
    static let overheard = "This was heard hands-free, so Glide checks with you first."

    static func uncovered(_ risk: Risk) -> String {
        let step = switch risk {
        case .send: "send"
        case .post: "post"
        case .pay: "payment"
        case .delete: "delete"
        }
        return "Your request didn't cover this \(step)."
    }

    /// Hands-free or a terminal agent is itself the reason, except for a step Glide asks everyone about.
    static func line(_ reason: String, overheard: Bool, outside: Bool) -> String {
        let forEveryone = [pay, runsProgram, runsOtherProgram, danger].contains(reason)
        if outside { return "A terminal agent asked for this" + (forEveryone ? ". \(reason)" : ", so Glide checks with you first.") }
        guard overheard else { return reason }
        return forEveryone ? "This was heard hands-free. \(reason)" : Self.overheard
    }
}
