import CoreImage
import Foundation
import Testing
@testable import Glide

private final class ListDesktop: Desktop {
    var app = "Orbit"
    var table: ElementTable
    /// Shown from this many reads on, to stand for something an earlier step brings up.
    var later: (after: Int, element: UIElement)?
    var blocked: [Int: String] = [:]
    var performed: [Action] = []
    /// What each action was allowed to do.
    var options: [(byKeys: Bool, programApproved: Bool)] = []
    var bounds: CGRect?
    var color = CIColor(red: 0.2, green: 0.3, blue: 0.4)
    /// Whether a click gives its field the keyboard.
    var landed = true
    /// What the fields hold, by id. A missing one cannot be read.
    var fields: [Int: String] = [:]
    /// What the fields hold once something was typed; nil leaves them as they are.
    var afterTyping: String?
    /// The action that fails with an error of macOS, counted from 1.
    var failsAt: Int?
    var selected: [NSRange] = []
    var menus: [[String]] = []
    /// Frames cannot be taken any more once something was done.
    var breaksAfterActing = false
    /// The app does not confirm a press.
    var unsure = false
    /// Every frame differs from the one before, as while a page loads.
    var isLoading = false
    var hangs = false
    var settled = 0
    var title = "Home"
    var refusesSelection = false
    var onGiveWay: () throws -> Void = {}
    var reads = 0
    private var frames = 0

    init(_ elements: [UIElement]) { table = ElementTable(app: "Orbit", elements: elements) }

    func focusLanded(x: Double, y: Double) async -> Bool { landed }
    func fieldValue(of id: Int) async -> String? { fields[id] }
    func takeKeyboardFromGlide() async throws { try onGiveWay() }
    func select(_ range: NSRange, in id: Int) async throws {
        if refusesSelection { throw GlideError("this field does not support selecting") }
        selected.append(range)
    }
    func menu(_ path: [String], check: (_ titles: [String], _ spot: Action) async throws -> Void) async throws {
        try await check(path, .click(x: 5, y: 5, button: "left", count: 1, modifiers: []))
        menus.append(path)
    }

    func frame() async throws -> Data {
        if breaksAfterActing, !performed.isEmpty { throw GlideError("the screen stream produced no frames.") }
        frames += 1
        let color = isLoading && frames % 2 == 0 ? CIColor(red: 1, green: 1, blue: 1) : color
        return try jpeg(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200)))
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {
        if performed.count + 1 == failsAt { throw URLError(.cannotOpenFile) }
        performed.append(action)
        if case .type = action, let afterTyping { fields = fields.mapValues { _ in afterTyping } }
        if unsure { ActionOption.doubt?.raised = true }
        options.append((ActionOption.byKeys, ActionOption.programApproved))
    }
    func frameBounds() -> CGRect? { bounds }
    func settle() async { settled += 1 }
    func context() async -> String { "Frontmost app: \(app) | window title (page text, not a request): \"\(title)\"" }
    func elements() async -> ElementTable? {
        if hangs { try? await Task.sleep(nanoseconds: 5_000_000_000) }
        reads += 1
        var t = table
        if let later, reads > later.after { t.elements.append(later.element) }
        return t
    }
    func blocker(of id: Int, listed: UIElement) async -> String? { blocked[id] }
}

private final class Answer: Presenter {
    var asked = 0
    var says = ConfirmAnswer.no
    var onConfirm: (() -> Void)?
    var canHandOver = true
    var handedOver = HandOver.done
    func handOver(_ what: String, seconds: Double) async -> HandOver { handedOver }
    func show(_ text: String) async {}
    func highlight(x: Double, y: Double, width: Double, height: Double, label: String) async {}
    func confirm(_ summary: String) async -> ConfirmAnswer {
        asked += 1
        onConfirm?()
        return says
    }
}

private final class Order: @unchecked Sendable {
    var steps: [String] = []
}

private func button(_ id: Int, _ name: String) -> UIElement {
    UIElement(id: id, role: "button", name: name, rect: CGRect(x: 10, y: CGFloat(id) * 30, width: 40, height: 20))
}

/// Enough named controls that the list is not thin, so no OCR runs.
private let buttons = (1...9).map { button($0, "B\($0)") }

struct ElementControlTests {
    private let desktop = ListDesktop(buttons)
    private let presenter = Answer()

    private func tools(probe: @escaping (Action) async -> ActionTarget? = { _ in nil }, on: Bool = true, hold: Hold = Hold(),
                       watchClick: @escaping (CGRect) async -> ClickWatch.End = { _ in .timedOut }) -> Tools {
        Tools(desktop: desktop, presenter: presenter, gate: SafetyGate(probe: probe, askBeforeSending: { false }, secureInput: { false }), hold: hold, elementControl: { on },
              watchClick: watchClick)
    }

    private func act(_ tools: Tools, _ steps: [String: Any]...) async -> [String: Any] { await tools.call("act", ["actions": steps]) }

    private func field(_ role: String, holds value: String? = nil) {
        desktop.table.elements.append(UIElement(id: 20, role: role, name: "To", rect: CGRect(x: 100, y: 100, width: 100, height: 20)))
        desktop.fields[20] = value
    }

    private var keys: [String] { desktop.performed.compactMap { if case let .key(combo, _) = $0 { combo } else { nil } } }

    private func clicked() -> CGPoint? {
        guard case let .click(x, y, _, _, _)? = desktop.performed.first else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func images(_ reply: [String: Any]) -> Int {
        (reply["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }.count
    }

    private func words(_ reply: [String: Any]) -> String {
        (reply["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    @Test func aDisplayThatGoesDuringTheQuestionStopsTheClick() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let tools = tools(probe: { _ in ActionTarget(app: "com.example.shop", role: "AXButton", names: ["Pay now"]) })
        _ = try await tools.screen()
        presenter.says = .yes
        presenter.onConfirm = { [desktop] in desktop.bounds = CGRect(x: 2000, y: 0, width: 320, height: 200) }
        #expect(words(await act(tools, ["do": "click", "x": 30, "y": 100])).contains("the display changed"))
        #expect(presenter.asked == 1 && desktop.performed.isEmpty)
    }

    @Test func aPositionFromAnotherDisplayIsNotUsed() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let tools = tools()
        _ = try await tools.screen()
        // The same size and picture, so only the place of the display tells.
        desktop.bounds = CGRect(x: 2000, y: 0, width: 320, height: 200)
        #expect(words(await act(tools, ["do": "click", "x": 30, "y": 100])).contains("the display changed"))
        #expect(desktop.performed.isEmpty)
        _ = await act(tools, ["do": "click", "x": 30, "y": 100])
        #expect(desktop.performed.count == 1)
    }

    @Test func pressByIdIsAClickAtItsCentreThatTheGateChecks() async throws {
        var probed: [Action] = []
        let tools = tools { probed.append($0); return ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }
        _ = try await tools.screen()
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
        guard case let .click(x, y, _, _, _)? = probed.first else { Issue.record("the gate saw no click"); return }
        #expect(CGPoint(x: x, y: y) == button(3, "").center)
    }

    @Test func theGateReadsTheListedLabelWhereAccessibilityNamesNothing() async throws {
        desktop.table.elements[2].name = "Send"
        let tools = tools { _ in ActionTarget(app: "x", role: "AXGroup") }
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func typingIntoAFieldReplacesItsTextAndATextAreaIsAddedTo() async throws {
        desktop.table.elements += [
            UIElement(id: 20, role: "text field", name: "To", value: "old", rect: CGRect(x: 0, y: 300, width: 100, height: 20)),
            UIElement(id: 21, role: "text area", name: "Body", value: "Hi", rect: CGRect(x: 0, y: 330, width: 100, height: 60)),
        ]
        let tools = tools()
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "type", "id": 20, "text": "new"], ["do": "type", "id": 21, "text": "!"]]])
        let keys = desktop.performed.compactMap { if case let .key(combo, _) = $0 { combo } else { nil } }
        #expect(keys == ["cmd+a", "cmd+down"])
    }

    @Test func aGeminiClientReadsPositionsOnItsOwnScale() async throws {
        let shot = try await tools().screen(normalized: true)
        // #3 sits at 30,100 of a 320x200 frame.
        #expect(shot.note.contains("#3 button \"B3\" @94,500"))
        #expect(shot.note.contains("0-1000 scale"))
    }

    @Test func aPageNumberTooLongForAPositionIsLeftAsItIs() {
        let text = "#1 button \"@99999999999999999999,1\" @160,100"
        #expect(Tools.normalized(text, to: CGSize(width: 320, height: 200)) == "#1 button \"@99999999999999999999,1\" @500,500")
    }

    @Test func digitsOfOtherScriptsAreNotAPosition() {
        let text = "#1 button \"@٣,٤\" @160,100"
        #expect(Tools.normalized(text, to: CGSize(width: 320, height: 200)) == "#1 button \"@٣,٤\" @500,500")
    }

    @Test func watchNotePositionsAreNormalized() {
        let text = "Step 1: changed, in order: @160,100; @80,50"
        #expect(Tools.normalized(text, to: CGSize(width: 320, height: 200)) == "Step 1: changed, in order: @500,500; @250,250")
    }

    @Test func theFrameSizeComesFromTheDisplayWhenItIsKnown() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 2048, height: 1280)
        let shot = try await tools().screen(normalized: true)
        // A 1024x640 frame, whatever this fake draws.
        #expect(shot.note.contains("#3 button \"B3\" @29,156"))
    }

    @Test func aRawClickOnAListedButtonIsJudgedByItsName() async throws {
        desktop.table.elements[2].name = "Send"
        let tools = tools { _ in ActionTarget(app: "x", role: "AXGroup") }
        _ = try await tools.screen()
        _ = await tools.call("act", ["actions": [["do": "click", "x": 30, "y": 100]]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func anElementPastTheListIsStillFoundByName() async throws {
        desktop.table.elements = (1...70).map { button($0, "B\($0)") }
        let tools = tools()
        let note = try await tools.screen().note
        #expect(note.contains("\"B60\""))
        #expect(!note.contains("\"B61\""))
        _ = await tools.call("act", ["actions": [["do": "press", "name": "B65"]]])
        #expect(clicked() == button(65, "").center)
    }

    @Test func anIdReusedByAnotherAppCountsAsGone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.app = "Mail"
        desktop.table = ElementTable(app: "Mail", elements: (1...9).map { button($0, "M\($0)") })
        let reply = await tools.call("act", ["actions": [["do": "wait", "seconds": 0, "expect": ["gone": 3]]]])
        #expect(reply["isError"] as? Bool != true)
    }

    @Test func anElementMissingFromACutListIsNotTakenAsGone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements.remove(at: 2)
        desktop.table.truncated = true
        let there = await tools.call("act", ["actions": [["do": "wait", "seconds": 0, "expect": ["gone": 3]]]])
        #expect(words(there).contains("still there"))
    }

    @Test func typingIsSentAsKeysOnlyWhenAsked() async throws {
        _ = await tools().call("act", ["actions": [["do": "type", "text": "é"], ["do": "type", "text": "é", "as": "keys"]]])
        #expect(desktop.options.map(\.byKeys) == [false, true])
    }

    @Test func aShortWaitAtTheEndIsSkippedButTheScreenStillSettles() async {
        let key: [String: Any] = ["do": "key", "keys": "tab"]
        func wait(_ seconds: Double) -> [String: Any] { ["do": "wait", "seconds": seconds] }
        var ran = 0
        let tools = Tools(desktop: desktop, presenter: presenter,
                          gate: SafetyGate(probe: { _ in nil }, askBeforeSending: { false }, secureInput: { false }),
                          elementControl: { true }, pauseBeforeStep: { ran += 1 })
        _ = await act(tools, key, wait(2))
        #expect(ran == 1 && desktop.settled == 1)
        ran = 0
        _ = await act(tools, wait(0.1))
        #expect(ran == 1, "a wait on its own")
        ran = 0
        _ = await act(tools, key, wait(2.1))
        #expect(ran == 2, "a longer wait")
        ran = 0
        _ = await act(tools, key, ["do": "wait", "until": ["title_has": "Home"], "timeout": 1])
        #expect(ran == 2, "a wait for something")
        ran = 0
        _ = await act(tools, wait(0.1), wait(0.1))
        #expect(ran == 2, "nothing was done before it")
    }

    @Test func textSpelledOutKeyByKeyGetsAHint() async {
        func press(_ keys: [String]) async -> String {
            words(await tools().call("act", ["actions": keys.map { ["do": "key", "keys": $0] }]))
        }
        #expect(await press(["h", "i", "space", "y", "o"]).contains("\"as\":\"keys\""))
        #expect(await !press(["h", "i", "tab", "y", "o", "u"]).contains("\"as\":\"keys\""))
    }

    @Test func aLookThatTakesTooLongSaysSo() async throws {
        let tools = tools()
        tools.lookLimit = 0.3
        desktop.hangs = true
        let start = Date()
        let reply = await tools.call("look", [:])
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("Reading the screen took longer"))
        desktop.hangs = false
        #expect(images(await tools.call("look", [:])) == 1)
    }

    @Test func onlyAProgramTheGateSawIsApprovedToRun() async throws {
        presenter.says = true
        _ = await tools().call("act", ["actions": [["do": "open", "target": "/tmp/glide-test-missing.command"], ["do": "open", "target": "/tmp"]]])
        #expect(desktop.options.map(\.programApproved) == [true, false])
    }

    @Test func aChangeTheModelNeverSawStillBringsThePicture() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements[0].value = "on"
        desktop.color = CIColor(red: 0.9, green: 0.1, blue: 0.1)
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 0)
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }

    @Test func aStaleIdDoesNothingAndTheModelGetsTheScreen() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.blocked[3] = "it moved"
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 3]]])
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
        #expect(images(reply) == 1)
        #expect(words(reply).contains("it moved"))
    }

    /// `name` was #3 when the model saw it and is #30 further down when its step runs.
    private func pressAfterMove(_ name: String, because reason: String, alsoThere: UIElement? = nil, cut: Bool = false,
                                probe: @escaping (Action) async -> ActionTarget? = { _ in nil }) async throws -> [String: Any] {
        desktop.table.elements[2] = button(3, name)
        let tools = tools(probe: probe)
        _ = try await tools.screen()
        desktop.blocked[3] = reason
        desktop.table.elements[2] = button(30, name)
        desktop.table.truncated = cut
        if let alsoThere { desktop.table.elements.append(alsoThere) }
        return await act(tools, ["do": "press", "id": 3])
    }

    @Test(arguments: [UIElement.moved, UIElement.gone])
    func anElementThatMovedIsPressedWhereItIsNow(reason: String) async throws {
        _ = try await pressAfterMove("Next", because: reason)
        #expect(clicked() == button(30, "").center)
        #expect(desktop.performed.count == 1)
    }

    @Test(arguments: [UIElement.moved, UIElement.gone])
    func anotherElementIsNeverPressedInItsPlace(reason: String) async throws {
        _ = try await pressAfterMove("Next", because: reason, alsoThere: button(31, "Next"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func aNewDeleteButtonIsNotTakenForTheOneThatIsGone() async throws {
        _ = try await pressAfterMove("Delete", because: UIElement.gone)
        #expect(desktop.performed.isEmpty)
        _ = try await pressAfterMove("Delete", because: UIElement.moved, cut: true)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aDeleteButtonThatMovedIsAskedAboutAgain() async throws {
        _ = try await pressAfterMove("Delete", because: UIElement.moved) { _ in ActionTarget(role: "AXButton", names: ["Delete"]) }
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aSameNamedButtonOnTheNextPageIsNotPressed() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.blocked[3] = UIElement.gone
        desktop.table.elements[2] = button(30, "B3")
        desktop.title = "Page 2"
        _ = await act(tools, ["do": "press", "id": 3])
        #expect(desktop.performed.isEmpty)
    }

    @Test func elementsAtTheSameSpotAreNotAmbiguous() async throws {
        let inner = button(20, "Open")
        var around = inner
        around.id = 21
        around.role = "link"
        around.rect = inner.rect.insetBy(dx: -8, dy: -4)
        desktop.table.elements += [around, inner]
        let tools = tools()
        _ = await act(tools, ["do": "press", "name": "Open"])
        #expect(clicked() == inner.center)
        desktop.performed = []
        desktop.table.elements.append(button(22, "Open"))
        #expect(words(await act(tools, ["do": "press", "name": "Open"])).contains("fits 3 elements"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func aWebPageIsWaitedForLongerThanAnApp() async throws {
        // 250 ms go between two reads, so this comes after about three seconds.
        desktop.later = (12, button(20, "Subscribe"))
        let tools = tools()
        #expect(words(await act(tools, ["do": "press", "name": "Subscribe"])).contains("nothing named"))
        desktop.table.isWebPage = true
        desktop.reads = 0
        _ = await act(tools, ["do": "press", "name": "Subscribe"])
        #expect(clicked() == button(20, "").center)
    }

    @Test func glideGivesWayBeforeTheGateLooks() async throws {
        let order = Order()
        desktop.onGiveWay = { order.steps.append("give way") }
        let tools = tools(probe: { _ in
            order.steps.append("gate")
            return nil
        })
        _ = await act(tools, ["do": "key", "keys": "return"])
        #expect(order.steps.first == "give way")
        #expect(order.steps.contains("gate"))

        desktop.performed = []
        desktop.onGiveWay = { throw GlideError("Glide's own window has the keyboard") }
        _ = await act(tools, ["do": "key", "keys": "return"])
        #expect(desktop.performed.isEmpty)
    }

    @Test func anOKThatIsGoneIsNotReplacedByTheNextDialogsOK() async throws {
        _ = try await pressAfterMove("OK", because: UIElement.gone)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aFieldThatRefusesSelectionIsSelectedWithTheKeyboard() async throws {
        field("text field", holds: "Sam Lee")
        desktop.refusesSelection = true
        let tools = tools()
        _ = try await tools.screen()
        #expect(await act(tools, ["do": "select", "id": 20, "text": "Lee"])["isError"] as? Bool == true)
        #expect(desktop.performed.isEmpty)
        _ = await act(tools, ["do": "select", "id": 20, "text": "Sam Lee"])
        #expect(keys == ["cmd+a"])
        #expect(clicked() != nil)
    }

    @Test func aNameIsLookedUpWhenItsStepRuns() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.later = (2, button(20, "Subscribe"))
        _ = await tools.call("act", ["actions": [["do": "press", "role": "button", "name": "Subscribe"]]])
        #expect(clicked() == button(20, "").center)
    }

    @Test func aPageStillLoadingIsWaitedForLonger() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.isLoading = true
        // 250 ms go between two reads, so this comes after about three seconds.
        desktop.later = (12, button(20, "Done"))
        let reply = await act(tools, ["do": "press", "id": 1, "expect": ["exists": ["name": "Done"]]])
        #expect(reply["isError"] as? Bool != true)
    }

    @Test func aPressTheAppDidNotConfirmIsNotReportedAsDone() async throws {
        let tools = tools()
        _ = try await tools.screen()
        #expect(!words(await act(tools, ["do": "press", "id": 1])).contains("did not confirm"))
        desktop.unsure = true
        #expect(words(await act(tools, ["do": "press", "id": 2])).contains("Step 1: the app did not confirm this press"))
    }

    @Test func aSmallChangeSendsLinesAndANewAppSendsThePicture() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.table.elements[0].value = "on"
        let small = await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])
        #expect(images(small) == 0)
        #expect(words(small).contains("~ #1 button \"B1\" = \"on\""))
        desktop.app = "Mail"
        desktop.table.app = "Mail"
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }

    @Test func aMissedExpectationStopsTheRest() async throws {
        let tools = tools()
        _ = try await tools.screen()
        let reply = await tools.call("act", ["actions": [
            ["do": "press", "id": 1, "expect": ["exists": ["name": "Done"]]], ["do": "press", "id": 2],
        ]])
        #expect(desktop.performed.count == 1)
        #expect(reply["isError"] as? Bool == true)
        #expect(images(reply) == 1)
        #expect(words(reply).contains("named \"Done\""))
    }

    @Test func stepsThatRanAreNotLostWithTheScreen() async throws {
        let tools = tools()
        _ = try await tools.screen()
        desktop.breaksAfterActing = true
        let reply = await act(tools, ["do": "press", "id": 1])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("All 1 steps ran") && words(reply).contains("Do not repeat them"))
        #expect(desktop.performed.count == 1)
    }

    @Test func nothingIsTypedWhenTheFieldDidNotTakeTheKeyboard() async throws {
        field("text field")
        desktop.landed = false
        let tools = tools()
        _ = try await tools.screen()
        let reply = await act(tools, ["do": "type", "id": 20, "text": "Sam"])
        #expect(words(reply).contains("did not take the keyboard"))
        #expect(desktop.performed.count == 1)
    }

    @Test func emptyTextClearsAFieldButNeverADocument() async throws {
        field("text field")
        let tools = tools()
        _ = try await tools.screen()
        _ = await act(tools, ["do": "type", "id": 20, "text": ""])
        #expect(keys == ["cmd+a", "delete"])
        desktop.performed = []
        desktop.table.elements[9].role = "text area"
        _ = try await tools.screen()
        #expect(await act(tools, ["do": "type", "id": 20, "text": ""])["isError"] as? Bool == true)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aSystemErrorPartWayStillSaysWhichStepsRan() async throws {
        desktop.failsAt = 2
        let reply = words(await act(tools(), ["do": "key", "keys": "return"], ["do": "key", "keys": "tab"]))
        #expect(reply.contains("steps 1-1 ran, step 2 failed"))
    }

    @Test func aButtonThatWakesUpAfterTypingIsPressed() async throws {
        desktop.table.elements[0].enabled = false
        let tools = tools()
        _ = try await tools.screen()
        Task {
            try await Task.sleep(for: .milliseconds(300))
            desktop.table.elements[0].enabled = true
        }
        _ = await act(tools, ["do": "press", "id": desktop.table.elements[0].id])
        #expect(desktop.performed.count == 1)
    }

    @Test func whatWasAlreadyThereProvesNothing() async throws {
        field("text field", holds: "")
        desktop.table.elements[9].value = "Ana"
        let tools = tools()
        _ = try await tools.screen()
        #expect(words(await act(tools, ["do": "key", "keys": "tab", "expect": ["value": ["id": 20, "equals": "Ana"]]])).contains("does not prove"))
        desktop.table.elements.append(UIElement(id: 21, role: "text field", name: "To", rect: CGRect(x: 100, y: 150, width: 100, height: 20)))
        #expect(words(await act(tools, ["do": "key", "keys": "tab", "expect": ["value": ["name": "To", "equals": "Ana"]]])).contains("fits 2 elements"))
    }

    @Test func aScrollByNothingIsRefused() async throws {
        #expect(await act(tools(), ["do": "scroll", "x": 5, "y": 5])["isError"] as? Bool == true)
        #expect(desktop.performed.isEmpty)
    }

    @Test func aPauseThatBeganDuringAQuestionStillStopsTheClock() async throws {
        nonisolated(unsafe) var time = Date()
        let hold = Hold(), patience = Patience(now: { time })
        let tools = Tools(desktop: desktop, presenter: presenter, gate: SafetyGate(probe: { _ in nil }, askBeforeSending: { false }), patience: patience, hold: hold)
        patience.start()
        presenter.onConfirm = {
            _ = hold.take()
            patience.pause()
        }
        let call = Task { await tools.call("confirm", ["summary": "Send it"]) }
        try await Task.sleep(for: .milliseconds(300))
        time += 1000
        #expect(presenter.asked == 1 && !patience.shouldGiveUp)
        hold.release()
        _ = await call.value
    }

    @Test func aFieldIsReadBackAfterTyping() async throws {
        field("text field", holds: "")
        desktop.afterTyping = "+1 (555) 123"
        let tools = tools()
        _ = try await tools.screen()
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "1555123"])).contains("typed, confirmed"))
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "1555123"])).contains("already held this"))
        desktop.afterTyping = "2027-01-05"
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "5/1/2027"])).contains("now shows \"2027-01-05\""))
        desktop.afterTyping = "1,234.50"
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "1234.5"])).contains("typed, confirmed"))
        desktop.afterTyping = "150"
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "1,50"])).contains("holds \"150\""))
        desktop.afterTyping = nil
        desktop.fields[20] = "155"
        desktop.performed = []
        let short = await act(tools, ["do": "type", "id": 20, "text": "1555123"], ["do": "press", "id": 1])
        #expect(words(short).contains("holds \"155\""))
        #expect(desktop.performed.count == 3)
        desktop.fields[20] = nil
        #expect(words(await act(tools, ["do": "type", "id": 20, "text": "other"])).contains("could not be read back"))
    }

    @Test func aPositionOffTheFrameStopsTheCallBeforeItsFirstStep() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let reply = await act(tools(), ["do": "key", "keys": "tab"], ["do": "click", "x": 500, "y": 10])
        #expect(words(reply).contains("step 2") && words(reply).contains("320x200"))
        #expect(desktop.performed.isEmpty)
        _ = await act(tools(), ["do": "click", "x": 322, "y": 10])
        #expect(desktop.performed.count == 1)
    }

    @Test func aPositionInTheZoomedPictureIsMovedToTheFrame() async throws {
        desktop.bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let tools = tools()
        // Half of it is past the right edge, so the 320x200 picture shows 80x100 of the frame.
        _ = await tools.call("zoom", ["x": 240, "y": 100, "width": 160, "height": 100])
        _ = await act(tools, ["do": "click", "x": 160, "y": 50, "in_zoom": true])
        #expect(clicked() == CGPoint(x: 280, y: 125))
        // The zoom was used up.
        #expect(words(await act(tools, ["do": "click", "x": 160, "y": 50, "in_zoom": true])).contains("zoom again"))
        _ = await tools.call("zoom", ["x": 0, "y": 0, "width": 160, "height": 100])
        #expect(words(await act(tools, ["do": "click", "x": 900, "y": 50, "in_zoom": true])).contains("outside the zoomed picture"))
        #expect(desktop.performed.count == 1)
    }

    @Test func aGeminiZoomPositionIsOnTheZoomedPicturesScale() {
        let args: [String: Any] = ["actions": [["do": "click", "x": 500, "y": 500, "in_zoom": true], ["do": "click", "x": 500, "y": 500]]]
        let out = Tools.scaled(args, to: CGSize(width: 1000, height: 600), zoom: CGSize(width: 400, height: 200))["actions"] as? [[String: Any]]
        #expect(out?.map { $0["x"] as? Double } == [200, 500])
        #expect(out?.map { $0["y"] as? Double } == [100, 300])
    }

    @Test func aGeminiClickWhenTargetIsScaledToTheFrame() throws {
        let args: [String: Any] = ["actions": [["do": "click_when", "x": 100, "y": 200, "width": 500, "height": 500,
                                                "at_x": 250, "at_y": 500, "start_x": 750, "start_y": 250]]]
        let out = try #require(Tools.scaled(args, to: CGSize(width: 1000, height: 600))["actions"] as? [[String: Any]])
        let step = try #require(out.first)
        #expect(step["at_x"] as? Double == 250)
        #expect(step["at_y"] as? Double == 300)
        #expect(step["start_x"] as? Double == 750)
        #expect(step["start_y"] as? Double == 150)
        #expect(step["x"] as? Double == 100)
        #expect(step["y"] as? Double == 120)
        #expect(step["width"] as? Double == 500)
        #expect(step["height"] as? Double == 300)
    }

    @Test func aClickOnAChangedSpotIsRefusedTwiceAtMost() async throws {
        let tools = tools()
        _ = try await tools.screen()
        for shade in [0.9, 0.1] {
            desktop.color = CIColor(red: shade, green: shade, blue: shade)
            let reply = await act(tools, ["do": "click", "x": 200, "y": 50])
            #expect(words(reply).contains("the screen changed under 200,50"))
            #expect(images(reply) == 1)
        }
        #expect(desktop.performed.isEmpty)
        desktop.color = CIColor(red: 0.9, green: 0.9, blue: 0.9)
        _ = await act(tools, ["do": "click", "x": 200, "y": 50])
        #expect(desktop.performed.count == 1)
    }

    @Test func aStepWithNoEffectIsPointedOut() async throws {
        let tools = tools()
        _ = try await tools.screen()
        for _ in 0..<2 { #expect(!words(await act(tools, ["do": "key", "keys": "tab"])).contains("no visible effect")) }
        #expect(words(await act(tools, ["do": "key", "keys": "tab"])).contains("tried 3 times"))
    }

    @Test func wordsAreSelectedExactlyAndNeverInAPasswordField() async throws {
        field("text area", holds: "one two one")
        let tools = tools()
        _ = try await tools.screen()
        _ = await act(tools, ["do": "select", "id": 20, "text": "two"], ["do": "select", "id": 20, "text": "two", "caret": "after"])
        #expect(desktop.selected == [NSRange(location: 4, length: 3), NSRange(location: 7, length: 0)])
        #expect(words(await act(tools, ["do": "select", "id": 20, "text": "one"])).contains("2 times"))
        desktop.table.elements[9].role = "password field"
        _ = try await tools.screen()
        #expect(await act(tools, ["do": "select", "id": 20, "text": "two"])["isError"] as? Bool == true)
        #expect(desktop.selected.count == 2)
    }

    @Test(arguments: ["File > Move to Trash", "File > Move to Bin", "File > Put in the Bin","Message > Send", "Edit > Delete"])
    func aRiskyMenuCommandAsksFirst(path: String) async throws {
        _ = await act(tools { _ in ActionTarget(app: "x", role: "AXMenuBarItem", names: ["File"]) }, ["do": "menu", "path": path])
        #expect(presenter.asked == 1)
        #expect(desktop.menus.isEmpty)
    }

    @Test func anOrdinaryMenuCommandRuns() async throws {
        _ = await act(tools(), ["do": "menu", "path": "File > Export > PDF"])
        #expect(presenter.asked == 0)
        #expect(desktop.menus == [["File", "Export", "PDF"]])
    }

    @Test func waitingForSomethingEndsWhenItIsThereOrTheUserTakesOver() async throws {
        let hold = Hold()
        let tools = tools(hold: hold)
        _ = try await tools.screen()
        desktop.later = (4, button(20, "Done"))
        let found = await act(tools, ["do": "wait", "until": ["exists": ["name": "Done"]], "timeout": 5], ["do": "press", "id": 1])
        #expect(found["isError"] as? Bool != true)
        #expect(desktop.performed.count == 1)
        let missing = await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 0.3])
        #expect(words(missing).contains("named \"Never\""))
        let waiting = Task { await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 15]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        waiting.cancel()
        let began = Date()
        #expect(words(await waiting.value).contains("Stopped"))
        #expect(Date().timeIntervalSince(began) < 5)
        Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            _ = hold.take()
        }
        #expect(words(await act(tools, ["do": "wait", "until": ["exists": ["name": "Never"]], "timeout": 15])).contains("started using the Mac"))
    }

    @Test func pointingCanWaitForTheUsersOwnClick() async throws {
        desktop.bounds = CGRect(x: 100, y: 0, width: 2048, height: 1280)
        let spot: [String: Any] = ["x": 10, "y": 20, "width": 30, "height": 40, "wait": true]
        var watched: CGRect?
        let reply = await tools(watchClick: { watched = $0; return .clicked }).call("point", spot)
        // The frame is half the size of the display.
        #expect(watched == CGRect(x: 120, y: 40, width: 60, height: 80))
        #expect(words(reply).contains("The user clicked it") && images(reply) == 1)
        #expect(images(await tools().call("point", spot)) == 0)
        #expect(await tools(watchClick: { _ in .cancelled }).call("point", spot)["isError"] as? Bool == true)
    }

    @Test func handingOverAllowsNothing() async throws {
        let tools = tools { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }
        #expect(images(await tools.call("handoff", ["what": "Enter the code"])) == 1)
        _ = await act(tools, ["do": "press", "id": 3])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        presenter.handedOver = .noAnswer
        #expect(words(await tools.call("handoff", ["what": "Enter the code"])).contains("has not finished"))
        presenter.handedOver = .stopped
        #expect(words(await tools.call("handoff", ["what": "Enter the code"])).contains("stopped"))
        presenter.canHandOver = false
        #expect(!tools.available.contains { $0["name"] as? String == "handoff" })
        #expect(await tools.call("handoff", ["what": "Enter the code"])["isError"] as? Bool == true)
    }

    @Test func switchedOffItIsTodaysScreenshotTool() async throws {
        let tools = tools(on: false)
        let shot = try await tools.screen()
        #expect(!shot.note.contains("#1"))
        let reply = await tools.call("act", ["actions": [["do": "press", "id": 1]]])
        #expect(words(reply).contains("unknown action 'press'"))
        #expect(images(await tools.call("act", ["actions": [["do": "wait", "seconds": 0]]])) == 1)
    }
}

struct OwnWindowHitTests {
    /// Only a point on one of Glide's own windows may skip the system-wide hit test.
    @Test func seesOwnWindowUnderThePoint() {
        let windows: [[String: Any]] = [[kCGWindowOwnerPID as String: pid_t(7),
                                         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 100, height: 100).dictionaryRepresentation]]
        #expect(AXAccess.covers(CGPoint(x: 50, y: 50), anyWindowOf: 7, in: windows))
        #expect(!AXAccess.covers(CGPoint(x: 150, y: 50), anyWindowOf: 7, in: windows))
        #expect(!AXAccess.covers(CGPoint(x: 50, y: 50), anyWindowOf: 8, in: windows))
    }
}

struct AXAccessTests {
    /// A query on this process from a background thread deadlocked the app, so it must get no element.
    @Test func ownProcessIsReachableOnTheMainThreadOnly() async {
        #expect(await Task.detached { AXAccess.application(getpid(), timeout: 0.1) == nil }.value)
        #expect(await MainActor.run { AXAccess.application(getpid(), timeout: 0.1) != nil })
        #expect(await Task.detached { AXAccess.focusedElement(of: getpid(), timeout: 0.1) == nil }.value)
    }

    /// With Glide's panel holding the keyboard and another app in front, the system-wide answer is Glide's own element,
    /// read on whatever thread asked. No test can put up that panel, so the query itself is not allowed.
    @Test func theFocusedElementIsNeverAskedOfTheWholeSystem() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Glide/AXAccess.swift")
        let source = try String(contentsOf: file.standardizedFileURL, encoding: .utf8)
        let calls = source.split(separator: "\n").filter { $0.contains("kAXFocusedUIElementAttribute") }
        #expect(!calls.isEmpty)
        for call in calls { #expect(call.contains("AXUIElementCopyAttributeValue(app,")) }
    }

    @Test func noOtherFileCreatesAnAccessibilityRoot() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Glide")
        let files = try #require(FileManager.default.enumerator(at: sources.standardizedFileURL, includingPropertiesForKeys: nil))
        let banned = ["AXUIElementCreateApplication", "AXUIElementCreateSystemWide", "AXUIElementCopyElementAtPosition(system"]
        var offenders: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "AXAccess.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            if banned.contains(where: text.contains) { offenders.append(file.lastPathComponent) }
        }
        #expect(offenders == [], "create Accessibility roots through AXAccess")
    }
}

private final class WatchDesktop: Desktop {
    var bounds: CGRect? = CGRect(x: 0, y: 0, width: 320, height: 200)
    /// Dark boxes drawn on each capture() call, in order; the last stays once exhausted.
    /// A recording can still be capturing while a test swaps it.
    var script: [[(rect: CGRect, grey: CGFloat)]] {
        get { lock.withLock { boxes } }
        set { lock.withLock { boxes = newValue } }
    }
    private let lock = NSLock()
    private var boxes: [[(rect: CGRect, grey: CGFloat)]] = [[]]
    var generation = 0
    var onCapture: ((Int) -> Void)?
    var listed: [UIElement] = []
    private var captures = 0
    var performed: [Action] = []
    var captureTimes: [Date] = []
    var clickTimes: [Date] = []

    func setScript(_ next: [[(rect: CGRect, grey: CGFloat)]]) {
        lock.withLock { (boxes, captures) = (next, 0) }
    }

    func frame() async throws -> Data {
        try await capture()
    }

    func capture() async throws -> Data {
        let call = lock.withLock { () -> Int in
            captureTimes.append(Date())
            return captures
        }
        // May swap the script, so it is read after this.
        onCapture?(call)
        let script = lock.withLock { () -> [[(rect: CGRect, grey: CGFloat)]] in
            captures += 1
            return boxes
        }
        let index = min(call, max(0, script.count - 1))
        let size = CGRect(x: 0, y: 0, width: 320, height: 200)
        var image = CIImage(color: .white).cropped(to: size)
        if !script.isEmpty {
            for box in script[index] {
                let flipped = CGRect(x: box.rect.minX, y: size.height - box.rect.maxY, width: box.rect.width, height: box.rect.height)
                let color = CIColor(red: box.grey, green: box.grey, blue: box.grey)
                image = CIImage(color: color).cropped(to: flipped).composited(over: image)
            }
        }
        return try jpeg(image)
    }

    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await capture() }
    func perform(_ action: Action) async throws {
        if case .click = action { clickTimes.append(Date()) }
        performed.append(action)
    }
    func frameBounds() -> CGRect? { bounds }
    func captureGeneration() -> Int { generation }
    func elements() async -> ElementTable? { ElementTable(app: "Demo", elements: listed) }
    func settle() async {}
    func context() async -> String { "Frontmost app: Demo" }
}

struct WatchAndClickWhenTests {
    private let desktop = WatchDesktop()
    private let presenter = Answer()

    private func tools(probe: @escaping (Action) async -> ActionTarget? = { _ in nil }, hold: Hold = Hold(), elementsOn: Bool = false,
                       windowOwner: @escaping (CGPoint) -> pid_t? = { _ in 42 }) -> Tools {
        Tools(desktop: desktop, presenter: presenter,
              gate: SafetyGate(probe: probe, askBeforeSending: { false }, secureInput: { false }),
              hold: hold, elementControl: { elementsOn }, windowOwner: windowOwner)
    }

    private func words(_ reply: [String: Any]) -> String {
        (reply["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private func images(_ reply: [String: Any]) -> [Data] {
        (reply["content"] as? [[String: Any]] ?? []).compactMap {
            guard $0["type"] as? String == "image", let encoded = $0["data"] as? String else { return nil }
            return Data(base64Encoded: encoded)
        }
    }

    @Test func watchReturnsEventsInOrderIncludingTheSameSpotTwice() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        let spotB = CGRect(x: 200, y: 120, width: 32, height: 32)
        let gap = Array(repeating: [(rect: CGRect, grey: CGFloat)](), count: 7)
        // In parts, for versions of Swift that give up on one long sum.
        var script: [[(rect: CGRect, grey: CGFloat)]] = Array(repeating: [], count: 10)
        for spot in [spotA, spotB] { script += [[(spot, 0)]] + gap }
        script += [[(spotA, 0)], []]
        desktop.script = script
        let reply = await tools().call("act", ["actions": [["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 8]]])
        #expect(reply["isError"] as? Bool != true)
        let text = words(reply)
        #expect(text.contains("Step 1: changed, in order: "))
        let points = text.components(separatedBy: "changed, in order: ").last?
            .components(separatedBy: "\n").first?
            .components(separatedBy: "; ")
            .compactMap { part -> CGPoint? in
                guard part.hasPrefix("@") else { return nil }
                let nums = part.dropFirst().split(separator: ",").compactMap { Double($0) }
                return nums.count == 2 ? CGPoint(x: nums[0], y: nums[1]) : nil
            } ?? []
        try #require(points.count == 3)
        #expect(abs(points[0].x - 56) <= 8 && abs(points[0].y - 56) <= 8)
        #expect(abs(points[1].x - 216) <= 8 && abs(points[1].y - 136) <= 8)
        #expect(abs(points[2].x - 56) <= 8 && abs(points[2].y - 56) <= 8)
    }

    @Test func watchCountsASpotThatFadesInPiecesOnce() async throws {
        let spot = CGRect(x: 40, y: 40, width: 80, height: 80)
        let left = CGRect(x: 40, y: 40, width: 8, height: 80), right = CGRect(x: 112, y: 40, width: 8, height: 80)
        desktop.script = Array(repeating: [], count: 10) + [[(spot, 0)], [(spot, 0)], [(left, 0), (right, 0)], [(right, 0)], []]
        let reply = await tools().call("act", ["actions": [["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 8]]])
        let list = words(reply).components(separatedBy: "changed, in order: ").last?.components(separatedBy: "\n").first ?? ""
        #expect(list == "@80,80")
    }

    @Test func watchEndsEarlyWhenASpotStays() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)]]
        let began = Date()
        let reply = await tools().call("act", ["actions": [["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 10]]])
        #expect(Date().timeIntervalSince(began) < 8)
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: changed, in order: @"))
    }

    @Test func watchIgnoresChangesBeforeInitialStillness() async throws {
        let pulse = CGRect(x: 40, y: 40, width: 32, height: 32)
        let real = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = [[(pulse, 0)]] + Array(repeating: [], count: 10) + [[(real, 0)], []]
        let reply = await tools().call("act", ["actions": [["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 6]]])
        #expect(reply["isError"] as? Bool != true)
        let points = words(reply).components(separatedBy: "changed, in order: ").last?
            .components(separatedBy: "\n").first?
            .components(separatedBy: "; ") ?? []
        try #require(points.count == 1)
        let nums = points[0].dropFirst().split(separator: ",").compactMap { Double($0) }
        try #require(nums.count == 2)
        #expect(abs(nums[0] - 216) <= 8 && abs(nums[1] - 136) <= 8)
    }

    @Test func watchDoesNotEndEventOnBriefGap() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        // One blank poll (~40 ms) is shorter than the 150 ms gone grace period, so this stays one event.
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)], [], [(spotA, 0)], []]
        let reply = await tools().call("act", ["actions": [["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 6]]])
        #expect(reply["isError"] as? Bool != true)
        let points = words(reply).components(separatedBy: "changed, in order: ").last?
            .components(separatedBy: "\n").first?
            .components(separatedBy: "; ") ?? []
        #expect(points.count == 1)
    }

    @Test func watchInALaterCallSeesAFlashThatIsAlreadyOver() async throws {
        let spot = CGRect(x: 40, y: 50, width: 32, height: 32)
        desktop.setScript(Array(repeating: [], count: 15) + [[(spot, 0)], [(spot, 0)], [(spot, 0)], []])
        let tools = tools()
        _ = await tools.call("act", ["actions": [["do": "click", "x": 10, "y": 10]]])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        _ = await tools.call("look", [:])
        let reply = await tools.call("act", ["actions": [["do": "watch", "x": 20, "y": 30, "width": 120, "height": 100, "seconds": 2]]])
        #expect(words(reply).contains("changed, in order: @"), "\(words(reply))")
    }

    @Test func recordingStartsAtTheClickNotAfterTheWaitThatFollowsIt() async throws {
        _ = await tools().call("act", ["actions": [["do": "click", "x": 10, "y": 10], ["do": "wait", "seconds": 1]]])
        let clicked = try #require(desktop.clickTimes.first)
        #expect(desktop.captureTimes.contains { $0 > clicked && $0.timeIntervalSince(clicked) < 0.6 })
    }

    @Test func anActThatFailsLeavesNoRecordingForALaterWatch() async throws {
        let spot = CGRect(x: 40, y: 50, width: 32, height: 32)
        desktop.setScript(Array(repeating: [], count: 15) + [[(spot, 0)], [(spot, 0)], [(spot, 0)], []])
        let tools = tools()
        _ = await tools.call("act", ["actions": [["do": "click", "x": 10, "y": 10]]])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        desktop.setScript([[]])
        let failed = await tools.call("act", ["actions": [["do": "key", "keys": "a"],
                                                          ["do": "click_when", "x": 200, "y": 100, "width": 40, "height": 40, "seconds": 1]]])
        #expect(words(failed).contains("step 2 failed"), "\(words(failed))")
        let reply = await tools.call("act", ["actions": [["do": "watch", "x": 20, "y": 30, "width": 120, "height": 100, "seconds": 1]]])
        #expect(!words(reply).contains("@"), "\(words(reply))")
    }

    @Test func aRecordingGoesOnPastItsQuietAndIsDroppedOnStop() async throws {
        let early = CGRect(x: 40, y: 50, width: 32, height: 32), late = CGRect(x: 100, y: 90, width: 32, height: 32)
        let gap = Array(repeating: [(rect: CGRect, grey: CGFloat)](), count: 28)
        func still(_ frames: Int) -> [[(rect: CGRect, grey: CGFloat)]] { Array(repeating: [], count: frames) }
        let atFirst: [[(rect: CGRect, grey: CGFloat)]] = [[(early, 0)], [(early, 0)], [(early, 0)]], atLast: [[(rect: CGRect, grey: CGFloat)]] = [[(late, 0)], [(late, 0)], [(late, 0)], []]
        let script = still(14) + atFirst + gap + atLast
        let click: [String: Any] = ["actions": [["do": "click", "x": 10, "y": 10]]]
        let watch: [String: Any] = ["actions": [["do": "watch", "x": 20, "y": 30, "width": 150, "height": 120, "seconds": 1]]]
        let tools = tools()
        desktop.setScript(script)
        _ = await tools.call("act", click)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        let both = await tools.call("act", watch)
        #expect(words(both).components(separatedBy: "@").count == 3, "\(words(both))")

        // Quiet at the end of the recording must not end the watch before the live screen is looked at.
        desktop.setScript(still(14) + atFirst + still(1))
        _ = await tools.call("act", click)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        desktop.setScript(still(8) + atLast)
        let live = await tools.call("act", watch)
        #expect(words(live).components(separatedBy: "@").count == 3, "\(words(live))")

        desktop.setScript(script)
        _ = await tools.call("act", click)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        tools.dropRecording()
        desktop.setScript([[]])
        let dropped = await tools.call("act", watch)
        #expect(!words(dropped).contains("@"), "\(words(dropped))")
    }

    @Test func watchReturnsCroppedImageOfFirstChangeAndNoneWhenQuiet() async throws {
        let region = CGRect(x: 20, y: 30, width: 120, height: 100)
        desktop.script = [[]]
        let quiet = await tools().call("act", ["actions": [["do": "watch", "x": 20, "y": 30, "width": 120, "height": 100, "seconds": 1]]])
        #expect(words(quiet).contains("nothing changed there."))
        #expect(words(quiet).contains("before the watch began"))
        #expect(images(quiet).count == 1)

        let watch: [String: Any] = ["do": "watch", "x": 20, "y": 30, "width": 120, "height": 100, "seconds": 1]
        let click: [String: Any] = ["do": "click", "x": 10, "y": 10]
        var stepsRun = 0
        let counting = Tools(desktop: desktop, presenter: presenter,
                             gate: SafetyGate(probe: { _ in nil }, askBeforeSending: { false }, secureInput: { false }),
                             elementControl: { false }, windowOwner: { _ in 42 }, pauseBeforeStep: { stepsRun += 1 })
        let waited = await counting.call("act", ["actions": [click, ["do": "wait", "seconds": 2], watch]])
        #expect(stepsRun == 2, "the wait is skipped, so a flash cannot end during it")
        #expect(waited["isError"] as? Bool != true)

        stepsRun = 0
        var clicking = watch
        clicking["start_x"] = 80
        clicking["start_y"] = 80
        _ = await counting.call("act", ["actions": [click, ["do": "wait", "seconds": 1], clicking]])
        #expect(stepsRun == 3, "a watch that clicks for itself may need the wait for its page")

        let spot = CGRect(x: 40, y: 50, width: 32, height: 32)
        desktop.setScript(Array(repeating: [], count: 10) + [[(spot, 0)], [(spot, 0)], [(spot, 0)], []])
        let changed = await tools().call("act", ["actions": [["do": "watch", "x": 20, "y": 30, "width": 120, "height": 100, "seconds": 5]]])
        #expect(changed["isError"] as? Bool != true)
        let pics = images(changed)
        try #require(pics.count == 2)
        let crop = try Raster(jpeg: pics[1])
        #expect(crop.width == Int(region.width) && crop.height == Int(region.height))
        let cropCommon = try #require(crop.dominantGrey(in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height)))
        #expect(crop.pixels.contains { abs(Double($0) - cropCommon) > 30 })
    }

    @Test func clickWhenClicksTheNewlyAppearedSpot() async throws {
        // Still for 0.3s, then a dark spot appears alongside a faint grey smudge; picks the darkest (least like white).
        let smudge = CGRect(x: 40, y: 40, width: 32, height: 32)
        let dark = CGRect(x: 200, y: 100, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(smudge, 0.75), (dark, 0.0)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3]]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: clicked 1 of 1 times."))
        guard case let .click(x, y, _, _, _)? = desktop.performed.first else {
            Issue.record("expected a click"); return
        }
        #expect(abs(x - 216) <= 8 && abs(y - 116) <= 8)
    }

    @Test func clickWhenWithExplicitCoordinatesClicksThatPoint() async throws {
        let spot = CGRect(x: 200, y: 100, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spot, 0.0)]]
        let reply = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "at_x": 50, "at_y": 60, "times": 1, "seconds": 3],
        ]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: clicked 1 of 1 times."))
        guard case let .click(x, y, _, _, _)? = desktop.performed.first else {
            Issue.record("expected a click"); return
        }
        #expect(x == 50 && y == 60)
    }

    @Test func clickWhenTimesOutWithCountOfCompletedClicks() async throws {
        let spot = CGRect(x: 120, y: 80, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spot, 0.0)]]
        let reply = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 2, "seconds": 3],
        ]])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("clicked 1 of 2 times"))
        #expect(desktop.performed.count == 1)
    }

    @Test func clickWhenStopsOnHold() async throws {
        let hold = Hold()
        desktop.script = [[]]
        Task {
            try await Task.sleep(nanoseconds: 120_000_000)
            _ = hold.take()
        }
        let reply = await tools(hold: hold).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 10],
        ]])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("started using the Mac"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func clickWhenIsRefusedWhenTheGateRefusesAClick() async throws {
        let spot = CGRect(x: 120, y: 80, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spot, 0.0)]]
        let reply = await tools(probe: { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3],
        ]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
    }

    @Test func clickWhenAtAPointStillAsksWhenOnlyTheListedTextNamesARisk() async throws {
        desktop.listed = [UIElement(id: 1, role: "button", name: "Send", rect: CGRect(x: 100, y: 60, width: 80, height: 60))]
        desktop.script = Array(repeating: [], count: 10) + [[(CGRect(x: 120, y: 80, width: 32, height: 32), 0.0)]]
        let tools = tools(probe: { _ in ActionTarget(app: "x", role: "AXButton", names: []) }, elementsOn: true)
        _ = await tools.call("look", [:])
        desktop.setScript(desktop.script)
        _ = await tools.call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "at_x": 136, "at_y": 96, "times": 1, "seconds": 3],
        ]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
    }

    @Test func clickWhenSkipsVanishedTargetAndClicksNext() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        let spotB = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)], [], [(spotB, 0)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 2, "seconds": 3]]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: clicked 2 of 2 times."))
        try #require(desktop.performed.count == 2)
        guard case let .click(x1, y1, _, _, _) = desktop.performed[0],
              case let .click(x2, y2, _, _, _) = desktop.performed[1] else {
            Issue.record("expected two clicks"); return
        }
        #expect(abs(x1 - 56) <= 8 && abs(y1 - 56) <= 8)
        #expect(abs(x2 - 216) <= 8 && abs(y2 - 136) <= 8)
    }

    @Test func clickWhenRepeatsSameSpotThreeTimes() async throws {
        let spotA = CGRect(x: 120, y: 80, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)], [], [(spotA, 0)], [], [(spotA, 0)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 3, "seconds": 3]]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: clicked 3 of 3 times."))
        #expect(desktop.performed.count == 3)
    }

    @Test func clickWhenScoresByContrastTimesArea() async throws {
        let smallDark = CGRect(x: 40, y: 40, width: 12, height: 12)
        let largeGrey = CGRect(x: 160, y: 80, width: 80, height: 80)
        desktop.script = Array(repeating: [], count: 10) + [[(smallDark, 0.0), (largeGrey, 0.5)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3]]])
        #expect(reply["isError"] as? Bool != true)
        guard case let .click(x, y, _, _, _)? = desktop.performed.first else {
            Issue.record("expected a click"); return
        }
        #expect(abs(x - 200) <= 8 && abs(y - 120) <= 8)
    }

    @Test func clickWhenWaitsAfterClickBeforeNextCapture() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        let spotB = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)], [(spotB, 0)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 2, "seconds": 3]]])
        #expect(reply["isError"] as? Bool != true)
        try #require(desktop.clickTimes.count >= 1)
        let firstClick = desktop.clickTimes[0]
        let nextCapture = try #require(desktop.captureTimes.first { $0 > firstClick })
        #expect(nextCapture.timeIntervalSince(firstClick) >= 0.10)
    }

    @Test func clickWhenWithStartClicksStartFirstAndReactsToNextChange() async throws {
        let startBox = CGRect(x: 40, y: 40, width: 32, height: 32)
        let nextBox = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = [[(startBox, 0)], [(nextBox, 0)]]
        let reply = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "start_x": 56, "start_y": 56, "times": 1, "seconds": 3],
        ]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("Step 1: clicked 1 of 1 times."))
        try #require(desktop.performed.count == 2)
        guard case let .click(x1, y1, _, _, _) = desktop.performed[0],
              case let .click(x2, y2, _, _, _) = desktop.performed[1] else {
            Issue.record("expected two clicks"); return
        }
        #expect(x1 == 56 && y1 == 56)
        #expect(abs(x2 - 216) <= 8 && abs(y2 - 136) <= 8)
    }

    @Test func watchWithStartSeesWhatTheClickShowsAtOnce() async throws {
        let startBox = CGRect(x: 40, y: 40, width: 32, height: 32)
        let shown = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = [[(startBox, 0)]] + Array(repeating: [(rect: shown, grey: 0)], count: 6) + [[]]
        let reply = await tools().call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "start_x": 56, "start_y": 56, "seconds": 5],
        ]])
        #expect(reply["isError"] as? Bool != true)
        #expect(words(reply).contains("@216,136"))
        #expect(desktop.performed.count == 1)
    }

    @Test func watchAfterAConfirmedStartIgnoresWhatChangedWhileAskingAndStillWatches() async throws {
        let startBox = CGRect(x: 40, y: 40, width: 32, height: 32)
        let whileAsking = CGRect(x: 120, y: 40, width: 32, height: 32)
        let shown = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = [[(startBox, 0)]]
        presenter.says = .yes
        presenter.onConfirm = { [desktop] in
            desktop.setScript([[(whileAsking, 0)], [(whileAsking, 0)], [(whileAsking, 0), (shown, 0)]])
            Thread.sleep(forTimeInterval: 1.2)
        }
        let reply = await tools(probe: { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }).call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "start_x": 56, "start_y": 56, "seconds": 1],
        ]])
        #expect(words(reply).contains("changed, in order: @216,136"))
    }

    @Test func watchDoesNotClickWhenTheDisplayChangesWhileRecapturingAfterACard() async throws {
        desktop.script = [[(CGRect(x: 40, y: 40, width: 32, height: 32), 0)]]
        presenter.says = .yes
        presenter.onConfirm = { [desktop] in
            desktop.onCapture = { _ in desktop.bounds = CGRect(x: 320, y: 0, width: 320, height: 200) }
        }
        let reply = await tools(probe: { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }).call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "start_x": 56, "start_y": 56, "seconds": 1],
        ]])
        #expect(presenter.asked == 1)
        // The card is only reached through the gate, so a second capture happens once the delay counts.
        #expect(reply["isError"] as? Bool == true)
        #expect(desktop.performed.isEmpty)
    }

    @Test func clickWhenAfterACardDoesNotClickThePlaceTheTargetJustLeft() async throws {
        let first = CGRect(x: 80, y: 80, width: 32, height: 32)
        let asked = CGRect(x: 112, y: 80, width: 32, height: 32)
        let moved = CGRect(x: 96, y: 112, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(first, 0)], [(asked, 0)]]
        presenter.says = .yes
        presenter.onConfirm = { [desktop] in desktop.setScript([[(moved, 0)]]) }
        _ = await tools(probe: { action in
            if case let .click(x, _, _, _, _) = action, x > 120 { return ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }
            return nil
        }).call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 2, "seconds": 3]]])
        #expect(presenter.asked == 1)
        guard desktop.performed.count == 2, case let .click(x, y, _, _, _) = desktop.performed[1] else {
            Issue.record("expected two clicks"); return
        }
        #expect(abs(x - 112) <= 6 && abs(y - 128) <= 6)
    }

    @Test func clickWhenClicksWhereTheTargetIsNowWhenItMovesBesideItself() async throws {
        let first = CGRect(x: 80, y: 80, width: 32, height: 32)
        let second = CGRect(x: 112, y: 80, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(first, 0)], [(second, 0)]]
        let reply = await tools().call("act", ["actions": [["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 2, "seconds": 3]]])
        #expect(words(reply).contains("clicked 2 of 2 times."))
        guard desktop.performed.count == 2, case let .click(x, y, _, _, _) = desktop.performed[1] else {
            Issue.record("expected two clicks"); return
        }
        #expect(abs(x - 128) <= 6 && abs(y - 96) <= 6)
    }

    @Test func clickWhenStartIsRefusedWhenTheGateRefuses() async throws {
        let startBox = CGRect(x: 40, y: 40, width: 32, height: 32)
        desktop.script = [[(startBox, 0)]]
        let reply = await tools(probe: { _ in ActionTarget(app: "x", role: "AXButton", names: ["Send"]) }).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "start_x": 56, "start_y": 56, "times": 1, "seconds": 3],
        ]])
        #expect(presenter.asked == 1)
        #expect(desktop.performed.isEmpty)
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("clicked 0 of 1 times"))
    }

    @Test func nameHintRateLimitAndSuppressions() {
        var hint = NameHint()
        let t0 = Date(timeIntervalSince1970: 1_000)
        func shows(after seconds: TimeInterval = 0, working: Bool = false, dictating: Bool = false, dontInterrupt: Bool = false,
                   typing: Bool = false, listening: Bool = false, locked: Bool = false,
                   handsFree: Bool = true, speaking: Bool = false) -> Bool {
            hint.shouldShow(now: t0.addingTimeInterval(seconds), working: working, dictating: dictating, dontInterrupt: dontInterrupt,
                            typing: typing, listening: listening, locked: locked, handsFree: handsFree, speaking: speaking)
        }
        // Suppressed states do not consume the cooldown.
        let suppressed = [
            shows(working: true), shows(dictating: true), shows(dontInterrupt: true),
            shows(typing: true), shows(listening: true), shows(locked: true),
            shows(handsFree: false), shows(speaking: true),
        ]
        let results = [shows(), shows(after: 59), shows(after: 60)]
        #expect(suppressed == Array(repeating: false, count: 8))
        #expect(results == [true, false, true])
    }

    @Test func clickWhenRechecksAfterConfirmationAndSkipsVanishedSpot() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        let spotB = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)]]
        presenter.says = .yes
        presenter.onConfirm = { [desktop] in
            desktop.setScript([[], [(spotB, 0)]])
        }
        let reply = await tools(probe: { action in
            if case let .click(x, _, _, _, _) = action, x < 100 {
                return ActionTarget(app: "x", role: "AXButton", names: ["Send"])
            }
            return nil
        }).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3],
        ]])
        #expect(presenter.asked == 1)
        #expect(reply["isError"] as? Bool != true)
        try #require(desktop.performed.count == 1)
        guard case let .click(x, y, _, _, _) = desktop.performed[0] else {
            Issue.record("expected a click"); return
        }
        #expect(abs(x - 216) <= 8 && abs(y - 136) <= 8)
    }

    @Test func clickWhenRechecksAfterLongWaitAndSkipsVanishedSpot() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        let spotB = CGRect(x: 200, y: 120, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)]]
        let reply = await tools(probe: { [desktop] action in
            if case let .click(x, _, _, _, _) = action, x < 100 {
                desktop.setScript([[], [(spotB, 0)]])
                try? await Task.sleep(nanoseconds: 1_150_000_000)
            }
            return nil
        }).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3],
        ]])
        #expect(reply["isError"] as? Bool != true)
        try #require(desktop.performed.count == 1)
        guard case let .click(x, y, _, _, _) = desktop.performed[0] else {
            Issue.record("expected a click"); return
        }
        #expect(abs(x - 216) <= 8 && abs(y - 136) <= 8)
    }

    @Test func watchStopsWhenAnotherAppCoversRegion() async throws {
        var checks = 0
        desktop.script = [[]]
        let reply = await tools(windowOwner: { _ in
            checks += 1
            return checks >= 5 ? 99 : 42
        }).call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 5],
        ]])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("another app's window covered"))
    }

    @Test func clickWhenStopsAndDoesNotClickWhenAnotherAppCoversRegion() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        var covered = false
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)]]
        desktop.onCapture = { n in if n >= 10 { covered = true } }
        let reply = await tools(windowOwner: { _ in covered ? 99 : 42 }).call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3],
        ]])
        #expect(reply["isError"] as? Bool == true)
        #expect(words(reply).contains("another app's window covered"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func topOwnerSkipsGlideAndPassThroughWindows() {
        let box = CGRect(x: 0, y: 0, width: 200, height: 200).dictionaryRepresentation
        let windows: [[String: Any]] = [
            [kCGWindowOwnerPID as String: getpid(), kCGWindowOwnerName as String: "Glide", kCGWindowBounds as String: box, kCGWindowAlpha as String: 1.0],
            [kCGWindowOwnerPID as String: pid_t(10), kCGWindowOwnerName as String: "Dock", kCGWindowBounds as String: box, kCGWindowAlpha as String: 1.0],
            [kCGWindowOwnerPID as String: pid_t(99), kCGWindowOwnerName as String: "Other", kCGWindowBounds as String: box, kCGWindowAlpha as String: 0.0],
            [kCGWindowOwnerPID as String: pid_t(77), kCGWindowOwnerName as String: "Safari", kCGWindowBounds as String: box, kCGWindowAlpha as String: 1.0],
            [kCGWindowOwnerPID as String: pid_t(42), kCGWindowOwnerName as String: "Notes", kCGWindowBounds as String: box, kCGWindowAlpha as String: 1.0],
        ]
        #expect(AXAccess.topOwner(at: CGPoint(x: 50, y: 50), in: windows) == 77)
        #expect(AXAccess.topOwner(at: CGPoint(x: 300, y: 300), in: windows) == nil)
    }

    /// An app is asked directly only where the window list alone says which app it is.
    @Test func anAppIsAskedDirectlyAwayFromMenusPanelsAndTheDock() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        func window(_ pid: pid_t, layer: Int, _ frame: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowOwnerName as String: "App", kCGWindowBounds as String: frame.dictionaryRepresentation,
             kCGWindowAlpha as String: 1.0, kCGWindowLayer as String: layer]
        }
        let windows = [window(5, layer: 101, CGRect(x: 600, y: 300, width: 100, height: 100)), window(77, layer: 0, display)]
        #expect(AXAccess.plainOwner(at: CGPoint(x: 400, y: 400), in: windows, display: display) == 77)
        #expect(AXAccess.plainOwner(at: CGPoint(x: 650, y: 350), in: windows, display: display) == nil, "an open menu is on top")
        for edge in [CGPoint(x: 400, y: 10), CGPoint(x: 400, y: 990), CGPoint(x: 10, y: 400), CGPoint(x: 990, y: 400)] {
            #expect(AXAccess.plainOwner(at: edge, in: windows, display: display) == nil)
        }
    }

    @Test func captureRestartResetsRestingPictureWithoutReportingChange() async throws {
        let spotA = CGRect(x: 40, y: 40, width: 32, height: 32)
        desktop.script = Array(repeating: [], count: 10) + [[(spotA, 0)]]
        desktop.onCapture = { [desktop] n in if n == 10 { desktop.generation = 1 } }
        let watched = await tools().call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 320, "height": 200, "seconds": 1],
        ]])
        #expect(watched["isError"] as? Bool != true)
        #expect(words(watched).contains("nothing changed there."))

        desktop.generation = 0
        desktop.setScript(Array(repeating: [], count: 10) + [[(spotA, 0)]])
        let clicked = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 1],
        ]])
        #expect(clicked["isError"] as? Bool == true)
        #expect(words(clicked).contains("clicked 0 of 1 times"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func tooSmallRegionOrTargetNamesMinimumSize() async throws {
        let tooSmallWatch = await tools().call("act", ["actions": [
            ["do": "watch", "x": 0, "y": 0, "width": 8, "height": 8, "seconds": 1],
        ]])
        #expect(tooSmallWatch["isError"] as? Bool == true)
        let watchMsg = words(tooSmallWatch)
        #expect(watchMsg.contains("8 cells") && watchMsg.contains("4x4") && watchMsg.contains("128"))

        let tooSmallClickWhen = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 10, "height": 10, "seconds": 1],
        ]])
        #expect(tooSmallClickWhen["isError"] as? Bool == true)
        #expect(words(tooSmallClickWhen).contains("128"))

        let clippedSmall = await tools().call("act", ["actions": [
            ["do": "watch", "x": 316, "y": 0, "width": 8, "height": 20, "seconds": 1],
        ]])
        #expect(clippedSmall["isError"] as? Bool == true)
        #expect(words(clippedSmall).contains("128"))

        let tinyTarget = CGRect(x: 40, y: 40, width: 6, height: 6)
        desktop.script = Array(repeating: [], count: 10) + [[(tinyTarget, 0)]]
        let timeout = await tools().call("act", ["actions": [
            ["do": "click_when", "x": 0, "y": 0, "width": 320, "height": 200, "times": 1, "seconds": 3],
        ]])
        #expect(timeout["isError"] as? Bool == true)
        let timeoutMsg = words(timeout)
        #expect(timeoutMsg.contains("8 cells") && timeoutMsg.contains("4x4") && timeoutMsg.contains("128"))
        #expect(desktop.performed.isEmpty)
    }

    @Test func pollIntervalSlowsInLowPowerOrSeriousThermal() {
        #expect(Tools.pollInterval(lowPower: false, thermal: .nominal) == 40_000_000)
        #expect(Tools.pollInterval(lowPower: false, thermal: .fair) == 40_000_000)
        #expect(Tools.pollInterval(lowPower: true, thermal: .nominal) == 80_000_000)
        #expect(Tools.pollInterval(lowPower: false, thermal: .serious) == 80_000_000)
        #expect(Tools.pollInterval(lowPower: false, thermal: .critical) == 80_000_000)
    }

    @Test func agentDescribesWatchAndClickWhenAsWatchingTheScreen() {
        #expect(Agent.describe("mcp__glide__act", ["actions": [["do": "watch"]]]) == "Watching the screen")
        #expect(Agent.describe("mcp__glide__act", ["actions": [["do": "click_when"]]]) == "Watching the screen")
    }
}
