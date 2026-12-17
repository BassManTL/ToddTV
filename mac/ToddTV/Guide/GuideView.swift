import SwiftUI
import ToddTVCore

/// The TV Guide: what the panel shows in Guide mode (`Mashup.dc.html`). A header with the date control and the
/// search, the time ruler, a row of shows for each channel with the now line across them, and below them the
/// strip for the selected show, with a small live picture of what is playing.
struct GuideView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            GuideHeader(model: model)
            GuideGrid(model: model)
                .padding(.top, 10)
            GuideDetailStrip(model: model)
        }
        .padding(.top, 12)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("TV Guide")
    }
}

/// The Channels | Guide switch, the date control with Earlier and Later, the Now button, and the search.
/// The search is the channel list's: the grid shows the same filtered channels.
private struct GuideHeader: View {
    @Bindable var model: AppModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            LibraryModePicker(model: model).frame(width: 200)
            DateControl(guide: model.guide)
            Button { model.guide.jumpToNow() } label: {
                Text("Now")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: GuideStyle.controlHeight)
                    .background(Theme.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 8)
            .help("Show what is on now")
            Spacer(minLength: 0)
            SearchField(
                text: Binding(get: { model.library.searchText }, set: { model.library.searchText = $0 }),
                isFocused: $isSearchFocused, height: GuideStyle.controlHeight, cornerRadius: 8
            ) { model.focusList() }
                .frame(width: 200)
        }
        .frame(height: GuideStyle.headerHeight)
        .defaultFocus($isSearchFocused, false)
        .onChange(of: model.pendingSearchFocus, initial: true) { _, pending in
            guard pending else { return }
            isSearchFocused = true
            model.pendingSearchFocus = false
        }
    }
}

/// "‹ Today · Sat, Dec 12 ›": Earlier and Later page the window by three hours.
private struct DateControl: View {
    let guide: GuideModel

    var body: some View {
        HStack(spacing: 0) {
            pager("chevron.left", label: "Earlier", help: "Three hours earlier") { guide.earlier() }
            Text(guide.dayLabel)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.updatesFrequently)
            pager("chevron.right", label: "Later", help: "Three hours later") { guide.later() }
        }
        .background(Theme.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func pager(_ symbol: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: GuideStyle.controlHeight, height: GuideStyle.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 8)
        .accessibilityLabel(label)
        .help(help)
    }
}

/// The ruler, and under it the rows with the now line across both.
private struct GuideGrid: View {
    let model: AppModel

    var body: some View {
        let guide = model.guide
        let library = model.library.library

        GeometryReader { proxy in
            let timelineWidth = max(proxy.size.width - GuideStyle.channelCellWidth, 1)

            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    GuideRuler(guide: guide, timelineWidth: timelineWidth)
                    ZStack(alignment: .top) {
                        GuideTable(
                            rows: library.rows,
                            revision: library.rowsRevision,
                            scrollResetRevision: library.scrollResetRevision,
                            window: guide.window,
                            now: guide.now,
                            service: model.player.programGuide,
                            selection: guide.selection,
                            reveal: guide.reveal,
                            focusRequest: model.listFocusRequest,
                            onSelect: { guide.select($0, $1) },
                            onWatch: { model.watch($0, $1) })

                        if library.showsNoResults {
                            Text(ChannelLibrary.noResultsText)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.secondaryText)
                                .padding(.top, 24)
                                .allowsHitTesting(false)
                        }
                    }
                }

                if let fraction = guide.window.fraction(of: guide.now) {
                    NowLine(
                        x: GuideStyle.channelCellWidth + fraction * timelineWidth,
                        text: guide.text.nowPillText(at: guide.now))
                }
            }
        }
    }
}

/// The red line at the current time across the ruler, and its time pill. Each row draws the line on down
/// (`GuideTimelineView`), behind the text it crosses.
private struct NowLine: View {
    let x: CGFloat
    let text: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(GuideStyle.nowLine)
                .frame(width: GuideStyle.nowLineWidth, height: GuideStyle.rulerHeight)
                .offset(x: (x - GuideStyle.nowLineWidth / 2).rounded())
            // A zero-size anchor at the line, with the pill centred on it.
            Color.clear
                .frame(width: 0, height: 0)
                .overlay {
                    Text(text)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(GuideStyle.nowLine, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .fixedSize()
                        .accessibilityLabel("Current time, \(text)")
                }
                .offset(x: x, y: 6 + 8)
        }
        .allowsHitTesting(false)
    }
}
