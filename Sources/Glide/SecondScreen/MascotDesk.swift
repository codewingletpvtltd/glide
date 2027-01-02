import AppKit
import SwiftUI

/// The mascot's windows on the user's screen: itself, its words, and the pad a click on it opens. Each window is only as
/// large as what it shows, so nothing else on the screen stops taking clicks. None takes the keyboard until the user
/// clicks into the pad's box.
@MainActor
final class MascotDesk {
    let model = MascotModel()
    /// Pictures of the hidden screen for the open pad.
    var glimpse: () async -> CGImage? = { nil }
    var onOpenSettings: () -> Void = {}
    /// Told when a question starts or stops needing the user, so that ⌃⌘Return can reach its box.
    var onAsking: () -> Void = {}

    private let panel: KeyPanel
    let host: MascotHost
    private var bubble: (panel: KeyPanel, host: NSView)?
    private var pad: KeyPanel?
    private var padHost: ClickHost<MascotPad>?
    private let headless: Bool
    private var isOn = false
    private var restTimer: Timer?
    private var messageTimer: Timer?
    /// The pad came up to show a long result, and goes again with it.
    private var openedItself = false
    private var followTimer: Timer?
    private var pictureTask: Task<Void, Never>?
    private var ticksElsewhere = 0
    /// The user's "Hide until needed": it shows itself again when Glide needs them.
    private var isHidden = false
    private var wave = false

    init(headless: Bool = false) {
        self.headless = headless
        panel = KeyPanel(contentRect: NSRect(origin: .zero, size: MascotPlace.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        host = MascotHost(rootView: MascotFace(model: model))
        Self.float(panel, headless: headless)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.contentView = host
        host.wantsLayer = true
        host.onClick = { [weak self] in self?.togglePad() }
        host.onDrag = { [weak self] in
            self?.closePad()
            self?.bubble?.panel.orderOut(nil)
            self?.bubble = nil
        }
        host.onMoved = { [weak self] in self?.savePlace() }
        host.makeMenu = { [weak self] in self?.menu() }
        model.onClose = { [weak self] in self?.closePad() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.goTo(nil) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.animate() }
        }
    }

    private static func float(_ panel: KeyPanel, headless: Bool) {
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.headless = headless
    }

    // MARK: What is shown

    var state: MascotState { model.state }
    /// Where cards go beside. Nil while it is not on screen.
    var frame: NSRect? { panel.isVisible ? panel.frame : nil }
    var screen: NSScreen? { panel.isVisible ? panel.screen : nil }
    var isShown: Bool { panel.isVisible }
    var isPadOpen: Bool { pad?.isVisible == true }
    /// The user has clicked into the pad's box.
    var isTyping: Bool { isPadOpen && pad?.isKeyWindow == true }
    /// What a card must not cover: the mascot, or the pad while the user types in it.
    var obstacle: NSRect? { isTyping ? pad?.frame : frame }
    /// For tests: where the pad and the words are.
    var padPlace: NSRect? { pad?.frame }
    var wordsPlace: NSRect? { bubble?.panel.frame }
    var isGoingToRest: Bool { restTimer?.isValid == true }

    func turn(on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if !on {
            restTimer?.invalidate()
            closePad()
            messageTimer?.invalidate()
            model.state = MascotState()
            onAsking()
        }
        refresh()
    }

    func change(_ change: (inout MascotState) -> Void) {
        guard isOn else { return }
        let before = model.state
        change(&model.state)
        let now = model.state
        guard now != before else { return }
        // Only a new state ends the wait: closing a card that was not open must not keep "Done" up for ever.
        restTimer?.invalidate()
        // A card came up over a result, which still has to go.
        if before.isCardOpen, !now.isCardOpen, !now.isRunning, now.question == nil { restLater(after: 6) }
        if now.needsUser, !before.needsUser {
            isHidden = false
            wave = true
        }
        if now.needsUser != before.needsUser { onAsking() }
        // Its question and the box to answer it in, without taking the keyboard. A card has its own buttons.
        if now.question != nil, now.question != before.question { openPad() }
        // The card opens where the pad is, or beside it while the user types there: their next keys would go to their own app.
        if !isTyping, before.question != nil && now.question == nil || now.isCardOpen && !before.isCardOpen { closePad() }
        refresh()
    }

    /// The result stays readable for a while, then the mascot rests. A question stays.
    func end(_ text: String, asks: Bool, choices: [String] = [], failed: Bool = false, stopped: Bool = false) {
        change { $0.end(text, asks: asks, choices: choices, failed: failed, stopped: stopped) }
        guard isOn, !asks else { return }
        if failed { isHidden = false }
        if text.count > MascotState.longResult, !isPadOpen, !isHidden {
            openPad()
            openedItself = true
        }
        refresh()
        restLater(after: ScreenUI.cardSeconds(text.count, voiceOver: NSWorkspace.shared.isVoiceOverEnabled))
    }

    private func restLater(after seconds: TimeInterval) {
        restTimer?.invalidate()
        restTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Someone reading it is not cut off.
                if let pad = self.pad, pad.frame.contains(NSEvent.mouseLocation) || self.isTyping { return self.restLater(after: 4) }
                self.model.state.rest()
                if self.openedItself { self.closePad() }
                self.refresh()
            }
        }
    }

    /// A message over whatever is shown, for a while.
    func say(_ text: String, seconds: TimeInterval) {
        guard isOn else { return }
        messageTimer?.invalidate()
        model.state.message = text
        refresh()
        messageTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.state.message = nil
                self?.refresh()
            }
        }
    }

    private func refresh() {
        let wanted = isOn && !isHidden
        if wanted, !panel.isVisible {
            goTo(activeScreen())
            fadeIn(panel, to: panel.frame)
        } else if !wanted, panel.isVisible {
            panel.orderOut(nil)
        }
        host.setAccessibilityLabel(model.state.spoken)
        follow(wanted)
        showWords()
        layPad()
        animate()
    }

    private func showWords() {
        let words = model.state.words
        // The pad says it already.
        guard panel.isVisible, !words.isEmpty, !isPadOpen, let area = panel.screen?.visibleFrame ?? (headless ? activeScreen().visibleFrame : nil) else {
            bubble?.panel.orderOut(nil)
            bubble = nil
            return
        }
        let view = ClickHost(rootView: MascotBubble(words: words))
        let frame = MascotPlace.bubble(view.fittingSize, beside: panel.frame, in: area)
        let shown = bubble ?? {
            let (made, holder) = makePanel(radius: DS.Radius.tile)
            Self.float(made, headless: headless)
            // Only to be read: what is under it still gets the click.
            made.ignoresMouseEvents = true
            return (made, holder)
        }()
        let isNew = bubble == nil
        bubble = shown
        shown.panel.setFrame(frame, display: false)
        shown.host.subviews.forEach { $0.removeFromSuperview() }
        fill(shown.host, with: view)
        Self.appear(shown.panel, fading: isNew)
    }

    // MARK: Moving

    private var shownDisplay: String? { panel.screen.flatMap(Self.uuid) }

    private static func uuid(_ screen: NSScreen) -> String? { screen.displayID.map { Displays.info($0, name: "").uuid } }

    /// Nil: stays on its display, or on another one when that has gone.
    private func goTo(_ screen: NSScreen?) {
        let own = panel.isVisible ? NSScreen.usersOwn.first { $0 == panel.screen } : nil
        let target = screen ?? own ?? activeScreen()
        guard screen != nil || panel.isVisible else { return }
        let share = Self.uuid(target).map { MascotPlace.saved(for: $0) } ?? MascotPlace.standard
        panel.setFrame(MascotPlace.frame(share, in: target.visibleFrame), display: true)
        if panel.isVisible {
            showWords()
            layPad()
        }
    }

    private func savePlace() {
        guard let screen = panel.screen, let display = shownDisplay else { return }
        MascotPlace.save(MascotPlace.share(of: panel.frame, in: screen.visibleFrame), for: display)
        // Left half over an edge, it comes back in.
        goTo(nil)
    }

    private func resetPlace() {
        if let display = shownDisplay { MascotPlace.save(nil, for: display) }
        goTo(nil)
    }

    /// Comes along to the display the user works on, but never while they may be about to click it.
    private func follow(_ on: Bool) {
        guard on != (followTimer != nil), !headless else { return }
        followTimer?.invalidate()
        followTimer = !on ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followTick() }
        }
        followTimer?.tolerance = 0.3
    }

    private func followTick() {
        let active = activeScreen()
        let stays = model.state.needsUser || isPadOpen || host.isDragging || active == panel.screen || panel.frame.contains(NSEvent.mouseLocation)
        ticksElsewhere = stays ? 0 : ticksElsewhere + 1
        // A pointer that only crosses another display is not work there.
        guard ticksElsewhere >= 3 else { return }
        ticksElsewhere = 0
        goTo(active)
    }

    // MARK: Moving about

    /// On the layer, so the window server draws it and Glide itself does nothing. Still at rest and with Reduce Motion.
    private func animate() {
        guard let layer = host.layer else { return }
        let mood = model.state.mood
        let floats = panel.isVisible && mood == .working && !Look.reduceMotion
        if !floats { layer.removeAnimation(forKey: "float") } else if layer.animation(forKey: "float") == nil {
            let up = CABasicAnimation(keyPath: "transform.translation.y")
            (up.fromValue, up.toValue, up.duration, up.autoreverses, up.repeatCount) = (-2, 3, 1.4, true, .infinity)
            up.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(up, forKey: "float")
        }
        guard wave, panel.isVisible else { return }
        wave = false
        guard !Look.reduceMotion else { return }
        let nod = CAKeyframeAnimation(keyPath: "transform.translation.y")
        (nod.values, nod.duration) = ([0, 7, 0, 5, 0], 0.7)
        layer.add(nod, forKey: "wave")
    }

    // MARK: The pad

    func togglePad() {
        if isPadOpen { closePad() } else if !model.state.isCardOpen { openPad() }
    }

    private func openPad() {
        guard isOn, !isPadOpen else { return layPad() }
        let (made, glass) = makePanel(radius: DS.Radius.panel)
        Self.float(made, headless: headless)
        made.wantsKey = true
        // A click on a button leaves the keyboard where it is; only the box takes it.
        made.becomesKeyOnlyIfNeeded = true
        made.onCancel = { [weak self] in self?.closePad() }
        let view = ClickHost(rootView: MascotPad(model: model))
        fill(glass, with: view)
        (pad, padHost) = (made, view)
        // Placed before it is shown: a window without a size never comes up.
        if let frame = padFrame() { made.setFrame(frame, display: false) }
        Self.appear(made, fading: true)
        showWords()
        takePictures()
    }

    /// Fades only the opacity: its size changes with its words, and an animation of the frame would bring the old one back.
    private static func appear(_ panel: KeyPanel, fading: Bool) {
        if fading, !Look.reduceMotion {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func padFrame() -> NSRect? {
        guard let view = padHost, let screen = panel.screen ?? (headless ? activeScreen() : nil) else { return nil }
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: MascotPad.width, height: min(view.fittingSize.height, screen.visibleFrame.height - 16))
        return MascotPlace.panel(size, beside: panel.frame, in: screen.visibleFrame)
    }

    func closePad() {
        pictureTask?.cancel()
        pictureTask = nil
        model.picture = nil
        // At once, not faded: it may have the keyboard, which goes back to the user's window.
        pad?.orderOut(nil)
        (pad, padHost) = (nil, nil)
        openedItself = false
        if isOn { showWords() }
    }

    /// Sized to what it holds, once SwiftUI has taken in the last change.
    private func layPad() {
        guard pad != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let pad = self.pad, let frame = self.padFrame() else { return }
            if pad.frame != frame { pad.setFrame(frame, display: true) }
        }
    }

    /// Two a second, and only while somebody can see them.
    private func takePictures() {
        pictureTask?.cancel()
        pictureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isPadOpen else { return }
                let had = self.model.picture != nil
                let picture = self.state.isRunning || self.state.question != nil ? await self.glimpse() : nil
                guard !Task.isCancelled else { return }
                self.model.picture = picture
                if had != (picture != nil) { self.layPad() }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// ⌃⌘Return: the user asked for the box.
    func focusReply() {
        guard isOn else { return }
        openPad()
        DispatchQueue.main.async { [weak self] in
            guard let self, let pad = self.pad else { return }
            func field(in view: NSView?) -> NSTextField? {
                guard let view else { return nil }
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap(field).first
            }
            pad.makeKey()
            if let box = field(in: pad.contentView) { pad.makeFirstResponder(box) }
        }
    }

    func setPassThrough(_ on: Bool) {
        panel.ignoresMouseEvents = on
        pad?.ignoresMouseEvents = on
    }

    // MARK: Right click

    private func menu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ run: @escaping () -> Void) { menu.addItem(BlockItem(title, run)) }
        if model.state.isRunning {
            add("Stop") { [weak self] in self?.model.onStop() }
            menu.addItem(.separator())
        }
        add("Hide Until Needed") { [weak self] in
            self?.isHidden = true
            self?.closePad()
            self?.refresh()
        }
        add("Reset Position") { [weak self] in self?.resetPlace() }
        add("Settings…") { [weak self] in self?.onOpenSettings() }
        return menu
    }
}

private final class BlockItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func chosen() { run() }
}

struct MascotFace: View {
    @ObservedObject var model: MascotModel
    var body: some View {
        PilotView(mood: model.state.mood).scaleEffect(0.8).frame(width: MascotPlace.size.width, height: MascotPlace.size.height)
    }
}

/// A click opens the pad, a drag moves the window, a right click opens the menu. One button for VoiceOver.
final class MascotHost: NSHostingView<MascotFace> {
    var onClick: () -> Void = {}
    var onMoved: () -> Void = {}
    /// Its words and its pad stay behind, so they make way until it is let go.
    var onDrag: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }
    private(set) var isDragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the button went down, and where the window was then.
    private var grabbed: (pointer: NSPoint, origin: NSPoint)?

    override func mouseDown(with event: NSEvent) {
        grabbed = window.map { (NSEvent.mouseLocation, $0.frame.origin) }
    }

    override func mouseDragged(with event: NSEvent) { drag(to: NSEvent.mouseLocation) }

    func drag(to pointer: NSPoint) {
        guard let window, let grabbed else { return }
        let dx = pointer.x - grabbed.pointer.x, dy = pointer.y - grabbed.pointer.y
        // A hand that shakes while it clicks.
        guard isDragging || hypot(dx, dy) >= 4 else { return }
        if !isDragging { onDrag() }
        isDragging = true
        window.setFrameOrigin(NSPoint(x: grabbed.origin.x + dx, y: grabbed.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) { letGo() }

    func letGo() {
        guard grabbed != nil else { return }
        let moved = isDragging
        (grabbed, isDragging) = (nil, false)
        moved ? onMoved() : onClick()
    }

    func grab(at pointer: NSPoint) { grabbed = window.map { (pointer, $0.frame.origin) } }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = makeMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}
