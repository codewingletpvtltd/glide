import AppKit
import SwiftUI
import Testing
@testable import Glide

@MainActor
struct ThemeTests {
    private static let modes: [NSAppearance.Name] = [.aqua, .darkAqua]

    /// Red, green and blue as drawn in this mode, on top of `under` when the colour is see-through.
    private func rgb(_ colour: Color, _ mode: NSAppearance.Name, on under: [CGFloat] = [0, 0, 0]) -> [CGFloat] {
        var out: [CGFloat] = []
        NSAppearance(named: mode)?.performAsCurrentDrawingAppearance {
            guard let c = NSColor(colour).usingColorSpace(.sRGB) else { return }
            out = zip([c.redComponent, c.greenComponent, c.blueComponent], under).map { $0 * c.alphaComponent + $1 * (1 - c.alphaComponent) }
        }
        return out
    }

    private func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        func luminance(_ c: [CGFloat]) -> CGFloat {
            let weights: [CGFloat] = [0.2126, 0.7152, 0.0722]
            return zip(c, weights).reduce(CGFloat(0)) { sum, part in
                let (v, weight) = part
                let linear: CGFloat = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                return sum + linear * weight
            }
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func textReadsOnEverySurfaceInLightAndDark() {
        for mode in Self.modes {
            for surface in [DS.window, DS.card, DS.sidebar, DS.button, DS.field] {
                for text in [DS.text, DS.secondary, DS.ok, DS.warn, DS.error] {
                    let found = contrast(rgb(text, mode), rgb(surface, mode))
                    #expect(found >= 4.5, "\(text) on \(surface) in \(mode.rawValue): \(found)")
                }
            }
            for (surface, fills) in [(DS.window, [DS.hover, DS.tile, DS.menuTile]), (DS.card, [DS.hover, DS.tile]), (DS.sidebar, [DS.hover, DS.selected])] {
                for fill in fills {
                    for text in [DS.text, DS.secondary] {
                        let found = contrast(rgb(text, mode), rgb(fill, mode, on: rgb(surface, mode)))
                        #expect(found >= 4.5, "\(text) on \(fill) over \(surface) in \(mode.rawValue): \(found)")
                    }
                }
            }
        }
    }

    @Test func aSwitchThatIsOffAndTheEdgesShowInLightMode() {
        for surface in [DS.window, DS.card] {
            let under = rgb(surface, .aqua)
            let track = rgb(DS.switchOff, .aqua, on: under)
            #expect(contrast(track, under) >= 3, "the track on \(surface)")
            #expect(contrast([1, 1, 1], track) >= 3, "the knob on its track")
            // A hairline has no 3:1 target here: a field and a button also stand out by their fill, and Increase Contrast darkens the line.
            #expect(contrast(rgb(DS.controlStroke, .aqua, on: under), under) >= 1.8)
            #expect(contrast(rgb(DS.stroke, .aqua, on: under), under) >= 1.3)
        }
    }

    @Test func aMenuTileIsLighterThanThePanelInBothModes() {
        for mode in Self.modes {
            let panel = rgb(DS.window, mode)
            #expect(rgb(DS.menuTile, mode, on: panel)[0] > panel[0])
        }
    }

    @Test func aStatusChipReadsOnItsOwnFill() {
        for mode in Self.modes {
            for surface in [DS.window, DS.card] {
                for kind in StatusChip.Kind.allCases {
                    let found = contrast(rgb(kind.colour, mode), rgb(kind.fill, mode, on: rgb(surface, mode)))
                    #expect(found >= 4.5, "\(kind) in \(mode.rawValue): \(found)")
                }
            }
        }
    }

    @Test func everyThemeReadsAsAFillAndAsAnIcon() {
        for mode in Self.modes {
            #expect(contrast([1, 1, 1], rgb(DS.errorSolid, mode)) >= 4.5)
            for theme in Theme.allCases where theme != .graphite {
                #expect(contrast([1, 1, 1], rgb(theme.fill, mode)) >= 4.5, "white on \(theme.name)")
                #expect(contrast(rgb(theme.ink, mode), rgb(DS.card, mode)) >= 3, "\(theme.name) icon in \(mode.rawValue)")
            }
        }
    }

    @Test func textReadsOnEveryThemesControls() {
        for mode in Self.modes {
            for theme in Theme.allCases {
                let button = rgb(DS.button, mode), window = rgb(DS.window, mode), card = rgb(DS.card, mode)
                let fill = rgb(theme.fill, mode, on: card)
                let pairs: [(String, [CGFloat], [CGFloat])] = [
                    ("primary button", rgb(theme.onInk, mode), fill),
                    ("primary button under the pointer", rgb(theme.onInk, mode), rgb(theme.fillHover, mode, on: fill)),
                    ("red button under the pointer", [1, 1, 1], rgb(DS.solidHover, mode, on: rgb(DS.errorSolid, mode))),
                    ("button under the pointer", rgb(DS.text, mode), rgb(DS.hover, mode, on: button)),
                    ("destructive button's words", rgb(DS.error, mode), rgb(DS.hover, mode, on: button)),
                    ("chosen segment", [1, 1, 1], rgb(theme.segment, mode)),
                    ("link in a window", rgb(theme.link, mode, on: window), window),
                    ("link in a card", rgb(theme.link, mode, on: card), card),
                    ("link in a box", rgb(theme.link, mode, on: rgb(DS.tile, mode, on: window)), rgb(DS.tile, mode, on: window)),
                    ("label beside the pointer or a ring", [1, 1, 1], rgb(Color(nsColor: theme.deep), mode)),
                ]
                for (what, text, under) in pairs {
                    let found = contrast(text, under)
                    #expect(found >= 4.5, "\(what), \(theme.name) in \(mode.rawValue): \(found)")
                }
                #expect(contrast(rgb(theme.ink, mode, on: card), card) >= 3, "\(theme.name) switch, focus ring and progress in \(mode.rawValue)")
            }
        }
    }

    /// On macOS 26 a tint above a system menu froze it in the colours of the mode it was first drawn in.
    @Test func menusFollowASwitchBetweenLightAndDark() async throws {
        let page = NSHostingView(rootView: SettingsView(model: SettingsModel()))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 760, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page
        defer {
            window.contentView = nil
            window.close()
        }
        for (first, then) in [(Self.modes[0], Self.modes[1]), (Self.modes[1], Self.modes[0])] {
            window.appearance = NSAppearance(named: first)
            window.orderBack(nil)
            try await Task.sleep(nanoseconds: 500_000_000)
            window.appearance = NSAppearance(named: then)
            try await Task.sleep(nanoseconds: 500_000_000)
            let menu = try #require(popUps(in: page).first)
            let box = menu.convert(menu.bounds, to: page)
            let picture = try #require(page.bitmapImageRepForCachingDisplay(in: box))
            page.cacheDisplay(in: box, to: picture)
            let card = rgb(DS.card, then)
            var best: CGFloat = 1
            for x in 0..<picture.pixelsWide {
                for y in 0..<picture.pixelsHigh {
                    guard let c = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.9 else { continue }
                    best = max(best, contrast([c.redComponent, c.greenComponent, c.blueComponent], card))
                }
            }
            #expect(best >= 4.5, "the menu's words after a switch to \(then.rawValue): \(best)")
        }
    }

    private func popUps(in view: NSView) -> [NSPopUpButton] {
        view.subviews.flatMap { ($0 as? NSPopUpButton).map { [$0] } ?? popUps(in: $0) }
    }

    /// The bar and the pointer stay dark in light mode, so their colours must not follow the mode.
    @Test func theBarsColoursAreTheSameInBothModes() {
        for theme in Theme.allCases {
            #expect(rgb(Color(nsColor: theme.light), .aqua) == rgb(Color(nsColor: theme.light), .darkAqua))
            var made: [NSColor] = []
            for mode in Self.modes { NSAppearance(named: mode)?.performAsCurrentDrawingAppearance { made.append(theme.deep) } }
            #expect(made.count == 2 && made.first == made.last)
        }
    }

    @Test func theScrollBarFixTakesThePageAndNotATextBoxInsideIt() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let probe = OverlayScrollbar.Probe(frame: root.bounds)
        let page = NSScrollView(frame: root.bounds)
        let box = NSScrollView(frame: NSRect(x: 20, y: 20, width: 200, height: 60))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 900))
        content.addSubview(box)
        page.documentView = content
        for scroll in [page, box] { scroll.scrollerStyle = .legacy }
        root.addSubview(probe)
        root.addSubview(page)
        probe.apply()
        #expect(page.scrollerStyle == .overlay && page.autohidesScrollers)
        #expect(box.scrollerStyle == .legacy)
    }
}
