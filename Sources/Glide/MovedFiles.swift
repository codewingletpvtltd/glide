import SwiftUI

/// Settings > Activity: what Glide moved for each request, with a button to put it back.
struct MovedFilesCard: View {
    let tick: Int
    /// Why nothing can be put back now, or nil.
    let busy: () -> String?
    var log = FileLog.shared
    /// Nil until the list is read. Kept on screen while it is read again.
    @State private var groups: [FileLog.Group]?
    @State private var unreadable = false
    @State private var working: Set<UUID> = []
    @State private var problems: [UUID: String] = [:]

    private let keepOpen: Bool

    init(tick: Int, busy: @escaping () -> String?, log: FileLog = .shared, groups: [FileLog.Group]? = nil, keepOpen: Bool = false) {
        self.keepOpen = keepOpen
        self.tick = tick
        self.busy = busy
        self.log = log
        _groups = State(initialValue: groups)
    }

    var body: some View {
        SettingsCard("Files Glide moved", footer: "Glide can put back files it moved itself. It can't put back files deleted or changed by Terminal commands, and it may not list them all.") {
            if let groups, !groups.isEmpty {
                ForEach(groups) { group in
                    row(group)
                    if group.id != groups.last?.id { CardDivider() }
                }
            } else {
                Text(unreadable ? "Glide can't read this list right now. Open this page again to try once more."
                     : "Nothing yet. Files Glide moves or puts in the Trash appear here, so you can put them back.")
                    .font(DS.Font.label).foregroundStyle(DS.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(DS.Space.m)
                    .opacity(groups == nil && !unreadable ? 0 : 1)
            }
        }
        .task(id: tick) { await load() }
    }

    private func load() async {
        do {
            groups = try await log.recent()
            unreadable = false
        } catch { unreadable = true }
    }

    private func row(_ group: FileLog.Group) -> some View {
        let back = group.items.filter { $0.standing == .canPutBack }
        return ExpandingRow(keepOpen: keepOpen) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(group.request.isEmpty ? "A request" : group.request).font(DS.Font.body).foregroundStyle(DS.text)
                    .lineLimit(1).truncationMode(.tail)
                Text("\(group.at.formatted(date: .abbreviated, time: .shortened)), \(Self.summary(group))")
                    .font(DS.Font.caption).foregroundStyle(DS.secondary).lineLimit(1)
            }
        } content: {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                if group.items.filter({ $0.standing != .command }).count > 1 {
                    BusyButton("Put all back", busy: !working.isDisjoint(with: group.items.map(\.id))) { putBack(group.items) }
                        .buttonStyle(.glideSecondary)
                        .controlSize(.small)
                        .disabled(back.isEmpty || !working.isEmpty || busy() != nil)
                        .help(busy() ?? (back.isEmpty ? "Nothing left to put back" : "Put back every file Glide can"))
                }
                // A request can move hundreds.
                LazyVStack(spacing: DS.Space.xs) { ForEach(group.items) { file($0) } }
            }
        }
    }

    private func file(_ item: FileLog.Item) -> some View {
        HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.standing == .command ? "A Terminal command may have deleted or changed files" : item.change.name)
                    .font(DS.Font.label).foregroundStyle(DS.text).lineLimit(1).truncationMode(.middle).help(item.change.from)
                Text(problems[item.id] ?? Self.state(item)).font(DS.Font.caption)
                    .foregroundStyle(problems[item.id] == nil ? DS.secondary : DS.error)
                    .lineLimit(1).truncationMode(.middle).help(problems[item.id] ?? Self.state(item))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.standing != .command {
                BusyButton("Put back", busy: working.contains(item.id)) { putBack([item]) }
                    .buttonStyle(.glideSecondary)
                    .controlSize(.small)
                    .disabled(item.standing != .canPutBack || !working.isEmpty || busy() != nil)
                    .help(item.standing == .canPutBack ? busy() ?? "Put it back in \(item.change.folder)" : Self.state(item))
                    .accessibilityLabel("Put back \(item.change.name)")
            }
        }
        .frame(minHeight: 32)
    }

    static func summary(_ group: FileLog.Group) -> String {
        let files = group.items.filter { $0.standing != .command }.count
        return files == 0 ? "a Terminal command" : "\(files) file\(files == 1 ? "" : "s")"
    }

    static func state(_ item: FileLog.Item) -> String {
        let change = item.change
        switch item.standing {
        case .command: return "Glide can't put these back"
        case .back: return change.to == change.from || change.to.isEmpty ? "Back in \(change.folder)"
            : "Back in \(change.folder) as \((change.to as NSString).lastPathComponent)"
        case .unsure: return "May have been moved"
        case .replaced: return "This file has been moved since"
        case .gone: return change.kind == .trashed ? "No longer in the Trash" : "This file has been moved since"
        case .canPutBack:
            guard change.kind == .moved else { return "Moved to the Trash from \(change.folder)" }
            let to = ((change.to as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            return "Moved from \(change.folder) to \(to)"
        }
    }

    /// One at a time, the newest first: a file moved twice can take its first step back only after the second. One that
    /// fails does not stop the rest.
    private func putBack(_ items: [FileLog.Item]) {
        guard working.isEmpty, busy() == nil, !items.isEmpty else { return }
        working = Set(items.filter { $0.standing == .canPutBack }.map(\.id))
        Task { @MainActor in
            await Self.putBack(items, from: log) { problems[$0] = $1 }
            await load()
            working = []
        }
    }

    /// `report` gets why a file stayed, or nil once it is back.
    static func putBack(_ items: [FileLog.Item], from log: FileLog, report: (UUID, String?) -> Void) async {
        for item in items where ![.command, .back].contains(item.standing) {
            do {
                try await log.putBack(item.id)
                report(item.id, nil)
            } catch {
                // One not offered that is still not in its place already says so; any other failure is news.
                if item.standing == .canPutBack || error.localizedDescription != FileLog.notThere { report(item.id, error.localizedDescription) }
                if error.localizedDescription == FileLog.noAnswer { break }
            }
        }
    }
}

/// Under a reply in Chat.
struct MovedFilesRow: View {
    let count: Int
    let show: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "folder").font(DS.Font.label).foregroundStyle(DS.secondary).accessibilityHidden(true)
            Text("\(count) file\(count == 1 ? "" : "s") moved").font(DS.Font.label).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Show", action: show).help("Show them in Settings, where you can put them back")
        }
        .buttonStyle(.glideSecondary)
        .controlSize(.small)
        .padding(.horizontal, DS.Space.s)
        .frame(height: 36)
        .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }
}
