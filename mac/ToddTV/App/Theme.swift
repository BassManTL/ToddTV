import SwiftUI
import ToddTVCore

/// The colours and measurements of the window (`Mashup.dc.html`). Every text colour here reaches a 4.5:1
/// contrast ratio on the surface it is drawn on: the dark glass of the panel and card (about #1E1E22), the
/// accent-tinted selected row, and the black window.
enum Theme {
    /// The app's teal.
    static let accent = Color(hex: 0x21D0B2)
    /// The window behind the picture.
    static let window = Color(hex: 0x050506)

    static let text = Color(hex: 0xF2F2F7)
    /// 11 and 12 pt labels on the glass.
    static let secondaryText = Color(hex: 0xA1A1A6)
    /// Section headings and the search icon, on the panel's glass.
    static let tertiaryText = Color(hex: 0x98989D)
    /// Secondary text on a row tinted with the accent.
    static let selectedSecondaryText = Color(hex: 0xE5E5EA)
    /// The label of the segment that is not selected.
    static let unselectedSegmentText = Color(hex: 0xC7C7CC)
    /// The text over the picture (the encoding readout), on its own dark capsule.
    static let overlayText = Color(hex: 0xD1D1D6)

    static let live = Color(hex: 0xD93036)
    static let positive = Color(hex: 0x30D158)
    static let negative = Color(hex: 0xFF453A)
    /// The hint under "Playback unavailable".
    static let errorText = Color(hex: 0xF0A194)

    static let hairline = Color.white.opacity(0.08)
    static let fieldFill = Color.white.opacity(0.08)
    static let glassBorder = Color.white.opacity(0.12)
    /// What the panel's glass is tinted with, so text on it keeps its contrast over any picture.
    static let panelTint = Color(hex: 0x1E1E22)
    /// The same for the pill and the card.
    static let cardTint = Color(hex: 0x202024)

    enum Layout {
        static let panelRadius: CGFloat = 16
        static let cardRadius: CGFloat = 18
        static let panelMargin = CGFloat(ShellLayout.panelMargin)
        static let panelTop = CGFloat(ShellLayout.panelTop)
        static let cardGap = CGFloat(ShellLayout.cardGap)
        static let sidebarWidth = CGFloat(ShellLayout.sidebarWidth)
        static let channelColumnWidth = CGFloat(ShellLayout.channelColumnWidth)
        static let channelRowHeight: CGFloat = 46
        /// The speed of the panel growing and shrinking.
        static let panelAnimation = Animation.smooth(duration: 0.28)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }
}
