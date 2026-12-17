import Foundation
import Testing
@testable import ToddTVCore

/// Every text of a guide block against the block it is drawn on, over the dimmed Guide background.
@Suite struct GuideBlockPaletteTests {
    /// sRGB components 0...255, blended in gamma-encoded space as Core Graphics draws them.
    private typealias RGB = (r: Double, g: Double, b: Double)

    private static func rgb(_ hex: UInt32) -> RGB {
        (Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF))
    }

    private static func over(_ below: RGB, _ hex: UInt32, alpha: Double) -> RGB {
        let top = rgb(hex)
        return (below.r + alpha * (top.r - below.r), below.g + alpha * (top.g - below.g), below.b + alpha * (top.b - below.b))
    }

    private static func luminance(_ color: RGB) -> Double {
        func linear(_ value: Double) -> Double {
            let c = value / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
    }

    private static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The panel behind the grid in Guide mode, over the worst picture (white): the picture dimmed by black at
    /// 86% (`ContentView`), then the panel's tint #1E1E22 at 93% (`Theme.panelTint`, `floatingGlass`).
    private static let panel = over(over(rgb(0xFFFFFF), 0x000000, alpha: 0.86), 0x1E1E22, alpha: 0.93)

    private static func background(_ state: GuideListingState, isHovered: Bool) -> RGB {
        let fill = GuideBlockPalette.fill(for: state)
        let block = over(panel, fill.rgb, alpha: fill.alpha)
        guard isHovered else { return block }
        return over(block, GuideBlockPalette.hoverFill.rgb, alpha: GuideBlockPalette.hoverFill.alpha)
    }

    @Test func theModelMatchesTheFiguresInGuideStyle() {
        // GuideStyle's comment: the white-at-9% block under 11 pt secondary text is 4.9:1.
        let ratio = Self.contrast(Self.rgb(GuideBlockPalette.secondary), Self.background(.upcoming, isHovered: false))
        #expect(abs(ratio - 4.92) < 0.01)
    }

    @Test(arguments: [GuideListingState.past, .onNow, .upcoming], [false, true])
    func everyBlockTextReachesFourAndAHalfToOne(state: GuideListingState, isHovered: Bool) {
        let background = Self.background(state, isHovered: isHovered)
        let title = Self.contrast(Self.rgb(GuideBlockPalette.titleColor(for: state, isHovered: isHovered)), background)
        let time = Self.contrast(Self.rgb(GuideBlockPalette.timeColor(for: state, isHovered: isHovered)), background)
        #expect(title >= 4.5, "title \(title)")
        #expect(time >= 4.5, "time \(time)")
    }

    @Test func aHoveredBlockKeepsTheMarginOfAPlainOne() {
        let plain = Self.contrast(Self.rgb(GuideBlockPalette.secondary), Self.background(.upcoming, isHovered: false))
        let hovered = Self.contrast(
            Self.rgb(GuideBlockPalette.timeColor(for: .upcoming, isHovered: true)), Self.background(.upcoming, isHovered: true))
        #expect(hovered >= plain - 0.05, "hovered \(hovered), plain \(plain)")
    }

    @Test func hoveringLightensOnlyTheGreyTexts() {
        #expect(GuideBlockPalette.timeColor(for: .upcoming, isHovered: true) == 0xB4B4B8)
        #expect(GuideBlockPalette.titleColor(for: .past, isHovered: true) == 0xB4B4B8)
        #expect(GuideBlockPalette.timeColor(for: .past, isHovered: true) == 0xB4B4B8)
        #expect(GuideBlockPalette.titleColor(for: .upcoming, isHovered: true) == GuideBlockPalette.title)
        #expect(GuideBlockPalette.timeColor(for: .onNow, isHovered: true) == GuideBlockPalette.onNowSecondary)
        #expect(GuideBlockPalette.timeColor(for: .upcoming, isHovered: false) == GuideBlockPalette.secondary)
        #expect(GuideBlockPalette.titleColor(for: .past, isHovered: false) == GuideBlockPalette.pastTitle)
    }

    @Test func withoutTheLighterTextAHoveredBlockWouldFallShort() {
        // Why `hoveredSecondary` exists: the plain grey on a hovered upcoming block is under 4.5:1.
        let ratio = Self.contrast(Self.rgb(GuideBlockPalette.secondary), Self.background(.upcoming, isHovered: true))
        #expect(ratio < 4.5)
    }
}
