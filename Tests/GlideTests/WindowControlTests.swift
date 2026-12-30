import CoreGraphics
import Testing
@testable import Glide

struct WindowControlTests {
    /// A window whose app does not answer whether it fills the screen when `fullScreen` is nil.
    private final class Window: WindowDriver {
        var fullScreen: Bool?
        var asked = 0

        init(fullScreen: Bool?) { self.fullScreen = fullScreen }

        func isMinimized() async -> Bool? { false }
        func isFullScreen() async -> Bool? { fullScreen }
        func isMaximized() async -> Bool { false }
        func size() async -> CGSize { .zero }
        func requestMinimized(_ on: Bool) async {}
        func requestFullScreen(_ on: Bool) async {
            asked += 1
            if fullScreen != nil { fullScreen = on }
        }
        func requestMaximized() async {}
        func focus() async {}
        func transitionPause(leavingFullScreen: Bool) -> Double { 0 }
    }

    @Test func anAppThatDoesNotAnswerIsNeverCalledDone() async {
        let error = await #expect(throws: GlideError.self) {
            try await WindowControl.reach(.windowed, with: Window(fullScreen: nil), limit: 0.3)
        }
        #expect(error?.localizedDescription.contains("not answering") == true)
    }

    @Test func aWindowThatChangesIsAskedOnce() async throws {
        let window = Window(fullScreen: true)
        try await WindowControl.reach(.windowed, with: window)
        #expect(window.asked == 1 && window.fullScreen == false)
    }
}
