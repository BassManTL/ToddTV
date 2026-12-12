import AppKit
import SwiftUI
import ToddTVCore

/// The six slot labels over the timeline, after a gap as wide as the channel cell. The first label and any that
/// starts a new day keep their AM or PM, and a new day's also names the date. A label the now pill would cover
/// is left out while it does.
struct GuideRuler: View {
    let guide: GuideModel
    let timelineWidth: CGFloat

    var body: some View {
        let labels = guide.text.slotLabels(for: guide.window)
        let slotWidth = timelineWidth / CGFloat(GuideScheduleWindow.slotCount)
        let pill = guide.window.fraction(of: guide.now).map { CGFloat($0) * timelineWidth }

        HStack(spacing: 0) {
            Color.clear.frame(width: GuideStyle.channelCellWidth)
            ForEach(Array(labels.enumerated()), id: \.element.id) { index, label in
                let text = label.text
                SlotLabel(text: text, hasDate: label.dateText != nil && index > 0, dateText: label.dateText ?? "")
                    .frame(width: slotWidth, alignment: .leading)
                    .opacity(Self.isCovered(slotX: CGFloat(index) * slotWidth, text: text, bySlotPill: pill) ? 0 : 1)
            }
        }
        .frame(height: GuideStyle.rulerHeight)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Times")
    }

    /// Whether the now pill (about 34 pt wide, centred on the line) would sit over this label's text.
    private static func isCovered(slotX: CGFloat, text: String, bySlotPill pill: CGFloat?) -> Bool {
        guard let pill else { return false }
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width
        let labelStart = slotX + 6
        return labelStart - 2 < pill + 19 && labelStart + width + 2 > pill - 19
    }
}

private struct SlotLabel: View {
    let text: String
    let hasDate: Bool
    let dateText: String

    var body: some View {
        HStack(spacing: 6) {
            Text(text).fontWeight(.semibold)
            if hasDate { Text(dateText) }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
        .padding(.leading, 6)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .leading) { Color.white.opacity(0.06).frame(width: 1) }
    }
}
