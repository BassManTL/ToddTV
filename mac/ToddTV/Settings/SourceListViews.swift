import SwiftUI

/// A short selectable list of sources inside a settings section. Double-click (or Return) opens
/// a row; the context menu offers Edit and Remove.
struct SourceList<Item: Identifiable, Row: View>: View where Item.ID == UUID {
    let items: [Item]
    @Binding var selection: UUID?
    let rowHeight: CGFloat
    let onOpen: (UUID) -> Void
    let onRemove: (UUID) -> Void
    @ViewBuilder let row: (_ position: Int, _ item: Item) -> Row

    /// Up to this many rows show before the list scrolls.
    private let visibleRows = 5

    var body: some View {
        List(selection: $selection) {
            ForEach(Array(items.enumerated()), id: \.element.id) { position, item in
                row(position, item)
                    .frame(minHeight: rowHeight)
                    .tag(item.id)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first {
                Button("Edit…") { onOpen(id) }
                Button("Remove…", role: .destructive) { onRemove(id) }
            }
        } primaryAction: { ids in
            if let id = ids.first { onOpen(id) }
        }
        .frame(height: CGFloat(min(max(items.count, 1), visibleRows)) * (rowHeight + 8) + 8)
    }
}

/// One source: an icon, a title and an optional second line.
struct SourceRow: View {
    let systemImage: String
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The + − bar under a list, with Edit… on the right.
struct ListButtonBar: View {
    let addHelp: String
    let removeHelp: String
    let editHelp: String
    let canEdit: Bool
    let onAdd: () -> Void
    let onRemove: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onAdd) {
                Image(systemName: "plus").frame(width: 20, height: 18)
            }
            .help(addHelp)
            .accessibilityLabel(addHelp)
            Button(action: onRemove) {
                Image(systemName: "minus").frame(width: 20, height: 18)
            }
            .disabled(!canEdit)
            .help(removeHelp)
            .accessibilityLabel(removeHelp)
            Spacer()
            Button("Edit…", action: onEdit)
                .disabled(!canEdit)
                .help(editHelp)
        }
        .buttonStyle(.borderless)
    }
}

/// A section footer, aligned with the section's leading edge like System Settings' footers.
struct SectionFooter: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
