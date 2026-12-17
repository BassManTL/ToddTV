import AppKit
import SwiftUI
import ToddTVCore

/// The measurements and colours of the guide grid (`Mashup.dc.html`, Guide mode). Every text colour reaches a
/// 4.5:1 contrast ratio on the surface it is drawn on, over the panel's dark glass with the picture dimmed
/// behind it: the lightest block fill (white at 9%) under 11 pt secondary text is 4.9:1, a hovered block's
/// lighter grey (#B4B4B8) is 4.9:1 too, the accent-tinted block under its lighter secondary text is 6.6:1, and
/// white on the now pill is 4.7:1. The block colours come from `GuideBlockPalette` in Core, whose tests check
/// every pair.
enum GuideStyle {
    /// The sticky channel cell: tile, name and the gap before the timeline.
    static let channelCellWidth: CGFloat = 188
    static let rowHeight: CGFloat = 50
    static let rulerHeight: CGFloat = 28
    static let headerHeight: CGFloat = 30
    static let controlHeight: CGFloat = 28
    static let previewSize = CGSize(width: 112, height: 63)

    /// A block sits 4 pt in from its row's top and bottom, and 2 pt in from each side so neighbours leave a 4 pt gap.
    static let blockInsetX: CGFloat = 2
    static let blockInsetY: CGFloat = 4
    static let blockRadius: CGFloat = 8
    /// The corner of a block that is cut off by the window's edge: nearly square, so it reads as continuing.
    static let clippedRadius: CGFloat = 2
    static let blockTextInset: CGFloat = 9
    /// The narrowest a block is drawn, so a five-minute show is still something to click.
    static let minimumBlockWidth: CGFloat = 20
    /// A block narrower than this shows no text: "W…" over "2:…" says nothing. It still takes clicks, and
    /// VoiceOver still reads its show.
    static let minimumTextBlockWidth: CGFloat = 44
    /// The now line's width, and the room it leaves around text it passes behind.
    static let nowLineWidth: CGFloat = 2
    static let nowLineTextGap: CGFloat = 3

    // Fills over the panel's dark glass.
    static let upcomingFill = NSColor(GuideBlockPalette.upcomingFill)
    static let pastFill = NSColor(GuideBlockPalette.pastFill)
    static let onNowFill = NSColor(GuideBlockPalette.onNowFill)
    static let hoverFill = NSColor(GuideBlockPalette.hoverFill)
    static let emptyFill = NSColor.white.withAlphaComponent(0.04)
    static let dashedLine = NSColor.white.withAlphaComponent(0.16)
    static let rowDivider = NSColor.white.withAlphaComponent(0.06)

    // Text.
    static let message = NSColor(hex: 0x98989D)
    static let accent = NSColor(hex: 0x21D0B2)

    /// The text on an accent-filled button: white is only 2:1 on the teal, this is 9.7:1.
    static let onAccent = Color(hex: 0x0B1215)
    static let nowLine = Color(hex: 0xD93036)
    static let nowLineColor = NSColor(hex: 0xD93036)

    // An `NSFont` is immutable, so sharing these between threads is safe; the type has not been marked Sendable.
    nonisolated(unsafe) static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    nonisolated(unsafe) static let timeFont = NSFont.systemFont(ofSize: 11)
    nonisolated(unsafe) static let messageFont = NSFont.systemFont(ofSize: 12)
}

extension NSColor {
    convenience init(_ fill: GuideBlockPalette.Fill) {
        self.init(hex: fill.rgb, alpha: CGFloat(fill.alpha))
    }
}
