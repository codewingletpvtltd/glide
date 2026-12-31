import CoreGraphics
import Testing
@testable import Glide

struct SecondScreenTests {
    private let size = SecondScreen.size
    private let laptop = CGRect(x: 0, y: 0, width: 1280, height: 832)

    @Test func itSharesOnlyACornerWithOneDisplay() throws {
        let origin = try #require(SecondScreen.origin(for: size, beside: [laptop]))
        #expect(origin == CGPoint(x: 1280, y: 832))
    }

    @Test(arguments: [
        CGRect(x: 1280, y: 0, width: 1920, height: 1080), CGRect(x: -1920, y: -200, width: 1920, height: 1080),
        CGRect(x: 0, y: -1080, width: 1920, height: 1080), CGRect(x: 0, y: 832, width: 1920, height: 1080),
    ])
    func itNeverSharesAnEdgeWithTwo(other: CGRect) throws {
        let origin = try #require(SecondScreen.origin(for: size, beside: [laptop, other]))
        let rect = CGRect(origin: origin, size: size)
        for d in [laptop, other] { #expect(rect.intersection(d).width * rect.intersection(d).height == 0 || rect.intersection(d).isNull) }
        #expect(SecondScreen.touchesOnlyAtCorners(rect, [laptop, other]))
    }

    @Test func anEdgeOrAnOverlapIsNotACorner() {
        #expect(!SecondScreen.touchesOnlyAtCorners(CGRect(x: 1280, y: 0, width: 1440, height: 900), [laptop]))
        #expect(!SecondScreen.touchesOnlyAtCorners(CGRect(x: 1280, y: 831, width: 1440, height: 900), [laptop]))
        #expect(!SecondScreen.touchesOnlyAtCorners(CGRect(x: 600, y: 400, width: 1440, height: 900), [laptop]))
        #expect(SecondScreen.touchesOnlyAtCorners(CGRect(x: 1280, y: 832, width: 1440, height: 900), [laptop]))
    }

    @Test func onlyTheNamedWindowIsMadeActive() {
        let records = AppInput.records(for: 0x01020304, active: true)
        #expect(records.map { $0[0x08] } == [0x0D, 1, 2])
        for record in records {
            #expect(record.count == 0xF8 && record[0x04] == 0xF8)
            #expect(Array(record[0x3C..<0x40]) == [4, 3, 2, 1])
        }
        #expect(records[0][0x8A] == 1)
        let off = AppInput.records(for: 7, active: false)
        #expect(off.count == 1 && off[0][0x8A] == 2)
    }

    /// Keys for a window that cannot be shown to have its app's keyboard are never sent.
    @Test func keysAreRefusedWhenTheWindowIsNotKnownToGetThem() async {
        let nowhere = AppInput.Window(pid: 99_999_999, id: 1, frame: .zero)
        #expect(await AppInput.type("x", in: nowhere, .open) == .otherWindow)
        #expect(AppInput.press(36, in: nowhere, .open) == .otherWindow)
    }

    @Test func aStopEndsTypingAndClickingBeforeAnythingIsSent() async {
        let nowhere = AppInput.Window(pid: 99_999_999, id: 1, frame: .zero)
        let task = Task { () -> [AppInput.Refusal?] in
            while !Task.isCancelled { await Task.yield() }
            return [await AppInput.type("x", in: nowhere, .open), await AppInput.click(nowhere, at: .zero, primed: false, .open)]
        }
        task.cancel()
        #expect(await task.value == [.stopped, .stopped])
    }

    @Test func withoutADisplayThereIsNoPlace() {
        #expect(SecondScreen.origin(for: size, beside: []) == nil)
    }
}
