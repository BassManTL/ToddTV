import Foundation

/// The colours of a show's block in the guide grid, as sRGB hex values and opacities, and which text colour
/// goes on which block. `GuideStyle` in the app turns them into `NSColor`s; the rule lives here so a test can
/// check every text against the block it sits on.
///
/// The blocks sit on the panel's dark glass with the picture dimmed behind it. Over the brightest picture,
/// every text below keeps a contrast of at least 4.5:1, hovered or not.
public enum GuideBlockPalette {
    /// A colour with an opacity, drawn over what is below it.
    public struct Fill: Equatable, Sendable {
        public let rgb: UInt32
        public let alpha: Double

        public init(rgb: UInt32, alpha: Double) {
            self.rgb = rgb
            self.alpha = alpha
        }
    }

    public static let upcomingFill = Fill(rgb: 0xFFFFFF, alpha: 0.09)
    public static let pastFill = Fill(rgb: 0xFFFFFF, alpha: 0.04)
    public static let onNowFill = Fill(rgb: 0x21D0B2, alpha: 0.24)
    /// Laid over a block's own fill while the pointer is on it.
    public static let hoverFill = Fill(rgb: 0xFFFFFF, alpha: 0.07)

    public static let title: UInt32 = 0xF2F2F7
    public static let pastTitle: UInt32 = 0x98989D
    public static let secondary: UInt32 = 0xA1A1A6
    public static let onNowSecondary: UInt32 = 0xD1D1D6
    /// The time, and a past show's title, on a hovered block: the hover fill is lighter, so they are too. Light
    /// enough to keep the margin a plain block has (4.9:1), since what reaches the screen comes out a little
    /// under these figures (a hovered block measured 4.57:1 where #AEAEB2 works out at 4.61:1).
    public static let hoveredSecondary: UInt32 = 0xB4B4B8

    /// The block's own fill.
    public static func fill(for state: GuideListingState) -> Fill {
        switch state {
        case .past: pastFill
        case .onNow: onNowFill
        case .upcoming: upcomingFill
        }
    }

    /// The show's title.
    public static func titleColor(for state: GuideListingState, isHovered: Bool) -> UInt32 {
        guard state == .past else { return title }
        return isHovered ? hoveredSecondary : pastTitle
    }

    /// The start time under the title.
    public static func timeColor(for state: GuideListingState, isHovered: Bool) -> UInt32 {
        if state == .onNow { return onNowSecondary }
        return isHovered ? hoveredSecondary : secondary
    }
}
