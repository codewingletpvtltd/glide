import SwiftUI

/// Pilot: a round flier with paper wings and the plane of the app icon as a hat. Drawn in code, on a 100 by 100 grid.
struct PilotView: View {
    let mood: MascotMood

    private static func colour(_ rgb: UInt32) -> Color { Color(nsColor: DS.hex(rgb)) }
    private static let light = colour(0x5BD3DC), teal = colour(0x1593AE), deep = colour(0x0B4A73), ink = colour(0x0A3350), shade = colour(0xC9EEF3)

    var body: some View {
        ZStack {
            if mood == .working { trail }
            Fold(points: [(30, 60), (-2, 38), (22, 78)], colour: .white).rotationEffect(.degrees(-lift * 0.5), anchor: UnitPoint(x: 0.28, y: 0.66))
            Fold(points: [(70, 60), (102, 38), (78, 78)], colour: Self.shade).rotationEffect(.degrees(lift), anchor: UnitPoint(x: 0.72, y: 0.66))
            Circle().fill(LinearGradient(colors: [Self.light, Self.teal, Self.deep], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 74, height: 74).position(x: 50, y: 58)
            Ellipse().fill(.white.opacity(0.95)).frame(width: 52, height: 38).position(x: 50, y: 60)
            HStack(spacing: 13) { eye; eye }.position(x: 50, y: 57)
            mouth.position(x: 50, y: 70)
            ZStack {
                Fold(points: [(98, 6), (66, 94), (45, 57)], colour: Self.shade)
                Fold(points: [(2, 32), (98, 6), (45, 60)], colour: .white)
            }.frame(width: 100, height: 100).scaleEffect(0.3).position(x: 56, y: 15)
            if let sign = mood.sign {
                Image(systemName: sign).font(.system(size: 15, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(Circle().fill(signColour)).overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .position(x: 84, y: 84)
            }
        }
        .frame(width: 100, height: 100)
        .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
    }

    /// How far the wings are raised, in degrees below their usual place.
    private var lift: Double {
        switch mood {
        case .resting, .paused: 22
        case .working: -8
        case .asking: -30
        case .done: -18
        case .problem: 10
        }
    }

    /// Dark enough for the white sign on it.
    private var signColour: Color {
        switch mood {
        case .asking: Self.colour(0xB45F06)
        case .done: Self.colour(0x1E7F4D)
        case .problem: Self.colour(0xB3261E)
        default: Self.colour(0x4A5560)
        }
    }

    private var trail: some View {
        ZStack {
            Circle().fill(Self.teal.opacity(0.75)).frame(width: 8).position(x: 16, y: 84)
            Circle().fill(Self.teal.opacity(0.5)).frame(width: 6).position(x: 8, y: 92)
        }
    }

    @ViewBuilder private var eye: some View {
        switch mood {
        case .resting, .paused: Arc().stroke(Self.ink, style: StrokeStyle(lineWidth: 3.1, lineCap: .round)).frame(width: 11, height: 3.5)
        case .done: Arc(up: true).stroke(Self.ink, style: StrokeStyle(lineWidth: 3.3, lineCap: .round)).frame(width: 11, height: 4.4)
        case .working, .asking, .problem:
            let size = mood == .asking ? 13.7 : 11
            ZStack(alignment: .topTrailing) {
                Ellipse().fill(Self.ink).frame(width: size * 0.86, height: size)
                Circle().fill(.white).frame(width: size * 0.34, height: size * 0.34).offset(x: -size * 0.08, y: size * 0.14)
            }
        }
    }

    @ViewBuilder private var mouth: some View {
        switch mood {
        case .asking: Ellipse().fill(Self.ink).frame(width: 4.5, height: 5)
        case .problem: Arc(up: true).stroke(Self.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round)).frame(width: 10, height: 2.2)
        default: Arc().stroke(Self.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round)).frame(width: 10, height: mood == .done ? 4.2 : 2.2)
        }
    }

    private struct Fold: View {
        let points: [(Double, Double)], colour: Color
        var body: some View {
            let shape = Path { path in
                path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                path.closeSubpath()
            }
            ZStack {
                shape.fill(colour)
                shape.stroke(colour, style: StrokeStyle(lineWidth: 2.4, lineJoin: .round))
            }
        }
    }

    private struct Arc: Shape {
        var up = false
        func path(in r: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: r.minX, y: up ? r.maxY : r.minY))
            path.addQuadCurve(to: CGPoint(x: r.maxX, y: up ? r.maxY : r.minY), control: CGPoint(x: r.midX, y: up ? r.minY - r.height : r.maxY + r.height))
            return path
        }
    }
}

/// What the mascot is doing, in one or two lines beside it.
struct MascotBubble: View {
    let words: String
    static let textWidth: CGFloat = 206

    /// As wide as the words need, up to where they go on in a second line.
    static func width(of words: String) -> CGFloat {
        let line = words.replacingOccurrences(of: "\n", with: " ")
        return min(textWidth, ceil((line as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 2)
    }

    var body: some View {
        Text(words.replacingOccurrences(of: "\n", with: " ")).font(DS.Font.label.weight(.medium)).foregroundStyle(Look.ink).lineLimit(2)
            .frame(width: Self.width(of: words), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s)
            .glideChrome(radius: DS.Radius.tile)
    }
}

@MainActor
final class MascotModel: ObservableObject {
    @Published var state = MascotState()
    @Published var picture: CGImage?
    @Published var canPause = true
    /// What is typed in the pad's box and not sent yet.
    @Published var reply = ""
    var onStop: () -> Void = {}
    var onPause: () -> Void = {}
    var onResume: () -> Void = {}
    var onClose: () -> Void = {}
    var onReply: (String) -> Void = { _ in }
    var onChoice: (String) -> Void = { _ in }
}

/// The small panel a click on the mascot opens.
struct MascotPad: View {
    @ObservedObject var model: MascotModel
    static let width: CGFloat = 320
    static let pictureHeight: CGFloat = 184

    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(DS.Font.heading).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                CloseButton(action: model.onClose)
            }
            if let picture = model.picture {
                Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity).frame(height: Self.pictureHeight)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .accessibilityElement().accessibilityLabel("Picture of Glide's own screen")
            }
            if let message = state.message { Text(message).font(DS.Font.label).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true) }
            if let question = state.question { ask(question, state.choices) } else if let result = state.result { full(result) } else if !state.steps.isEmpty { steps(state) }
            ReplyField(text: $model.reply, placeholder: placeholder, onSend: send, onCancel: model.onClose).frame(height: 24)
                .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.xs)
                .background(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(Color.white.opacity(0.1)))
            if state.isRunning {
                HStack(spacing: DS.Space.s) {
                    if model.canPause {
                        if state.mood == .paused {
                            PillButton(title: "Resume", primary: true, help: "Go on with the task", action: model.onResume)
                        } else {
                            PillButton(title: "Pause", primary: false, help: "Pause the task", action: model.onPause)
                        }
                    }
                    PillButton(title: "Stop", primary: false, help: "Stop the task", action: model.onStop)
                }
            }
        }
        .padding(DS.Space.l)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .glideChrome(radius: DS.Radius.panel)
    }

    private var title: String {
        switch model.state.mood {
        case .resting: "Glide is ready"
        case .working: "Glide is working"
        case .asking: "Glide needs you"
        case .paused: "Paused"
        case .done: "Done"
        case .problem: "Something went wrong"
        }
    }

    private var placeholder: String {
        model.state.question != nil ? "Your answer" : model.state.isRunning ? "Tell Glide something" : "Ask Glide to do something"
    }

    private func send() {
        let text = model.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.reply = ""
        model.onReply(text)
    }

    private func ask(_ question: String, _ choices: [String]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            full(question)
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                PillButton(title: choice, primary: false, truncates: true, help: "Answer “\(choice)”") { model.onChoice(choice) }
            }
        }
    }

    /// All of it: long ones scroll.
    private func full(_ text: String) -> some View {
        let body = CardView.bodyText(text).textSelection(.enabled).environment(\.openURL, ReplyLink.action)
        let height = measure(CardView.bodyText(text), width: Self.width - 2 * DS.Space.l)
        return ScrollView { body.frame(maxWidth: .infinity, alignment: .leading) }.overlayScrollbar().frame(height: min(height, 220))
    }

    private func steps(_ state: MascotState) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ForEach(Array(state.steps.enumerated()), id: \.offset) { i, step in
                        let isLast = i == state.steps.count - 1
                        Text(step).font(DS.Font.label).foregroundStyle(isLast ? Look.ink : Look.muted).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading).id(i)
                    }
                }
            }
            .overlayScrollbar()
            .frame(height: min(110, CGFloat(state.steps.count) * 22))
            .onAppear { scroll.scrollTo(state.steps.count - 1, anchor: .bottom) }
            .onChange(of: state.steps) { _, steps in scroll.scrollTo(steps.count - 1, anchor: .bottom) }
        }
    }
}

/// AppKit's own field: a panel that takes the keyboard only when it is needed gives it to this one on a click.
private struct ReplyField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSend: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = NSColor.white.withAlphaComponent(0.92)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Message to Glide")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(0.62),
        ])
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ReplyField
        init(_ parent: ReplyField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onSend()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
