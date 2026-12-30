import AppKit
import SwiftUI

/// A shortcut drawn the way it sits on the keyboard.
struct Keycap: View {
    let text: String
    var size: CGFloat = 11

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium, design: .rounded))
            .foregroundStyle(DS.text)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: size + 9)
            .background(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(DS.tile))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(DS.controlStroke))
    }
}

extension DictationKey {
    var short: String {
        switch self {
        case .rightOption: return "right ⌥"
        case .rightCommand: return "right ⌘"
        case .rightControl: return "right ⌃"
        case .rightShift: return "right ⇧"
        case .fn: return "fn"
        }
    }
}

final class MenuModel: ObservableObject {
    @Published var tick = 0
    var setPower: (Power) -> Void = { _ in }
    var setHandsFree: (Bool) -> Void = { _ in }
    var openChat: () -> Void = {}
    var typeRequest: () -> Void = {}
    var newConversation: () -> Void = {}
    var openSettings: () -> Void = {}
    /// Settings at "When Glide asks first". Nil opens Settings as usual.
    var openSafety: (() -> Void)?
    /// Settings at the update card.
    var openUpdate: () -> Void = {}
    var quit: () -> Void = {}
    var report: () -> Void = {}
    var status: () -> String? = { nil }
    var taskPaused: () -> Bool = { false }
    /// False when hands-free should be listening but the microphone did not start.
    var listenerRuns: () -> Bool = { true }
    var stop: () -> Void = {}
    var showGuide: () -> Void = {}
    var thingsToTry: () -> Void = {}
    var shortcuts: () -> Void = {}
    var checkEverything: () -> Void = {}
    var doNotInterrupt: () -> Bool = { false }
    var setDoNotInterrupt: (Bool) -> Void = { _ in }
    var runSaved: (SavedTask) -> Void = { _ in }
    var editSaved: () -> Void = {}
    /// Settings with the editor for a new saved task open.
    var newSaved: () -> Void = {}
    var askKeyTaken: () -> Bool = { false }
    /// What was said last, which macOS may have misheard or the network lost.
    var spoken: () -> Spoken = { Spoken() }
    var retryRequest: () -> Void = {}
    var retryDictation: () -> Void = {}
    var copyDictation: (_ asSpoken: Bool) -> Void = { _ in }

    struct Spoken: Equatable {
        var canRetryRequest = false
        var canRetryDictation = false
        var canCopy = false
        var canCopyAsSpoken = false
    }
}

/// What opens from the menu bar, laid out like Control Center: tap a tile to switch that mode.
struct MenuPanel: View {
    @ObservedObject var model: MenuModel
    @AppStorage(Theme.key) private var theme = Theme.standard
    @ObservedObject private var updater = Updater.shared
    @ObservedObject var jobs = CommandJobs.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var power: () -> Power = { Power.saved }
    var missing: () -> [Permission] = { Permission.missing }
    var setupLeft: () -> Int? = { Guide.stepsLeft() }
    var saved: () -> [SavedTask] = { SavedTasks.shared.all }
    var updateState: (() -> Updater.State)?
    var ultraFree: () -> Bool = { Prefs.ultraFree }
    var unrestricted: () -> Bool = { Prefs.unrestricted }
    var askBeforeSending: () -> Bool = { Prefs.askBeforeSending }
    var aiReady: () -> Bool = { MenuPanel.aiReady(in: .shared) }

    var body: some View {
        let blocked = missing()
        let p = power()
        let paused = p.paused()
        let running = p.main && !paused
        let off = running ? nil : "Turn Glide on first"
        // What every tile says while none of them does anything.
        let idle = running ? nil : paused && p.main ? "Paused" : "Off"
        VStack(spacing: DS.Space.s) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Glide").font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.text)
                    if let note = note(p) {
                        Text(note).font(DS.Font.caption).foregroundStyle(Self.isUltraNote(note) ? DS.warn : DS.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Toggle("Glide", isOn: Binding(get: { on(p) }, set: { _ in model.setPower(p.toggledAll()) }))
                    .toggleStyle(ThemedSwitch())
                    .labelsHidden()
                    .fixedSize()
                    .help("Turn Glide off or on" + (Shortcuts.label(.toggleGlide).map { " (\($0))" } ?? ""))
            }
            .padding(.horizontal, 6)
            .frame(height: 34)

            if let status = model.status() {
                HStack(spacing: DS.Space.s) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.taskPaused() ? "Paused" : "Working on").font(DS.Font.caption).foregroundStyle(DS.secondary)
                        Text(status).font(DS.Font.label).help(status)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Stop") { model.stop() }.buttonStyle(.glideSecondary).controlSize(.small)
                }
                .padding(.horizontal, DS.Space.m)
                .frame(height: 46)
                .background(card)
            }

            if !jobs.running.isEmpty { backgroundCommands(jobs.running) }

            if let row = Self.updateRow(updateState?() ?? updater.state, asked: updater.asked) {
                updateCard(row)
            }

            if let left = setupLeft() {
                finishSetup(left)
            } else if !blocked.isEmpty {
                setup(blocked)
            } else if model.askKeyTaken() {
                keyTaken
            }

            HStack(spacing: 8) {
                let taken = running && p.assistant && model.askKeyTaken()
                let noAI = running && p.assistant && !aiReady()
                let allowFirst = running && p.assistant ? Self.allowFirst(blocked) : nil
                let state = allowFirst != nil ? "Needs access" : noAI ? "AI not ready" : taken ? "Shortcut taken" : p.assistant ? "On, \(Prefs.shortcutLabel)" : "Off"
                let does = ["Does tasks on your screen", Self.onNote(ultraFree: ultraFree(), unrestricted: unrestricted())].compactMap { $0 }.joined(separator: ". ")
                tile("Assistant", idle ?? state, icon: "sparkles", isOn: p.assistant && allowFirst == nil, enabled: running,
                     warns: allowFirst != nil || noAI || taken, help: off ?? allowFirst ?? (noAI ? "Connect an AI in Settings > AI" : does)) {
                    var next = p
                    next.assistant.toggle()
                    model.setPower(next)
                }
                tile("Voice typing", idle ?? (p.dictation ? "On, \(Prefs.dictationKey.short)" : "Off"), icon: "keyboard", isOn: p.dictation, enabled: running,
                     help: off ?? "Types what you say, where your cursor is") {
                    var next = p
                    next.dictation.toggle()
                    model.setPower(next)
                }
                // Turning hands-free on also turns the assistant on, so it only needs Glide on.
                let listening = HandsFreeState.of(wanted: Prefs.handsFree, power: p, listenerRuns: model.listenerRuns())
                let hears = listening == .noMicrophone ? "No microphone" : listening != .on ? "Off" : VoicePrefs.handsFreeNeedsName ? "Say \"Glide\"" : "On"
                tile("Hands-free", idle ?? hears,
                     icon: "waveform", isOn: listening == .on, enabled: running, warns: listening == .noMicrophone,
                     help: off ?? listening.reason ?? "The assistant, without holding a key") {
                    model.setHandsFree(listening != .on)
                }
            }

            HStack(spacing: 8) {
                action("Chat", icon: "bubble.left", key: .openChat) { model.openChat() }
                action("Type a request", short: "Type", icon: "character.cursor.ibeam", enabled: p.assistantActive(), key: .typeRequest,
                       why: off ?? "Turn the assistant on first") { model.typeRequest() }
                action("New chat", icon: "square.and.pencil", key: .newChat) { model.newConversation() }
                if paused {
                    action("Resume", icon: "play") { model.setPower(Power(assistant: p.assistant, dictation: p.dictation)) }
                } else {
                    action("Pause 1h", icon: "pause", enabled: on(p), key: .pauseHour, why: "Turn Glide on first") {
                        model.setPower(Power(assistant: p.assistant, dictation: p.dictation, pausedUntil: Date().addingTimeInterval(3600)))
                    }
                }
            }

            asksFirst(AskMode.of(askBeforeSending: askBeforeSending(), ultraFree: ultraFree(), unrestricted: unrestricted()))
            doNotInterrupt(enabled: p.assistantActive(), why: off ?? "Turn the assistant on first")
            savedTasks(enabled: p.assistantActive(), why: off ?? "Turn the assistant on first")
            lastSpoken(model.spoken())

            HStack {
                footer("Settings", icon: "gearshape") { model.openSettings() }
                Spacer()
                Menu {
                    Button("Show the guide again", action: model.showGuide)
                    Button("Things to try", action: model.thingsToTry)
                    Button("Keyboard shortcuts", action: model.shortcuts)
                    Button("Check that everything works", action: model.checkEverything)
                    Divider()
                    Button("Report a problem", action: model.report)
                } label: {
                    footerLabel(opens("Help"), icon: "questionmark.circle")
                }
                .menuStyle(.button)
                .buttonStyle(PressStyle(radius: DS.Radius.control))
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Help")
                Spacer()
                footer("Quit", icon: "power") { model.quit() }
            }
            .frame(height: 28)
        }
        .foregroundStyle(DS.text)
        .padding(10)
        .frame(width: 320)
        // The popover takes exactly the height of what is in it.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Servers and the like that a task left running on purpose. One row for any number of them.
    private func backgroundCommands(_ running: [CommandJobs.Job]) -> some View {
        let names = running.map { TaskPlan.clip($0.command, 60) }.joined(separator: ", ")
        let stopping = running.allSatisfy(\.isStopping)
        return HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(stopping ? "Stopping" : running.count == 1 ? "Command left running" : "\(running.count) commands left running").font(DS.Font.caption).foregroundStyle(DS.secondary)
                Text(names).font(DS.Font.label).help(names)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if running.count == 1 {
                    Button("Stop") { running.forEach { jobs.stop($0.id) } }.accessibilityLabel("Stop the command")
                } else {
                    Menu {
                        ForEach(running) { job in
                            Button(TaskPlan.clip(job.command, 60)) { jobs.stop(job.id) }.disabled(job.isStopping)
                        }
                        Divider()
                        Button("Stop all") { running.forEach { jobs.stop($0.id) } }
                    } label: {
                        opens("Stop")
                    }
                    .menuStyle(.button)
                    .accessibilityLabel("Stop a command")
                }
            }
            .buttonStyle(.glideSecondary)
            .controlSize(.small)
            .fixedSize()
            .disabled(stopping)
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 46)
        .background(card)
    }

    private func finishSetup(_ left: Int) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.warn).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("Finish setup").font(DS.Font.label.weight(.semibold))
                Text(left == 1 ? "1 step left" : "\(left) steps left").font(DS.Font.caption).foregroundStyle(DS.secondary)
            }
            .lineLimit(1)
            Spacer()
            Button("Continue setup", action: model.showGuide).buttonStyle(.glideSecondary).controlSize(.small)
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 46)
        .background(warningCard)
    }

    private func setup(_ blocked: [Permission]) -> some View {
        let needed = Set(Guide.needed.map(\.title)).intersection(blocked.map(\.title))
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: needed.isEmpty ? "info.circle" : "exclamationmark.triangle.fill")
                    .foregroundStyle(needed.isEmpty ? DS.secondary : DS.warn).frame(width: 18)
                Text(needed.isEmpty ? "To talk to Glide" : needed.count == 1 ? "Glide needs 1 more thing" : "Glide needs \(needed.count) more things")
            }
            .font(DS.Font.label.weight(.semibold))
            ForEach(blocked) { permission in
                HStack(spacing: DS.Space.s) {
                    Image(systemName: permission.icon).font(DS.Font.label).frame(width: 18)
                    Text(needed.contains(permission.title) ? permission.name : "\(permission.name) (optional)").font(DS.Font.label).lineLimit(1)
                    Spacer()
                    Button("Allow") { permission.ask() }
                        .buttonStyle(.glideSecondary)
                        .controlSize(.small)
                        .accessibilityLabel("Allow \(permission.name)")
                }
                .help("\(permission.name). \(permission.why)")
            }
        }
        .padding(DS.Space.m)
        .background { if needed.isEmpty { card } else { warningCard } }
    }

    /// The same choice as in Settings > Safety. Unrestricted is only turned on there, where its question is.
    private func asksFirst(_ mode: AskMode) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "hand.raised").font(DS.Font.label).frame(width: 18)
            Text("When Glide asks first").font(DS.Font.label).lineLimit(1)
            Spacer()
            Menu {
                ForEach(mode == .unrestricted ? AskMode.allCases : AskMode.choices, id: \.self) { choice in
                    Toggle(choice.title, isOn: Binding(get: { choice == mode }, set: { _ in
                        choice.use()
                        model.tick += 1
                    }))
                }
                Divider()
                Button("What these do…", action: model.openSafety ?? model.openSettings)
            } label: {
                opens(mode.title)
            }
            .menuStyle(.button)
            .buttonStyle(.glideSecondary)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("When Glide asks first: \(mode.title)")
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 38)
        .background(card)
        .help(mode.detail)
    }

    private func doNotInterrupt(enabled: Bool, why: String) -> some View {
        let on = model.doNotInterrupt()
        let off = !enabled && !on
        return HStack(spacing: DS.Space.s) {
            Image(systemName: on ? "moon.fill" : "moon").font(DS.Font.label).frame(width: 18)
                .foregroundStyle(on ? theme.ink : off ? DS.disabled : DS.text)
            VStack(alignment: .leading, spacing: 1) {
                Text("Don't interrupt").font(DS.Font.label).foregroundStyle(off ? DS.secondary : DS.text)
                Text(!on ? "Keep going while you use the Mac" : model.status() == nil ? "On for your next task" : "On until this task ends")
                    .font(DS.Font.caption).foregroundStyle(DS.secondary)
            }
            .lineLimit(1)
            Spacer()
            Toggle("Don't interrupt", isOn: Binding(get: { on }, set: { model.setDoNotInterrupt($0) }))
                .toggleStyle(ThemedSwitch())
                .labelsHidden()
                .fixedSize()
                .disabled(off)
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 46)
        .background(card)
        .help(off ? why : "While Glide works, your clicks, keys and hands-free talk won't pause it. Esc still does" + (Shortcuts.label(.toggleDoNotInterrupt).map { " (\($0))" } ?? ""))
    }

    private func savedTasks(enabled: Bool, why: String) -> some View {
        let tasks = saved()
        return HStack(spacing: DS.Space.s) {
            Image(systemName: "bookmark").font(DS.Font.label).frame(width: 18)
            Text("Saved tasks").font(DS.Font.label).lineLimit(1)
            Spacer()
            Menu {
                ForEach(tasks) { task in
                    Button(task.name) { model.runSaved(task) }.disabled(!enabled)
                }
                if !tasks.isEmpty { Divider() }
                Button(tasks.isEmpty ? "Save a task…" : "Edit saved tasks…", action: tasks.isEmpty ? model.newSaved : model.editSaved)
            } label: {
                opens(tasks.isEmpty ? "Add" : "Run")
            }
            .menuStyle(.button)
            .buttonStyle(.glideSecondary)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 38)
        .background(card)
        .help(tasks.isEmpty ? "Name a request to run it again from here or by voice"
              : enabled ? "Or say \"run\" and its name" : why)
    }

    private func lastSpoken(_ spoken: MenuModel.Spoken) -> some View {
        let nothing = spoken == MenuModel.Spoken()
        return HStack(spacing: DS.Space.s) {
            Image(systemName: "mic").font(DS.Font.label).frame(width: 18)
            Text("Last thing you said").font(DS.Font.label).lineLimit(1)
            Spacer()
            Menu {
                Button("Retry the request and copy the text", action: model.retryRequest).disabled(!spoken.canRetryRequest)
                Divider()
                Button("Retry voice typing and copy the text", action: model.retryDictation).disabled(!spoken.canRetryDictation)
                Button("Copy the typed text") { model.copyDictation(false) }.disabled(!spoken.canCopy)
                Button("Copy it as spoken") { model.copyDictation(true) }.disabled(!spoken.canCopyAsSpoken)
            } label: {
                opens("Use")
            }
            .menuStyle(.button)
            .buttonStyle(.glideSecondary)
            .controlSize(.small)
            .fixedSize()
            .disabled(nothing)
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 38)
        .background(card)
        .help(nothing ? "Nothing said yet" : "When Glide heard you wrong or could not type it")
    }

    /// The words of a button that opens a menu. Its style draws no arrow of its own.
    private func opens(_ title: String) -> Text {
        Text("\(title)  \(Image(systemName: "chevron.down"))")
    }

    private var keyTaken: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.warn).frame(width: 18)
            Text("Another app uses \(Prefs.shortcutLabel)").font(DS.Font.label.weight(.semibold)).lineLimit(1)
            Spacer()
            Button("Change", action: model.shortcuts).buttonStyle(.glideSecondary).controlSize(.small).accessibilityLabel("Change the shortcut")
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 38)
        .background(warningCard)
        .help("The key to ask Glide does nothing until you pick another one")
    }

    private func on(_ p: Power) -> Bool { p.assistantActive() || p.dictationActive() }

    /// False when no AI was picked or found, or the one in use has something for the user to put right. One that was only
    /// offline or out of quota at its last check, or never checked, still counts.
    nonisolated static func aiReady(in memory: ConnectionMemory) -> Bool {
        guard let chosen = Connections.chosen(in: memory) else { return false }
        guard let found = memory[chosen] else { return true }
        return ![.notSetUp, .signInNeeded, .notInstalled, .updateNeeded, .keyRejected].contains(ConnectionState(found))
    }

    static let ultraNote = "Relaxed: sends without asking"

    static let unrestrictedNote = "Unrestricted: pays and deletes without asking"

    static func isUltraNote(_ note: String) -> Bool { note == ultraNote || note == unrestrictedNote }

    /// Said when Glide is on: only the modes that take questions away are worth a reminder.
    static func onNote(ultraFree: Bool, unrestricted: Bool = false) -> String? {
        unrestricted ? unrestrictedNote : ultraFree ? ultraNote : nil
    }

    /// What the Assistant tile says while it can't act, or nil when nothing it needs is missing.
    static func allowFirst(_ missing: [Permission], needed: [Permission] = Guide.needed) -> String? {
        let names = missing.filter { permission in needed.contains { $0.title == permission.title } }.map(\.name)
        return names.isEmpty ? nil : "Allow \(names.joined(separator: " and ")) above first"
    }

    struct UpdateRow {
        enum Action: Equatable { case install, settings, busy }
        let title: String, detail: String, action: Action
    }

    /// The menu's update row: from the download to the restart. A check or a failure shows only when the user `asked`.
    static func updateRow(_ state: Updater.State, asked: Bool = false) -> UpdateRow? {
        switch state {
        case .checking where asked: return UpdateRow(title: "Looking for an update", detail: "This takes a moment", action: .busy)
        case let .downloading(version, percent):
            return UpdateRow(title: "Downloading \(version)", detail: "\(percent)% downloaded", action: .busy)
        case let .installing(version): return UpdateRow(title: "Installing \(version)", detail: "Glide reopens by itself", action: .busy)
        case let .ready(version): return UpdateRow(title: "Update \(version) is ready", detail: "Installs when Glide is free", action: .install)
        case let .confirm(version): return UpdateRow(title: "Update \(version) is ready", detail: "A major update", action: .install)
        case .failed where asked: return UpdateRow(title: "Update didn't finish", detail: "See why in Settings", action: .settings)
        default: return nil
        }
    }

    private func updateCard(_ row: UpdateRow) -> some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "arrow.down.circle").foregroundStyle(theme.ink).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(DS.Font.label.weight(.semibold))
                Text(row.detail).font(DS.Font.caption).foregroundStyle(DS.secondary)
            }
            .lineLimit(1)
            Spacer()
            switch row.action {
            case .busy: ProgressView().controlSize(.small).accessibilityLabel("Working")
            case .install: Button("Install") { updater.check() }.buttonStyle(.glideSecondary).controlSize(.small)
            case .settings:
                Button("Settings", action: model.openUpdate).buttonStyle(.glideSecondary).controlSize(.small).accessibilityLabel("Open Settings")
            }
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 46)
        .background(card)
    }

    /// Only said when something is unusual; "on" needs no words.
    private func note(_ p: Power) -> String? {
        if let until = p.pausedUntil, p.paused() {
            return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return on(p) ? Self.onNote(ultraFree: ultraFree(), unrestricted: unrestricted()) : "Off. " + (Shortcuts.label(.toggleGlide).map { "\($0) turns it on" } ?? "Turn it on here")
    }

    /// Flat: the popover is already a material.
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
        return shape.fill(DS.menuTile).overlay(shape.strokeBorder(DS.stroke))
    }

    private var warningCard: some View { RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous).fill(DS.warnFill) }

    private func tile(_ title: String, _ detail: String, icon: String, isOn: Bool, enabled: Bool, warns: Bool = false, help: String,
                      action: @escaping () -> Void) -> some View {
        let lit = isOn && enabled
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : lit)
                    .foregroundStyle(lit ? theme.onInk : enabled ? DS.text : DS.disabled)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(lit ? theme.fill : Color.primary.opacity(0.12)))
                    .animation(Motion.tileColour(reduceMotion: reduceMotion), value: lit)
                Spacer(minLength: DS.Space.s)
                Text(title).font(DS.Font.label.weight(.semibold)).foregroundStyle(enabled ? DS.text : DS.disabled).lineLimit(1).minimumScaleFactor(0.85)
                Text(detail).font(DS.Font.caption).foregroundStyle(!enabled ? DS.disabled : warns ? DS.warn : DS.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    // One height, also when a long state shrinks, so the title above it stays put.
                    .frame(height: 14)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 90)
            .background(card)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .help(help)
        .accessibilityValue(detail)
        .accessibilityHint("Turns it on or off")
    }

    private func action(_ title: String, short: String? = nil, icon: String, enabled: Bool = true, key: GlideAction? = nil, why: String = "",
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 15)).frame(height: 18)
                    .foregroundStyle(enabled ? DS.text : DS.disabled)
                Text(short ?? title).font(.system(size: 10.5)).foregroundStyle(enabled ? DS.secondary : DS.disabled).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(.horizontal, DS.Space.xxs)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(card)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .help(!enabled ? why : key.flatMap { Shortcuts.label($0) }.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(title)
    }

    private func footer(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { footerLabel(Text(title), icon: icon) }
            .buttonStyle(PressStyle(radius: DS.Radius.control))
    }

    private func footerLabel(_ title: Text, icon: String) -> some View {
        Label { title } icon: { Image(systemName: icon) }
            .font(DS.Font.label)
            .foregroundStyle(DS.secondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
    }
}

private struct PressStyle: ButtonStyle {
    var radius = DS.Radius.tile

    func makeBody(configuration: Configuration) -> some View {
        Hovering(configuration: configuration, radius: radius)
    }

    private struct Hovering: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        @Environment(\.isEnabled) private var enabled
        @StateObject private var hover = HoverState()

        var body: some View {
            configuration.label
                // Grey, not faded: what is off still has to be readable.
                .foregroundStyle(enabled ? DS.text : DS.secondary)
                // On top: a light tile would cover a tint drawn behind it.
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(enabled && hover.on ? DS.hover : .clear).allowsHitTesting(false))
                .animation(.easeOut(duration: 0.12), value: hover.on)
                .pressFeedback(configuration.isPressed)
                .onHover { hover.on = $0 }
                .blockedCursor()
        }
    }
}
