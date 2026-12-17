import SwiftUI
import ToddTVCore

/// The channel column of the panel: the Channels | Guide switch, the search field, the channel list, and the
/// footer with the count.
struct ChannelColumn: View {
    @Bindable var model: AppModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let library = model.library.library

        VStack(spacing: 0) {
            LibraryModePicker(model: model)
                .padding(.horizontal, 4)

            SearchField(
                text: Binding(get: { model.library.searchText }, set: { model.library.searchText = $0 }),
                isFocused: $isSearchFocused
            ) { model.focusList() }
                .padding(.horizontal, 4)
                .padding(.vertical, 8)

            ZStack(alignment: .top) {
                ChannelTable(
                    rows: library.rows,
                    revision: library.rowsRevision,
                    scrollResetRevision: library.scrollResetRevision,
                    selectedRow: library.selectedRow,
                    playingID: model.player.activeChannel?.id,
                    focusRequest: model.listFocusRequest,
                    subtitle: { [groupNames = model.library.groupNames] in groupNames.label(for: $0.group) },
                    service: model.player.programGuide,
                    now: model.guide.now,
                    isFavorite: { model.library.isFavorite($0) },
                    onToggleFavorite: { model.toggleFavorite(of: $0) },
                    onMove: { model.library.moveSelection(to: $0) },
                    onClick: { model.library.clickChannel($0) },
                    onActivate: { model.library.activateSelection() })

                if library.showsNoResults {
                    Text(ChannelLibrary.noResultsText)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.top, 24)
                        .allowsHitTesting(false)
                }
            }

            Text(model.library.footerText)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
        }
        .padding(.top, 12)
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .frame(width: Theme.Layout.channelColumnWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Channels")
        // Nothing takes the keyboard on its own: ⌘F goes to the search, and a click to the list.
        .defaultFocus($isSearchFocused, false)
        .onChange(of: model.pendingSearchFocus, initial: true) { _, pending in
            guard pending else { return }
            isSearchFocused = true
            model.pendingSearchFocus = false
        }
    }
}

/// The Channels | Guide switch: two segments, the selected one lifted with a lighter fill (the mockup's switch).
/// To VoiceOver and the keyboard it is a segmented picker.
struct LibraryModePicker: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            segment(.channels, title: "Channels", systemImage: "list.bullet")
            segment(.guide, title: "Guide", systemImage: "tablecells")
        }
        .padding(2)
        .background(Theme.fieldFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityRepresentation {
            Picker("Show", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                Text("Channels").tag(LibraryMode.channels)
                Text("Guide").tag(LibraryMode.guide)
            }
            .pickerStyle(.segmented)
        }
    }

    private func segment(_ mode: LibraryMode, title: String, systemImage: String) -> some View {
        let isSelected = model.mode == mode
        return Button { model.setMode(mode) } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(isSelected ? Theme.text : Theme.unselectedSegmentText)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(
                isSelected ? Color.white.opacity(0.18) : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// The search field: a magnifying glass, the text, and a clear button. Down moves into the list, Escape clears.
/// The guide's header uses it too, a little smaller.
struct SearchField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var height: CGFloat = 30
    var cornerRadius: CGFloat = 9
    let onMoveToList: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
            TextField(
                "Search channels", text: $text,
                prompt: Text("Search channels").foregroundStyle(Theme.tertiaryText)
            )
            .textFieldStyle(.plain)
            .focused(isFocused)
            .onSubmit(onMoveToList)
            .onKeyPress(.downArrow) {
                onMoveToList()
                return .handled
            }
            .onKeyPress(.escape) {
                guard !text.isEmpty else { return .ignored }
                text = ""
                return .handled
            }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.tertiaryText)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear search")
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(Theme.fieldFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
