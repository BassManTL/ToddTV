import SwiftUI
import ToddTVCore
import UniformTypeIdentifiers

/// The app's Settings window (ToddTV > Settings…, ⌘,). One tab for now: Sources.
///
/// Use it as the content of the app's `Settings` scene:
///
///     Settings {
///         SettingsView(onSourcesChanged: { /* reload the channels */ })
///     }
struct SettingsView: View {
    @State private var sources: SourcesSettingsModel

    /// - Parameters:
    ///   - fileURL: the `xtream.json` to edit; the app's real one unless a DEBUG run says otherwise.
    ///   - onSourcesChanged: runs on the main actor shortly after the sources were saved.
    init(fileURL: URL = SourcesSettingsModel.defaultFileURL, onSourcesChanged: @escaping @MainActor () -> Void = {}) {
        // A one-time seed: SwiftUI keeps the first model for as long as the window's view lives and
        // ignores later ones. Creating the model is cheap; it reads the file when the tab appears.
        _sources = State(initialValue: SourcesSettingsModel(fileURL: fileURL, onSourcesChanged: onSourcesChanged))
    }

    /// For previews and test harnesses that set the model up themselves.
    init(model: SourcesSettingsModel) {
        _sources = State(initialValue: model)
    }

    var body: some View {
        TabView {
            SourcesSettingsTab(model: sources)
                .tabItem { Label("Sources", systemImage: "antenna.radiowaves.left.and.right") }
        }
        .frame(width: 600)
    }
}

/// Settings > Sources: the IPTV accounts and playlists the app loads, saved as `xtream.json`.
struct SourcesSettingsTab: View {
    @Bindable var model: SourcesSettingsModel
    @State private var isDropTargeted = false

    var body: some View {
        Form {
            if let notice = SourcesLoadNotice(
                problems: model.loadProblems, fileName: model.fileURL.lastPathComponent,
                backupName: model.backupURL?.lastPathComponent, isSaved: model.hasSaved)
            {
                LoadProblemsSection(notice: notice)
            }
            if let saveError = model.saveError {
                Section {
                    Label(saveError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            if model.settings.isEmpty {
                Section {
                    FirstRunView(onAddAccount: model.addAccount, onImport: { model.isChoosingImportFile = true })
                }
            }
            AccountsSection(model: model)
            PlaylistsSection(model: model)
            FileSection(model: model)
        }
        .formStyle(.grouped)
        // The Settings window takes the minimum height; this fits the first-run card and five rows.
        .frame(minHeight: 660)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.importDropped(urls)
        } isTargeted: { isDropTargeted = $0 }
        .onAppear { model.load() }
        .sheet(item: $model.accountEditor) { editor in
            AccountEditorSheet(editor: editor, onSave: model.commit)
        }
        .sheet(item: $model.playlistEditor) { editor in
            PlaylistEditorSheet(editor: editor, onSave: model.commit)
        }
        .confirmationDialog(
            removalTitle, isPresented: isAskingToRemove, titleVisibility: .visible, presenting: model.pendingRemoval
        ) { removal in
            Button("Remove", role: .destructive) { model.confirmRemoval(removal) }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal.kind == .account
                ? "ToddTV will stop loading this provider's channels."
                : "ToddTV will stop loading this playlist's channels.")
        }
        .fileImporter(isPresented: $model.isChoosingImportFile, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { model.importFile(at: url) }
        }
        .alert(
            model.importSummary?.title ?? "", isPresented: isShowingImportSummary, presenting: model.importSummary
        ) { _ in
            Button("OK") {}
        } message: { summary in
            Text(summary.message)
        }
    }

    private var removalTitle: String {
        guard let removal = model.pendingRemoval else { return "" }
        return removal.kind == .account ? "Remove “\(removal.title)”?" : "Remove this playlist?"
    }

    private var isAskingToRemove: Binding<Bool> {
        Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } })
    }

    private var isShowingImportSummary: Binding<Bool> {
        Binding(get: { model.importSummary != nil }, set: { if !$0 { model.importSummary = nil } })
    }
}

// MARK: - Sections

/// No accounts and no playlists: say what that means and offer the two ways in.
private struct FirstRunView: View {
    let onAddAccount: () -> Void
    let onImport: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Add your IPTV provider to see its channels. Until then ToddTV shows the free IPTV-org English list.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Account…", action: onAddAccount)
                    .buttonStyle(.borderedProminent)
                Button("Import xtream.json…", action: onImport)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

private struct LoadProblemsSection: View {
    let notice: SourcesLoadNotice

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label(notice.headline, systemImage: notice.isResolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.headline)
                    .symbolRenderingMode(.multicolor)
                ForEach(notice.lines.indices, id: \.self) { index in
                    Text("• \(notice.lines[index])")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(notice.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AccountsSection: View {
    let model: SourcesSettingsModel
    @State private var selection: SourcesSettings.Account.ID?

    var body: some View {
        Section {
            if !model.settings.accounts.isEmpty {
                SourceList(
                    items: model.settings.accounts, selection: $selection, rowHeight: 36,
                    onOpen: model.editAccount, onRemove: model.requestRemoval(ofAccount:)
                ) { position, account in
                    SourceRow(
                        systemImage: "person.crop.circle",
                        title: account.label(at: position),
                        subtitle: account.serverURL)
                }
            }
            ListButtonBar(
                addHelp: "Add an IPTV account", removeHelp: "Remove the selected account", editHelp: "Edit the selected account",
                canEdit: selection != nil,
                onAdd: model.addAccount,
                onRemove: { if let selection { model.requestRemoval(ofAccount: selection) } },
                onEdit: { if let selection { model.editAccount(selection) } })
        } header: {
            Text("IPTV Accounts")
        } footer: {
            SectionFooter(model.settings.accounts.isEmpty
                ? "Xtream Codes accounts from your provider."
                : "Xtream Codes accounts from your provider. Double-click one to change it.")
        }
        .onChange(of: model.settings.accounts.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }
}

private struct PlaylistsSection: View {
    let model: SourcesSettingsModel
    @State private var selection: SourcesSettings.Playlist.ID?

    var body: some View {
        Section {
            if !model.settings.playlists.isEmpty {
                SourceList(
                    items: model.settings.playlists, selection: $selection, rowHeight: 22,
                    onOpen: model.editPlaylist, onRemove: model.requestRemoval(ofPlaylist:)
                ) { _, playlist in
                    SourceRow(systemImage: "list.bullet.rectangle", title: playlist.url, subtitle: nil)
                }
            }
            ListButtonBar(
                addHelp: "Add a playlist address", removeHelp: "Remove the selected playlist", editHelp: "Edit the selected playlist",
                canEdit: selection != nil,
                onAdd: model.addPlaylist,
                onRemove: { if let selection { model.requestRemoval(ofPlaylist: selection) } },
                onEdit: { if let selection { model.editPlaylist(selection) } })
        } header: {
            Text("Playlists")
        } footer: {
            SectionFooter("M3U playlist addresses (http or https). They load alongside your accounts.")
        }
        .onChange(of: model.settings.playlists.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }
}

private struct FileSection: View {
    let model: SourcesSettingsModel

    var body: some View {
        Section {
            LabeledContent {
                Button("Import xtream.json…") { model.isChoosingImportFile = true }
            } label: {
                Text("Import")
                Text("Add the sources from another xtream.json, such as the Windows app's. You can also drop the file here.")
            }
            LabeledContent {
                Button("Show in Finder", action: model.showInFinder)
            } label: {
                Text("Settings file")
                Text(model.displayPath)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }
}
