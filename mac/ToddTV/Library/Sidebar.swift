import SwiftUI
import ToddTVCore

/// The Library column of the panel (`nav` in the mockup): All Channels and Favorites, then the catalog's name
/// with its groups, and the catalog's status line at the bottom. One selection runs through all of it.
struct Sidebar: View {
    let model: LibraryModel

    var body: some View {
        let selection = model.sidebarSelection
        let summary = model.summary
        let groupNames = model.groupNames

        VStack(alignment: .leading, spacing: 0) {
            SidebarHeading(title: "Library")
            SidebarRow(
                title: "All Channels", count: summary.allCount, systemImage: "tv", iconStyle: Theme.accent,
                isSelected: selection == .allChannels, rowHeight: 30
            ) { model.sidebarSelection = .allChannels }
            SidebarRow(
                title: "Favorites", count: summary.favoritesCount, systemImage: "star", iconStyle: Theme.accent,
                isSelected: selection == .favorites, rowHeight: 30
            ) { model.sidebarSelection = .favorites }

            SidebarHeading(title: model.sourceName ?? "Groups").padding(.top, 16)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(summary.groups) { group in
                        SidebarRow(
                            title: groupNames.name(of: group.name), count: group.count, systemImage: "text.alignleft",
                            iconStyle: Theme.secondaryText, isSelected: selection == .group(group.name), rowHeight: 28
                        ) { model.sidebarSelection = .group(group.name) }
                    }
                }
            }
            .scrollIndicators(.automatic)
            .accessibilityLabel("Groups")

            SourceFooter(model: model)
        }
        .padding(.top, 12)
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .frame(width: Theme.Layout.sidebarWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library")
    }
}

private struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.tertiaryText)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of the sidebar: an icon, a name and a count. The selected row is tinted with the accent.
private struct SidebarRow: View {
    let title: String
    let count: Int
    let systemImage: String
    let iconStyle: Color
    let isSelected: Bool
    let rowHeight: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(iconStyle)
                    .frame(width: 16)
                Text(title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(count.formatted())
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Theme.selectedSecondaryText : Theme.secondaryText)
            }
            .padding(.horizontal, 8)
            .frame(height: rowHeight)
            .background(
                isSelected ? Theme.accent.opacity(0.2) : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .hoverHighlight(cornerRadius: 7, isActive: !isSelected)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count.formatted())")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The catalog's status line with a dot: green once loaded, a spinner while loading, red when nothing loaded.
/// While no `xtream.json` exists, only the public list is loaded, and a button below invites the person to
/// add their own provider in Settings. With sources in place the status line has a small gear for Settings.
private struct SourceFooter: View {
    let model: LibraryModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                indicator
                Text(model.sourceStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !model.invitesToAddProvider, model.hasLoadedOnce {
                    SettingsGearButton { openSettings() }
                }
            }
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Catalog status")
            .accessibilityValue(model.sourceStatus)

            // As wide as the rows above, so the label fits the 200 pt column.
            if model.invitesToAddProvider {
                AddProviderButton { openSettings() }
            }
        }
        .padding(.top, 9)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }

    @ViewBuilder
    private var indicator: some View {
        switch model.loadPhase {
        case .loading:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.8)
                .frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
        case .loaded:
            Circle().fill(Theme.positive).frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
        case .failed:
            Circle().fill(Theme.negative).frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
        }
    }
}

/// "Add your IPTV provider…": opens Settings > Sources.
private struct AddProviderButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text("Add your IPTV provider…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Theme.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .hoverHighlight(cornerRadius: 7)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open Settings to add the server, username and password your provider gave you")
        .accessibilityLabel("Add your IPTV provider")
        .accessibilityHint("Opens Settings")
    }
}

/// A small gear beside the status line: Settings, for the person who already has sources.
private struct SettingsGearButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 20, height: 18)
                .hoverHighlight(cornerRadius: 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Settings…")
        .accessibilityLabel("Settings")
    }
}
