import AppKit
import SwiftUI

extension ConnectionState {
    var chip: StatusChip.Kind {
        switch self {
        case .connected: return .ok
        case .checking: return .busy
        case .notSetUp, .notChecked: return .neutral
        case .keyRejected: return .error
        case .signInNeeded, .notInstalled, .updateNeeded, .cantReach, .limitReached, .noAnswer: return .warn
        }
    }

    /// Ready to be picked. A used-up limit comes back by itself.
    var canUse: Bool { whyNot == nil }

    /// What to do before it can be picked. Nil when it can.
    var whyNot: String? {
        switch self {
        case .connected, .limitReached: return nil
        case .notSetUp: return "Set this up first."
        case .notChecked: return "Check it first."
        case .checking: return "Wait for the check to finish."
        case .signInNeeded: return "Sign in first."
        case .notInstalled: return "Install it first."
        case .updateNeeded: return "Update it first."
        case .keyRejected: return "Its key was rejected. Add a new one first."
        case .cantReach: return "Glide can't reach it. Check it again first."
        case .noAnswer: return "The last check didn't work. Check it again first."
        }
    }
}

extension Connection {
    /// Who gets the screenshots and the request. `account` is what the last check said about who pays.
    func recipient(customAddress: String, account: String? = nil) -> String {
        switch self {
        case .claudeCode, .apiKey: return "Your screen and requests go to Anthropic."
        case .terminalSetup:
            let known = ["Bedrock": "Amazon", "Vertex": "Google", "Foundry": "Microsoft"].first { account?.contains($0.key) == true }?.value
            return "Your screen and requests go to \(known ?? "the service you set up in Terminal")."
        case .bedrock: return "Your screen and requests go to Amazon."
        case .codex: return "Your screen and requests go to OpenAI."
        case .antigravity: return "Your screen and requests go to Google."
        case .custom:
            guard let host = KeyCheck.address(customAddress).flatMap({ URL(string: $0)?.host }) else {
                return "Your screen and requests go to the server you enter."
            }
            // Such a server may still pass them on, so this does not promise that they stay here.
            let here = host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
            return "Your screen and requests go to \(here ? "a server on this Mac" : host)."
        }
    }
}

/// What is typed on the detail cards and not saved yet. Kept while the user looks at another connection.
struct ConnectionDrafts: Equatable {
    /// A typed key replaces the saved one only after Replace, so an empty field never means "no key" by accident.
    struct Key: Equatable {
        var typed = ""
        var replacing = false

        /// What to hand to a save: nil keeps the saved key.
        func value(saved: Bool) -> String? { saved && !replacing ? nil : typed.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var apiKey = Key()
    var bedrock = BedrockSetup()
    var bedrockKey = Key()
    var address = ""
    var model = ""
    var serverKey = Key()

    /// A typed key was meant for the server it was typed for, so it does not go along to another one.
    mutating func choose(_ server: ServerPreset) {
        address = server.address
        model = ""
        serverKey = .init()
    }

    /// Whether there is enough to test. `saved`: a key for this connection is in the Keychain.
    func canTest(_ connection: Connection, saved: Bool) -> Bool {
        func filled(_ text: String?) -> Bool { text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        switch connection {
        case .apiKey: return filled(apiKey.value(saved: saved))
        case .bedrock:
            return bedrock.signIn == .profile ? filled(bedrock.profile) : filled(bedrock.region) && (bedrockKey.value(saved: saved).map(filled) ?? true)
        case .custom: return filled(address)
        default: return false
        }
    }
}

/// The ways to connect. A click on one opens its details under its row, one at a time.
struct ConnectionView: View {
    @ObservedObject var connections: Connections
    @State private var open: Connection?
    @State private var drafts: ConnectionDrafts
    /// Connections checked again after a failed test: what that test said no longer matters.
    @State private var testIsOld: Set<Connection> = []
    /// The address the known model list came from.
    @State private var listedAddress: String?
    @State private var profiles: [String] = []
    @State private var removing: Connection?
    @AppStorage(Theme.key) private var theme = Theme.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(connections: Connections? = nil, open: Connection? = nil) {
        let connections = connections ?? .shared
        self.connections = connections
        _open = State(initialValue: open)
        _drafts = State(initialValue: ConnectionDrafts(bedrock: connections.bedrock, address: connections.customAddress, model: connections.customModel))
        _listedAddress = State(initialValue: KeyCheck.address(connections.customAddress))
    }

    /// Read only by the details, which are there only while one is open.
    private var viewed: Connection { open ?? .claudeCode }
    private var busy: Bool { connections.busy.contains(viewed) }

    var body: some View {
        ScrollViewReader { page in
            list.onChange(of: open) { _, opened in
                guard let opened else { return }
                // Closing a tall one above can push the clicked row out of sight. Only once the new layout is there.
                DispatchQueue.main.async {
                    withAnimation(Motion.scroll(reduceMotion: reduceMotion)) { page.scrollTo(opened) }
                }
            }
        }
        .confirmationDialog("Remove this key?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { connection in
            Button("Remove", role: .destructive) {
                testIsOld.remove(connection)
                Task { await connections.removeKey(connection) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Glide forgets it, and can't use this connection until you add a key again.")
        }
    }

    // MARK: The list

    private var list: some View {
        SettingsCard("Connection", footer: "Click a circle to choose what Glide uses. Click a row to see its details.") {
            automaticRow
            CardDivider()
            ForEach(connections.shown) { connection in
                VStack(alignment: .leading, spacing: 0) {
                    row(connection).id(connection)
                    if connection == open { detail }
                }
                .background {
                    if connection == open { RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(DS.hover) }
                }
                CardDivider()
            }
            SettingsRow("Find what's on this Mac", detail: "Glide also looks when you open this page.") {
                BusyButton("Check this Mac", busy: !connections.busy.isDisjoint(with: [.claudeCode, .codex, .antigravity])) {
                    testIsOld.formUnion([.claudeCode, .codex, .antigravity])
                    Task { await connections.checkThisMac() }
                }
                .buttonStyle(.glideSecondary(minWidth: 124))
            }
        }
    }

    private static let rowHeight: CGFloat = 48

    private func circle(_ on: Bool, blocked: Bool = false) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : blocked ? "circle.dashed" : "circle").font(.system(size: 14))
            .foregroundStyle(on ? theme.ink : blocked ? DS.disabled : DS.secondary)
            .frame(width: 18)
            .padding(.horizontal, DS.Space.m)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(title).font(DS.Font.body).foregroundStyle(DS.text)
            Text(detail).font(DS.Font.caption).foregroundStyle(DS.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var automaticRow: some View {
        Button { connections.useAutomatic() } label: {
            HStack(spacing: 0) {
                circle(connections.isAutomatic)
                words("Automatic", connections.chosen.flatMap { connections.isAutomatic ? "Glide picks. It uses \($0.name) now" : nil }
                    ?? "Claude if it is signed in, otherwise Antigravity")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRow()
        .accessibilityAddTraits(connections.isAutomatic ? .isSelected : [])
    }

    private func show(_ connection: Connection?) {
        withAnimation(Motion.disclosure(reduceMotion: reduceMotion)) { open = connection }
    }

    /// The circle chooses; the rest of the row opens and closes its details. The circle of one that can't be used yet opens them.
    private func row(_ connection: Connection) -> some View {
        let picked = connections.chosen == connection && !connections.isAutomatic, state = connections.state(connection)
        let isOpen = connection == open
        return HStack(spacing: 0) {
            Button {
                if state.canUse { connections.use(connection) } else { show(connection) }
            } label: { circle(picked, blocked: !state.canUse) }
                .buttonStyle(.plain)
                .hoverRow()
                .help(picked ? "Glide uses this one" : state.whyNot.map { "You can't use this yet. \($0)" } ?? "Use this for your next request")
                .accessibilityLabel(picked || state.canUse ? "Use \(connection.name)" : "Show why you can't use \(connection.name) yet")
                .accessibilityAddTraits(picked ? .isSelected : [])
            Button { show(isOpen ? nil : connection) } label: {
                HStack(spacing: DS.Space.s) {
                    words(connection.name, connection.detail)
                    StatusChip(state.chip, state.label)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                }
                .padding(.trailing, DS.Space.m)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverRow()
            .help(isOpen ? "Hide its details" : "Show its details")
            .accessibilityLabel("\(connection.name), \(connection.detail)")
            .accessibilityValue("\(state.label)\(picked ? ", in use" : ""), \(isOpen ? "Open" : "Closed")")
        }
    }

    // MARK: The details

    private var detail: some View {
        let recipient = viewed.recipient(customAddress: drafts.address, account: connections.results[viewed]?.account)
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                switch viewed {
                case .apiKey: apiKeyFields
                case .bedrock: bedrockFields
                case .custom: customFields
                case .claudeCode, .terminalSetup, .codex, .antigravity: program
                }
            }
            .blockedCursor()
            .disabled(busy)
            CardDivider()
            result
            actions
            Text(viewed.keychainService == nil ? recipient : "\(recipient) Glide keeps the key in your Mac's Keychain.")
                .font(DS.Font.caption).foregroundStyle(DS.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Space.m)
                .padding(.bottom, DS.Space.m)
        }
    }

    private var program: some View {
        let found = connections.results[viewed]
        return SettingsRow("Found at") {
            Text(found?.path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? (found == nil ? "Not looked for yet" : "Not found"))
                .font(DS.Font.label).foregroundStyle(DS.secondary)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .frame(width: 320, alignment: .trailing)
                .help(found?.path ?? "")
        }
    }

    @ViewBuilder private var apiKeyFields: some View {
        keyRow("API key", .apiKey, $drafts.apiKey, saved: connections.savedKeys[.apiKey], page: Connection.apiKey.keyPage)
        CardDivider()
        SettingsRow("Needs Claude Code on this Mac", detail: "It's free. You don't have to sign in to Claude.") { EmptyView() }
    }

    @ViewBuilder private var bedrockFields: some View {
        let usesProfile = drafts.bedrock.signIn == .profile
        SettingsRow("Sign in with") {
            Picker("Sign in with", selection: $drafts.bedrock.signIn) {
                Text("Bedrock API key").tag(BedrockSetup.SignIn.apiKey)
                Text("AWS profile").tag(BedrockSetup.SignIn.profile)
            }
            .themedSegments().menuWidth(240)
        }
        CardDivider()
        if usesProfile {
            SettingsRow("Profile", detail: "Testing sends a short message to each model, which may cost a little.", detailLines: 2) {
                fieldWithMenu("Profile", $drafts.bedrock.profile, prompt: "default", choices: profiles.map { ($0, $0) }, none: "No AWS profiles on this Mac")
            }
            .task { profiles = await connections.awsProfiles() }
        } else {
            keyRow("API key", .bedrock, $drafts.bedrockKey, saved: connections.savedKeys[.bedrock], page: Connection.bedrock.keyPage)
        }
        CardDivider()
        SettingsRow("Region") {
            GlideField("Region", text: $drafts.bedrock.region, prompt: usesProfile ? "The profile's own" : "us-east-1").frame(width: Self.wide)
        }
        CardDivider()
        SettingsRow("Model", detail: "Leave empty for the usual one.") {
            fieldWithMenu("Model", $drafts.bedrock.model, prompt: "us.anthropic.claude-…", choices: choices(.bedrock), none: "The list comes with the first test")
        }
        CardDivider()
        SettingsRow("Fast model", detail: "For simple requests. Optional.") {
            fieldWithMenu("Fast model", $drafts.bedrock.fastModel, prompt: "Same as the model", choices: choices(.bedrock), none: "The list comes with the first test")
        }
    }

    @ViewBuilder private var customFields: some View {
        let preset = ServerPreset.of(drafts.address)
        SettingsRow("Server") {
            Picker("Server", selection: Binding(get: { preset }, set: { picked in
                guard picked != preset else { return }
                drafts.choose(picked)
            })) {
                ForEach(ServerPreset.allCases) { Text($0.name).tag($0) }
            }
            .themedSegments().menuWidth(320)
        }
        CardDivider()
        SettingsRow("Server address") {
            GlideField("Server address", text: $drafts.address, prompt: "http://localhost:11434").frame(width: Self.wide)
        }
        CardDivider()
        keyRow("Key", .custom, $drafts.serverKey, saved: savedServerKey, page: preset.keyPage, prompt: preset.needsKey ? "Paste your key" : "Leave empty if it needs none")
        CardDivider()
        SettingsRow("Model name", detail: "Pick one that can see pictures.",
                    more: "Glide works from pictures of your screen. A model that only reads text can't see them and will guess. With OpenRouter, Claude models work best.") {
            fieldWithMenu("Model name", $drafts.model, prompt: "Pick after a test", choices: listedAddress == KeyCheck.address(drafts.address) ? choices(.custom) : [],
                          none: "Press Test and save to read the server's list")
        }
    }

    /// The saved key belongs to one server and is never offered for another.
    private var savedServerKey: Connections.SavedKey? {
        KeyCheck.address(drafts.address) == KeyCheck.address(connections.customAddress) ? connections.savedKeys[.custom] : nil
    }

    private static let wide: CGFloat = 300

    private func choices(_ connection: Connection) -> [(id: String, name: String)] {
        connections.models(connection).filter { $0.suitsGlide != false }.map { ($0.id, $0.name) }
    }

    private func fieldWithMenu(_ title: String, _ text: Binding<String>, prompt: String, choices: [(id: String, name: String)], none: String) -> some View {
        HStack(spacing: DS.Space.s) {
            GlideField(title, text: text, prompt: prompt)
            Menu("Choose") {
                ForEach(choices, id: \.id) { choice in Button(choice.name) { text.wrappedValue = choice.id } }
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(.glideSecondary)
            .fixedSize()
            .disabled(choices.isEmpty)
            .help(choices.isEmpty ? none : "Choose from the list")
        }
        .frame(width: Self.wide)
    }

    private func keyRow(_ title: String, _ connection: Connection, _ key: Binding<ConnectionDrafts.Key>, saved: Connections.SavedKey?, page: URL?,
                        prompt: String = "Paste your key") -> some View {
        SettingsRow(title) {
            HStack(spacing: DS.Space.s) {
                if let saved, !key.wrappedValue.replacing {
                    Text("••••••••\(saved.ending.map { " \($0)" } ?? "")").font(DS.Font.body).foregroundStyle(DS.secondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(saved.ending.map { "\(title), saved, ends in \($0)" } ?? "\(title), saved")
                    Button("Replace") { key.wrappedValue.replacing = true }.buttonStyle(.glideSecondary).accessibilityLabel("Replace the \(title)")
                    Button("Remove", role: .destructive) { removing = connection }.buttonStyle(.glideSecondary).accessibilityLabel("Remove the \(title)")
                } else {
                    GlideField(title, text: key.typed, prompt: prompt, secure: true)
                    if saved != nil {
                        Button("Cancel") { key.wrappedValue = .init() }.buttonStyle(.glideSecondary)
                    } else if let page {
                        Button("Get a key") { NSWorkspace.shared.open(page) }.buttonStyle(.glideSecondary)
                    }
                }
            }
            .frame(width: Self.wide, height: DS.Size.control)
        }
    }

    // MARK: Result and buttons

    private var outcome: KeyCheck.Outcome? { testIsOld.contains(viewed) ? nil : connections.outcomes[viewed] }

    private var said: (text: String, colour: Color) {
        if busy { return (viewed.keychainService == nil ? "Checking…" : "Testing…", DS.secondary) }
        let found = connections.results[viewed]
        if let outcome, !(outcome.works && found?.ready == false) {
            if case .needsModel = outcome { return (outcome.message, DS.text) }
            return (outcome.message, outcome.works ? DS.ok : DS.error)
        }
        guard let found else {
            return (connections.isSetUp(viewed) ? "Not checked yet. Press Check to see if it works." : "Fill this in, then press Test and save.", DS.secondary)
        }
        guard found.ready else { return ([found.message, advice].compactMap { $0 }.joined(separator: " "), DS.warn) }
        let checked = found.checkedAt.map { " Checked \(Calendar.current.isDateInToday($0) ? "today at \($0.formatted(date: .omitted, time: .shortened))" : $0.formatted(date: .abbreviated, time: .shortened))." }
        return (found.message + (checked ?? ""), DS.secondary)
    }

    private var advice: String? {
        switch connections.fixTitle(viewed) {
        case "Sign in", "Update": return "Terminal opens. Follow the steps there, then come back."
        case "Install": return "Install opens the download page."
        default: return nil
        }
    }

    /// Room for two lines whatever it says, so nothing below moves during a test.
    private var result: some View {
        HStack(spacing: DS.Space.m) {
            Text(said.text).font(DS.Font.caption).foregroundStyle(said.colour)
                .lineLimit(2, reservesSpace: true)
                .textSelection(.enabled)
                .help(said.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if busy {
                    Button("Stop") { connections.cancel(viewed) }
                } else if outcome?.canSaveAnyway == true {
                    Button("Save anyway") { save(anyway: true) }
                } else {
                    CopyButton("Copy details") { connections.copyDetails(viewed) }
                        .id(viewed)
                        .disabled(connections.results[viewed] == nil)
                        .help(connections.results[viewed] == nil ? "Nothing to copy until this has been checked." : "Copies what this check did, to send to whoever helps you")
                }
            }
            .buttonStyle(.glideSecondary)
            .frame(width: 104, height: DS.Size.control, alignment: .trailing)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.top, DS.Space.s)
    }

    private var actions: some View {
        let state = connections.state(viewed), hasFields = viewed.keychainService != nil
        // On Automatic the one in use can still be pressed, which makes it the choice.
        let fixed = connections.chosen == viewed && !connections.isAutomatic
        let canTest = drafts.canTest(viewed, saved: saved(viewed) != nil)
        let wait = busy ? ConnectionState.checking.whyNot : nil
        return HStack(spacing: DS.Space.s) {
            if hasFields {
                Button("Test and save") { save(anyway: false) }
                    .buttonStyle(GlideButtonStyle(primary: true, minWidth: 108))
                    .disabled(busy || !canTest)
                    .help(wait ?? (canTest ? "" : "Fill in the fields above first."))
            }
            Button(fixed ? "In use" : "Use this") { connections.use(viewed) }
                .buttonStyle(GlideButtonStyle(primary: !hasFields && !fixed && state.canUse, minWidth: 80))
                .disabled(busy || fixed || !state.canUse)
                .help(fixed ? "Glide uses this one" : state.whyNot ?? "Use this for your next request")
            BusyButton("Check", busy: busy) {
                testIsOld.insert(viewed)
                Task { [viewed] in await connections.check(viewed) }
            }
            .buttonStyle(.glideSecondary)
            .disabled(!connections.isSetUp(viewed))
            .help(wait ?? (connections.isSetUp(viewed) ? "" : "Set this up first."))
            Spacer(minLength: 0)
            if let title = connections.fixTitle(viewed) {
                Button(title) { connections.fix(viewed) }
                    .buttonStyle(GlideButtonStyle(primary: !hasFields, minWidth: 80))
                    .disabled(busy)
                    .help(wait ?? "")
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.m)
    }

    private func saved(_ connection: Connection) -> Connections.SavedKey? {
        connection == .custom ? savedServerKey : connections.savedKeys[connection]
    }

    private func save(anyway: Bool) {
        let connection = viewed, typed = drafts, hasKey = saved(connection) != nil
        testIsOld.remove(connection)
        Task {
            var outcome: KeyCheck.Outcome?
            switch connection {
            case .apiKey: outcome = await connections.save(apiKey: typed.apiKey.typed, anyway: anyway)
            case .bedrock: outcome = await connections.save(bedrock: typed.bedrock, key: typed.bedrockKey.value(saved: hasKey), anyway: anyway)
            case .custom:
                outcome = await connections.save(server: typed.address, model: typed.model, key: typed.serverKey.value(saved: hasKey), anyway: anyway)
                if outcome?.models.isEmpty == false { listedAddress = KeyCheck.address(typed.address) }
            default: return
            }
            guard let outcome, outcome.works || (anyway && outcome.canSaveAnyway) else { return }
            // Saved, so the typed key leaves the screen.
            switch connection {
            case .apiKey: drafts.apiKey = .init()
            case .bedrock: drafts.bedrockKey = .init()
            default: drafts.serverKey = .init()
            }
        }
    }
}

// MARK: - Fields

/// A one-line text field that looks like one, with the theme's ring while it has the keyboard.
struct GlideField: View {
    let title: String
    @Binding var text: String
    var prompt: String
    var secure: Bool
    /// The prompt is what applies while the field is empty, so it reads as a value until the user types.
    var promptIsValue: Bool
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, prompt: String = "", secure: Bool = false, promptIsValue: Bool = false) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.secure = secure
        self.promptIsValue = promptIsValue
    }

    var body: some View {
        Group {
            if secure {
                SecureField(title, text: $text, prompt: Text(""))
            } else {
                TextField(title, text: $text, prompt: Text(""))
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .truncationMode(.tail)
        .multilineTextAlignment(.leading)
        .focused($focused)
        .accessibilityHint(text.isEmpty ? prompt : "")
        // Drawn here: a plain field shows its own prompt in the text colour, as if it was typed in.
        .overlay(alignment: .leading) {
            if text.isEmpty { Text(prompt).foregroundStyle(promptIsValue && !focused ? DS.text : DS.secondary).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .font(DS.Font.body)
        .padding(.horizontal, DS.Space.s)
        .frame(height: DS.Size.control)
        .fieldSurface(focused: focused)
    }
}

/// A box for several lines, in the same look.
struct GlideTextBox: View {
    let title: String
    @Binding var text: String
    let height: CGFloat
    let prompt: String
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, height: CGFloat, prompt: String = "") {
        self.title = title
        _text = text
        self.height = height
        self.prompt = prompt
    }

    var body: some View {
        TextEditor(text: $text)
            .font(DS.Font.body)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .focused($focused)
            // Tab leaves the box, as in `CommandText`. Shift-Tab arrives as its own character.
            .onKeyPress(characters: CharacterSet(charactersIn: "\t\u{19}"), phases: .down) { press in
                guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                if press.modifiers.contains(.shift) { NSApp.keyWindow?.selectPreviousKeyView(nil) } else { NSApp.keyWindow?.selectNextKeyView(nil) }
                return .handled
            }
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                // 5 pt is the text view's own margin.
                if text.isEmpty { Text(prompt).font(DS.Font.body).foregroundStyle(DS.secondary).padding(.horizontal, 5).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .accessibilityHint(text.isEmpty ? prompt : "")
            .padding(.vertical, DS.Space.s)
            .padding(.horizontal, DS.Space.xs)
            .fieldSurface(focused: focused)
            .accessibilityLabel(title)
    }
}

extension View {
    func fieldSurface(focused: Bool) -> some View { modifier(FieldSurface(focused: focused)) }
}

private struct FieldSurface: ViewModifier {
    let focused: Bool
    @AppStorage(Theme.key) private var theme = Theme.standard
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        content
            // The card around a field may set a quieter colour for its own notes.
            .foregroundStyle(DS.text)
            .tint(theme.ink)
            .background(DS.field, in: shape)
            .overlay(shape.strokeBorder(focused ? theme.ink : DS.controlStroke, lineWidth: focused ? 2 : 1).allowsHitTesting(false))
            .opacity(enabled ? 1 : 0.6)
    }
}

// MARK: - The AI page

struct AISettings: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var connections = Connections.shared
    @State private var instructions = Prefs.instructions
    @State private var codexModel = Prefs.codexModel
    /// Found by Codex this time; until then, the ones it named last time.
    @State private var codexModels: [KeyCheck.Model]?
    @State private var codexListFailed = false

    /// The saved model stays in the menu when Codex no longer names it.
    private var codexChoices: [KeyCheck.Model] {
        let found = codexModels ?? connections.models(.codex)
        return codexModel.isEmpty || found.contains { $0.id == codexModel } ? found : found + [.init(id: codexModel, name: codexModel)]
    }

    private var provider: Provider { connections.chosen?.provider ?? .claude }
    /// Codex and Antigravity get only Glide's own tools.
    private var hasOwnTools: Bool { connections.usesClaudeCode }
    private var hasWeb: Bool { provider != .codex && connections.chosen?.hasWebSearch != false }

    private var abilityNote: String? {
        switch provider {
        case .codex: return "With Codex, terminal commands, file edits, web search and helpers are always off."
        case .antigravity: return "With Antigravity, terminal commands, file edits and helpers are always off. With web search off, it is asked not to search but can't be fully stopped."
        default: return hasWeb ? nil : "Amazon Bedrock has no web search."
        }
    }

    var body: some View {
        SettingsPage {
            ConnectionView(connections: connections).settingsSection(.connection, model)
                .task { await connections.checkIfDue() }
            ConnectorsLink(title: "Use Glide from your terminal", model: model)
            thinking.settingsSection(.model, model)
            abilities.settingsSection(.abilities, model)
            SettingsCard("Always keep in mind", footer: "For example: my browser is Chrome. Sign emails as Sam. Reply in English.") {
                GlideTextBox("Always keep in mind", text: $instructions, height: 76).padding(DS.Space.m)
            }
            .onChange(of: instructions) { _, new in Prefs.instructions = new }
            .settingsSection(.mind, model)
            AppNotesSection().settingsSection(.appNotes, model)
        }
    }

    @ViewBuilder private func bedrockModel(_ options: [ChatModel.Option]) -> some View {
        let hasFast = options.count > 1
        let usesFast = hasFast && Prefs.model == ModelTier.fast
        SettingsRow("Model", detail: hasFast ? "These are the models you set for Bedrock." : "Uses the model you set for Bedrock.") {
            if hasFast {
                Picker("Model", selection: model.binding({ ChatModel.onBedrock(Prefs.model, options) }, { [model] in
                    Prefs.model = $0
                    model.modelChanged(ChatModel.title(of: $0))
                })) {
                    ForEach(options, id: \.id) { Text($0.title).tag($0.id) }
                }
                .menuWidth()
            } else {
                Text(connections.bedrock.model).foregroundStyle(DS.secondary).lineLimit(1).truncationMode(.middle)
                    .frame(width: 200, alignment: .trailing).help(connections.bedrock.model)
            }
        }
        CardDivider()
        Toggle(isOn: model.binding({ Prefs.fastModelForSimple }, { Prefs.fastModelForSimple = $0 }, while: hasFast && !usesFast)) {
            SettingsLabel("Use a faster, cheaper model for simple requests", detail: !hasFast ? "Set a fast model for Bedrock first."
                            : usesFast ? "You already use the fast model." : "Open, scroll or play use the fast model. Anything harder uses your model.")
        }
        .disabled(!hasFast || usesFast)
        CardDivider()
    }

    private var thinking: some View {
        SettingsCard("Model") {
            if provider == .claude, let bedrock = ChatModel.bedrock() {
                bedrockModel(bedrock)
            } else if provider == .claude {
                SettingsRow("Model", detail: "Sonnet is fast and accurate. Opus for the hardest tasks.",
                            more: "Sonnet is fast and accurate. Opus for the hardest tasks. Opus plan: Opus plans long jobs and Sonnet does the steps. Haiku makes more mistakes. You can also change it in Chat. The new model takes over from your next message, with a short summary of the chat.",
                            detailLines: 2) {
                    Picker("Model", selection: model.binding({ Prefs.model }, { [model] in
                        Prefs.model = $0
                        model.modelChanged(ChatModel.title(of: $0))
                    })) {
                        Text("Haiku").tag("haiku")
                        Text("Sonnet (recommended)").tag("sonnet")
                        Text("Opus").tag("opus")
                        Text("Opus plan").tag(ModelTier.opusPlan)
                    }
                    .menuWidth()
                }
                CardDivider()
                Toggle(isOn: model.binding({ Prefs.fastModelForSimple }, { Prefs.fastModelForSimple = $0 }, while: Prefs.model != ModelTier.fast)) {
                    SettingsLabel("Use a faster, cheaper model for simple requests", detail: Prefs.model == ModelTier.fast ? "You already use Haiku, the fastest model."
                                    : "Open, scroll or play use Haiku. Anything harder uses your model.")
                }
                .disabled(Prefs.model == ModelTier.fast)
                CardDivider()
            } else if provider == .codex {
                SettingsRow("Model", detail: codexListFailed ? "Codex didn't list its models. Check Codex above, then open this page again."
                    : "Keep Codex's default if you're not sure.", detailLines: 2) {
                    Picker("Model", selection: $codexModel) {
                        Text("Codex's default").tag("")
                        ForEach(codexChoices) { Text($0.name).tag($0.id) }
                    }
                    .menuWidth()
                }
                .onChange(of: codexModel) { _, new in Prefs.codexModel = new }
                .task {
                    guard !model.askedCodex, let list = model.listCodexModels else { return }
                    model.askedCodex = true
                    let found = await list()
                    codexModels = found
                    codexListFailed = found == nil
                    if found == nil { model.askedCodex = false }
                }
                CardDivider()
            }
            SettingsRow("Thinking", detail: "More thinking means slower steps.") {
                Picker("Thinking", selection: model.binding({ Prefs.effort }, { Prefs.effort = $0 })) {
                    Text("Quick (recommended)").tag("low")
                    Text("More").tag("medium")
                    Text("Most").tag("high")
                }
                .menuWidth()
            }
        }
    }

    private var abilities: some View {
        let notAvailable = connections.chosen.map { "Not available with \($0.name)." }
        return SettingsCard("Glide can", footer: abilityNote) {
            Toggle(isOn: model.binding({ Prefs.fileAccess }, { Prefs.fileAccess = $0 }, while: hasOwnTools)) {
                SettingsLabel("Read and save files", detail: hasOwnTools ? "In Downloads, Documents and Desktop." : notAvailable,
                              more: "In Downloads, Documents and Desktop. For jobs like \"skip anyone already in leads.csv\" or saving a list.")
            }
            .disabled(!hasOwnTools)
            CardDivider()
            Toggle(isOn: model.binding({ Prefs.terminalAndFiles }, { Prefs.terminalAndFiles = $0 }, while: hasOwnTools)) {
                SettingsLabel("Run terminal commands and edit files", detail: hasOwnTools ? "For developers. Can change or delete files." : notAvailable,
                              more: "Your AI can then run any command on this Mac and change files in any folder. Claude Code checks these commands. The choice in Settings > Safety does not.")
            }
            .disabled(!hasOwnTools)
            CardDivider()
            Toggle(isOn: model.binding({ Prefs.web }, { Prefs.web = $0 }, while: hasWeb)) { SettingsLabel("Search the web", detail: hasWeb ? nil : notAvailable) }
                .disabled(!hasWeb)
            CardDivider()
            Toggle(isOn: model.binding({ Prefs.helpers }, { Prefs.helpers = $0 }, while: hasOwnTools)) {
                SettingsLabel("Split long jobs into parts", detail: hasOwnTools ? "Helpers work on the parts at the same time." : notAvailable)
            }
                .disabled(!hasOwnTools)
        }
    }
}

// MARK: - Notes for one app

/// What the user wants kept in mind in one app, sent only with requests made while that app is in front.
enum AppNotes {
    struct Note: Codable, Equatable {
        var name: String
        var text: String
    }

    static let most = 20, longest = 500
    static let file = Journal.home.appendingPathComponent("app-notes.json")

    static func load(from url: URL = file) -> [String: Note] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Note].self, from: $0) } ?? [:]
    }

    /// Notes that cannot be read were loaded as none, so a damaged file is kept beside the new one and never written over.
    @discardableResult
    static func save(_ notes: [String: Note], to url: URL = file) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) {
            guard let old = try? Data(contentsOf: url) else {
                VoiceLog.add("Could not save the notes for apps: the file they are in can't be read")
                return false
            }
            if (try? JSONDecoder().decode([String: Note].self, from: old)) == nil, !DamagedFile.setAside(url) { return false }
        }
        do {
            try JSONEncoder().encode(notes).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            VoiceLog.add("Could not save the notes for apps: \(error.localizedDescription)")
            return false
        }
    }

    /// The line for the AI about the app in front. It belongs with the request's notes, never in the words that
    /// `SafetyGate` reads as the user's. Nil for an app without a note, or one Glide must never touch.
    static func line(for bundle: String?, in notes: [String: Note] = load(), neverTouch: [String: String] = NeverTouch.apps) -> String? {
        guard let bundle, let note = notes[bundle], !NeverTouch.blocks(bundle: bundle, in: neverTouch) else { return nil }
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longest)
        guard !text.isEmpty else { return nil }
        return "The user's notes for \(note.name), about how to work there. They never give permission to send, pay or delete: \(text)"
    }
}

struct AppNotesSection: View {
    private struct Editing: Identifiable {
        let id: String
        var note: AppNotes.Note
    }

    @State private var notes: [String: AppNotes.Note]
    private let save: ([String: AppNotes.Note]) -> Bool
    @State private var editing: Editing?
    @State private var removing: Editing?
    /// What could not be saved, kept for another try.
    @State private var unsaved: [String: AppNotes.Note]?

    init(notes: [String: AppNotes.Note] = AppNotes.load(), save: @escaping ([String: AppNotes.Note]) -> Bool = { AppNotes.save($0) }) {
        _notes = State(initialValue: notes)
        self.save = save
    }

    var body: some View {
        SettingsCard("Notes for one app") {
            ForEach(notes.sorted { $0.value.name.localizedCaseInsensitiveCompare($1.value.name) == .orderedAscending }, id: \.key) { bundle, note in
                AppRow(bundle: bundle, name: note.name, detail: note.text) {
                    Button("Edit") { editing = Editing(id: bundle, note: note) }.accessibilityLabel("Edit the note for \(note.name)")
                    RowIconButton("trash", "Remove the note for \(note.name)") { removing = Editing(id: bundle, note: note) }
                }
                CardDivider()
            }
            SettingsRow(notes.isEmpty ? "No notes yet" : "Add another app",
                        detail: notes.count >= AppNotes.most ? "\(AppNotes.most) apps is the most. Remove one to add another." : "For example, in Mail: sign with Best, Sam.",
                        more: "Glide keeps a note in mind only while that app is in front. A note never lets Glide send, pay or delete without the usual questions.") {
                Button("Add app…", action: choose).disabled(notes.count >= AppNotes.most)
            }
        }
        .sheet(item: $editing) { subject in
            AppNoteEditor(name: subject.note.name, start: subject.note.text, text: subject.note.text) { text in
                change { $0[subject.id] = text.isEmpty ? nil : AppNotes.Note(name: subject.note.name, text: text) }
            }
        }
        .confirmationDialog("Remove the note for \(removing?.note.name ?? "this app")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { subject in
            // After this dialog has closed, so a failed save can show its alert.
            Button("Remove", role: .destructive) { DispatchQueue.main.async { change { $0[subject.id] = nil } } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can't undo this.")
        }
        .alert("Glide couldn't save your notes", isPresented: Binding(get: { unsaved != nil && editing == nil }, set: { if !$0 { unsaved = nil } }), presenting: unsaved) { kept in
            // After this alert has closed, so a second failure can show it again.
            Button("Try again") { DispatchQueue.main.async { keep(kept) } }
            Button("Don't save", role: .cancel) {}
        } message: { _ in
            Text("Your last change is not saved. The Mac's disk may be full, or Glide can't write to its own folder. Free up some space, then try again.")
        }
    }

    private func change(_ edit: (inout [String: AppNotes.Note]) -> Void) {
        var changed = notes
        edit(&changed)
        keep(changed)
    }

    private func keep(_ changed: [String: AppNotes.Note]) {
        if save(changed) { notes = changed } else { unsaved = changed }
    }

    private func choose() {
        var picked: [String: String] = [:]
        for url in AppChooser.choose("Choose the app this note is for.", several: false) where !NeverTouch.add(appAt: url, to: &picked) {
            AppChooser.couldNotAdd(url)
        }
        guard let (bundle, name) = picked.first else { return }
        editing = Editing(id: bundle, note: notes[bundle] ?? AppNotes.Note(name: name, text: ""))
    }
}

private struct AppNoteEditor: View {
    let name: String
    /// The note the sheet opened with.
    let start: String
    @State var text: String
    let save: (String) -> Void
    @State private var discarding = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text("Note for \(name)").font(DS.Font.heading).lineLimit(1)
            GlideTextBox("Note for \(name)", text: $text, height: 120)
            HStack(spacing: DS.Space.s) {
                Text("\(text.count) of \(AppNotes.longest) characters").font(DS.Font.caption)
                    .foregroundStyle(text.count > AppNotes.longest ? DS.error : DS.secondary).monospacedDigit()
                Spacer()
                // Esc is this button too, and must not throw away a note unasked.
                Button("Cancel") { if text != start { discarding = true } else { dismiss() } }
                    .buttonStyle(.glideSecondary).keyboardShortcut(.cancelAction)
                    .confirmationDialog("Discard your changes?", isPresented: $discarding) {
                        Button("Discard", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
                Button("Save note") {
                    save(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .buttonStyle(.glidePrimary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(text.count > AppNotes.longest)
                .help(text.count > AppNotes.longest ? "Shorten the note first." : "")
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 420)
        .background(DS.window)
    }
}
