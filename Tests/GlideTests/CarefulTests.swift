import CoreImage
import Foundation
import Testing
@testable import Glide

private final class ClickDesktop: Desktop {
    var performed = 0
    /// What a click does to the screen.
    var onClick: (ClickDesktop) -> Void = { _ in }
    /// Dark boxes on a white screen.
    var boxes: [CGRect] = []

    func frame() async throws -> Data {
        let size = CGRect(x: 0, y: 0, width: 320, height: 200)
        var image = CIImage(color: .white).cropped(to: size)
        for box in boxes {
            // Core Image counts from the bottom.
            let flipped = CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height)
            image = CIImage(color: .black).cropped(to: flipped).composited(over: image)
        }
        return try jpeg(image)
    }
    func zoom(x: Double, y: Double, width: Double, height: Double) async throws -> Data { try await frame() }
    func perform(_ action: Action) async throws {
        performed += 1
        switch action {
        case .click, .drag: onClick(self)
        default: break
        }
    }
    func settle() async {}
    func context() async -> String { "" }
    /// Where the keyboard is, one answer per question; the last one stays. Empty: no browser is in front.
    var inBar: [Bool] = []
    func addressBarHasKeyboard() async -> Bool? { inBar.count > 1 ? inBar.removeFirst() : inBar.first }
}

struct CarefulTests {
    private func press(_ combo: String, checks: ActionOption.CheckAgain?) async throws -> CarefulDesktop {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await ActionOption.$checkAgain.withValue(checks) { try await careful.perform(.key(combo, times: 1)) }
        return careful
    }

    @Test func anAddressBarThatAlreadyHadTheKeyboardIsNotADeadShortcut() async throws {
        desktop.inBar = [true]
        try await press("cmd+l", checks: nil).perform(.type("glide"))
        #expect(desktop.performed == 2)
    }

    @Test func aMissedAddressBarShortcutIsPressedOnceMoreThroughTheGate() async throws {
        var checked = 0
        desktop.inBar = [false, true]
        let careful = try await press("cmd+l", checks: .init { checked += 1 })
        #expect(checked == 1 && desktop.performed == 2)
        try await careful.perform(.type("glide"))

        desktop.performed = 0
        desktop.inBar = [false]
        await #expect(throws: GlideError.self) { _ = try await press("cmd+l", checks: .init { throw GlideError("refused") }) }
        #expect(desktop.performed == 1)
        await #expect(throws: GlideError.self) { try await press("cmd+l", checks: .init {}).perform(.type("glide")) }
    }

    @Test func aNewTabIsNeverAskedForTwice() async throws {
        // Typing now would replace the address of the tab that was already open.
        desktop.inBar = [true]
        await #expect(throws: GlideError.self) { try await press("cmd+t", checks: .init {}).perform(.type("glide")) }
        #expect(desktop.performed == 1)
    }

    private let desktop = ClickDesktop()

    private func click(_ x: Double = 100) -> Action { .click(x: x, y: 100, button: "left", count: 1, modifiers: []) }

    @Test func aClickThatDoesNothingIsRefusedTheThirdTime() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(click())
        try await careful.perform(.wait(0))
        try await careful.perform(click(104))
        await #expect(throws: GlideError.self) { try await careful.perform(click()) }
        // Somewhere else is a new try, and so is the same spot after it.
        try await careful.perform(click(200))
        try await careful.perform(click())
    }

    @Test func typingAfterADeadShortcutIsRefusedOnce() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.key("cmd+l", times: 1))
        await #expect(throws: GlideError.self) { try await careful.perform(.type("glide")) }
        try await careful.perform(.type("glide"))
    }

    @Test(arguments: ["cmd+end", "cmd+home", "ctrl+pageup", "cmd+pagedown", "cmd+b", "cmd+i", "cmd+u", "ctrl+e", "ctrl+k"])
    func typingGoesOnAfterAShortcutThatOnlyMovesOrFormats(combo: String) async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.key(combo, times: 1))
        try await careful.perform(.type("glide"))
        #expect(desktop.performed == 2)
    }

    @Test func aSmallMoveThatWorkedIsNotRepeated() async throws {
        // A slider knob moves a few points: too little for the coarse picture.
        desktop.boxes = [CGRect(x: 100, y: 95, width: 5, height: 10)]
        desktop.onClick = { $0.boxes = [CGRect(x: 105, y: 95, width: 5, height: 10)] }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.drag(x: 102, y: 100, toX: 107, toY: 100))
        #expect(desktop.performed == 1)
    }

    @Test func aSmallDragThatMissedIsStillTriedElsewhere() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        await #expect(throws: GlideError.self) { try await careful.perform(.drag(x: 100, y: 100, toX: 110, toY: 100)) }
        #expect(desktop.performed > 1)
    }

    @Test func aClickThatShowsSomethingCanGoOn() async throws {
        // A number in a small field goes up by one.
        desktop.onClick = { $0.boxes = [CGRect(x: 40, y: $0.performed % 2 == 0 ? 60 : 64, width: 5, height: 3)] }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        for _ in 0..<5 { try await careful.perform(click()) }
        #expect(desktop.performed == 5)
    }

    @Test func aBlinkingCaretAndTheClockAreNotAReaction() async throws {
        desktop.onClick = { d in
            d.boxes = [CGRect(x: 250, y: 0, width: 10 * d.performed, height: 6)]
            if d.performed % 2 == 0 { d.boxes.append(CGRect(x: 48, y: 64, width: 1, height: 16)) }
        }
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(click())
        try await careful.perform(click())
        await #expect(throws: GlideError.self) { try await careful.perform(click()) }
    }

    @Test func theSameTextIsNotTypedAThirdTime() async throws {
        let careful = CarefulDesktop(desktop, userIsTalking: { false })
        try await careful.perform(.type("hello"))
        try await careful.perform(.type("hello"))
        await #expect(throws: GlideError.self) { try await careful.perform(.type("hello")) }
        try await careful.perform(.key("tab", times: 1))
        try await careful.perform(.type("hello"))
    }

    @Test func onlyWhatHappenedAtTheSpotCounts() async throws {
        let empty = try Raster(jpeg: try await desktop.frame())
        desktop.boxes = [CGRect(x: 100, y: 100, width: 60, height: 60)]
        let popup = try Raster(jpeg: try await desktop.frame())
        desktop.boxes = [CGRect(x: 100, y: 100, width: 2, height: 16)]
        let caret = try Raster(jpeg: try await desktop.frame())
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 130, y: 130)) > 0.9)
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 20, y: 20)) == 0)
        #expect(caret.changedShare(from: empty, around: CGPoint(x: 100, y: 108)) < 0.25)
        // Off the picture, and in its corner.
        #expect(popup.changedShare(from: empty, around: CGPoint(x: 900, y: 900)) == 0)
        #expect(popup.changedShare(from: empty, around: .zero) == 0)
    }

    @Test func stepsThatKeepDoingNothingAreNoticed() {
        var watch = RepeatWatch()
        #expect(watch.note("tab", still: true) == nil)
        #expect(watch.note("tab", still: true) == nil)
        #expect(watch.note("tab", still: true) == 3)
        #expect(watch.note("tab", still: false) == nil)
        #expect(["a", "b", "a"].allSatisfy { watch.note($0, still: true) == nil })
        #expect(watch.note("b", still: true) == 2)
        // A scroll or a wait is not a step that can fail.
        watch = RepeatWatch()
        #expect((0..<5).allSatisfy { _ in watch.note("", still: true) == nil })
    }

    @Test func spotsFindsOneAndTwoBlobsAndIgnoresACaret() async throws {
        let region = CGRect(x: 0, y: 0, width: 320, height: 200)
        desktop.boxes = []
        let blank = try Raster(jpeg: try await desktop.frame())

        desktop.boxes = [CGRect(x: 40, y: 60, width: 32, height: 32)]
        let one = try Raster(jpeg: try await desktop.frame())
        let oneSpots = one.spots(changedFrom: blank, in: region)
        try #require(oneSpots.count == 1)
        #expect(abs(oneSpots[0].center.x - 56) <= 8 && abs(oneSpots[0].center.y - 76) <= 8)
        #expect(oneSpots[0].bounds.width >= 6 && oneSpots[0].bounds.height >= 6)
        #expect(oneSpots[0].size >= 8)
        #expect(oneSpots[0].meanGrey < 128)

        desktop.boxes = [CGRect(x: 40, y: 60, width: 32, height: 32), CGRect(x: 200, y: 120, width: 32, height: 32)]
        let two = try Raster(jpeg: try await desktop.frame())
        let twoSpots = two.spots(changedFrom: blank, in: region)
        #expect(twoSpots.count == 2)
        #expect(twoSpots.contains { abs($0.center.x - 56) <= 8 && abs($0.center.y - 76) <= 8 })
        #expect(twoSpots.contains { abs($0.center.x - 216) <= 8 && abs($0.center.y - 136) <= 8 })

        desktop.boxes = [CGRect(x: 104, y: 104, width: 2, height: 16)]
        let caret = try Raster(jpeg: try await desktop.frame())
        #expect(caret.spots(changedFrom: blank, in: region).isEmpty)
    }

    @Test func spotsHandlesOutOfBoundsRegionsAndSizeMismatch() async throws {
        let blank = try Raster(jpeg: try await desktop.frame())
        desktop.boxes = [CGRect(x: 288, y: 168, width: 32, height: 32)]
        let corner = try Raster(jpeg: try await desktop.frame())

        let partial = corner.spots(changedFrom: blank, in: CGRect(x: 280, y: 160, width: 100, height: 100))
        try #require(partial.count == 1)
        #expect(abs(partial[0].center.x - 304) <= 8 && abs(partial[0].center.y - 184) <= 8)

        #expect(corner.spots(changedFrom: blank, in: CGRect(x: 400, y: 400, width: 50, height: 50)).isEmpty)
        #expect(corner.spots(changedFrom: blank, in: CGRect(x: -100, y: -100, width: 50, height: 50)).isEmpty)
        #expect(corner.spots(changedFrom: blank, in: CGRect(x: 0, y: 0, width: 0, height: 50)).isEmpty)

        let small = try Raster(jpeg: try await desktop.frame(), width: 160, height: 100)
        #expect(corner.spots(changedFrom: small, in: CGRect(x: 0, y: 0, width: 320, height: 200)).isEmpty)
    }

    @Test func spotsKeepsNearbyBoxesSeparateAtEveryOffset() async throws {
        let region = CGRect(x: 0, y: 0, width: 320, height: 200)
        desktop.boxes = []
        let blank = try Raster(jpeg: try await desktop.frame())
        for offset in 0...7 {
            let x = CGFloat(offset)
            desktop.boxes = [CGRect(x: x, y: 60, width: 32, height: 32), CGRect(x: x + 39, y: 60, width: 32, height: 32)]
            let frame = try Raster(jpeg: try await desktop.frame())
            let found = frame.spots(changedFrom: blank, in: region).sorted { $0.center.x < $1.center.x }
            try #require(found.count == 2)
            #expect(abs(found[0].center.x - (x + 16)) <= 4 && abs(found[1].center.x - (x + 55)) <= 4)
            #expect(!found[0].bounds.intersects(found[1].bounds))
        }
    }

    @Test func spotsKeepsBoxesTwelvePixelsApartSeparate() async throws {
        let region = CGRect(x: 0, y: 0, width: 320, height: 200)
        desktop.boxes = []
        let blank = try Raster(jpeg: try await desktop.frame())
        for offset in 0...7 {
            let x = CGFloat(offset)
            desktop.boxes = [CGRect(x: x, y: 60, width: 32, height: 32), CGRect(x: x + 44, y: 60, width: 32, height: 32)]
            let frame = try Raster(jpeg: try await desktop.frame())
            let found = frame.spots(changedFrom: blank, in: region).sorted { $0.center.x < $1.center.x }
            try #require(found.count == 2)
            #expect(abs(found[0].center.x - (x + 16)) <= 4 && abs(found[1].center.x - (x + 60)) <= 4)
            #expect(!found[0].bounds.intersects(found[1].bounds))
        }
    }

    @Test func spotsUsesThresholdThirtyByDefaultAndSupportsFourteen() async throws {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let faint = try #require(CIColor(red: 0.92, green: 0.92, blue: 0.92, colorSpace: srgb))
        let size = CGRect(x: 0, y: 0, width: 320, height: 200)
        let box = CGRect(x: 40, y: 104, width: 32, height: 32)
        let blank = try Raster(jpeg: try jpeg(CIImage(color: .white).cropped(to: size)))
        let image = CIImage(color: faint).cropped(to: box).composited(over: CIImage(color: .white).cropped(to: size))
        let subtle = try Raster(jpeg: try jpeg(image))
        #expect(subtle.spots(changedFrom: blank, in: size).isEmpty)
        let found = subtle.spots(changedFrom: blank, in: size, threshold: Raster.stillThreshold)
        #expect(found.count == 1)
    }

    @Test func foregroundScoreWeighsContrastAndPixelCount() async throws {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let grey = try #require(CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: srgb))
        let size = CGRect(x: 0, y: 0, width: 320, height: 200)
        let blank = try Raster(jpeg: try jpeg(CIImage(color: .white).cropped(to: size)))
        let smallBox = CGRect(x: 40, y: 120, width: 12, height: 12)
        let largeBox = CGRect(x: 160, y: 60, width: 80, height: 80)
        let image = CIImage(color: .black).cropped(to: smallBox)
            .composited(over: CIImage(color: grey).cropped(to: largeBox))
            .composited(over: CIImage(color: .white).cropped(to: size))
        let frame = try Raster(jpeg: try jpeg(image))
        let spots = frame.spots(changedFrom: blank, in: size).sorted { $0.center.x < $1.center.x }
        try #require(spots.count == 2)
        let common = try #require(blank.dominantGrey(in: size))
        #expect(frame.foregroundScore(of: spots[1], common: common) > frame.foregroundScore(of: spots[0], common: common))
        #expect(blank.foregroundScore(of: spots[1], common: common) == 0)
    }
}
