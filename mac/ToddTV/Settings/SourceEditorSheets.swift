import SwiftUI
import ToddTVCore

/// Add or edit one IPTV account: name, server, username and password, with inline messages and
/// "Check Sign-In".
struct AccountEditorSheet: View {
    @Bindable var editor: AccountEditorModel
    let onSave: (SourcesSettings.Account) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: AccountEditorModel.Field?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    FieldRow(title: "Name", message: editor.message(for: .name)) {
                        TextField("Name", text: $editor.draft.name, prompt: Text(editor.defaultName))
                            .focused($focus, equals: .name)
                    }
                    FieldRow(title: "Server", message: editor.message(for: .server), note: editor.serverNote) {
                        TextField("Server", text: $editor.draft.serverURL, prompt: Text("https://provider.example.com"))
                            .textContentType(.URL)
                            .focused($focus, equals: .server)
                    }
                    FieldRow(title: "Username", message: editor.message(for: .username)) {
                        TextField("Username", text: $editor.draft.username)
                            .textContentType(.username)
                            .focused($focus, equals: .username)
                    }
                    FieldRow(title: "Password", message: editor.message(for: .password)) {
                        PasswordField(text: $editor.draft.password, isVisible: $editor.isPasswordVisible, focus: $focus)
                    }
                } header: {
                    Text(editor.isNew ? "Add IPTV Account" : "Edit IPTV Account")
                } footer: {
                    SectionFooter("Use the server address, username and password your provider gave you for Xtream Codes apps.")
                }

                Section {
                    SignInCheckRow(editor: editor)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editor.isNew ? "Add" : "Save") {
                    guard let account = editor.validatedAccount() else { return }
                    onSave(account)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if editor.isNew { focus = .name } }
        .onChange(of: focus) { previous, _ in
            if let previous { editor.leave(previous) }
        }
        .onDisappear { editor.cancelSignInCheck() }
    }
}

/// "Check Sign-In", the spinner while it runs, and what came back.
private struct SignInCheckRow: View {
    let editor: AccountEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Check Sign-In", action: editor.checkSignIn)
                    .disabled(editor.isChecking)
                if editor.isChecking {
                    ProgressView()
                        .controlSize(.small)
                    Text("Signing in…")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if case .finished(let result) = editor.signIn {
                SignInResultView(result: result)
            }
        }
    }
}

private struct SignInResultView: View {
    let result: XtreamSignInResult

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label {
                Text(result.message)
                    .fontWeight(.medium)
            } icon: {
                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(result.succeeded ? .green : .red)
            }
            Group {
                if case .signedIn(let info) = result {
                    ForEach(info.details(), id: \.self) { Text($0) }
                }
                if let advice = result.advice {
                    Text(advice)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 24)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Add or edit one playlist address.
struct PlaylistEditorSheet: View {
    @Bindable var editor: PlaylistEditorModel
    let onSave: (SourcesSettings.Playlist) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    FieldRow(title: "Address", message: editor.message) {
                        TextField(
                            "Address", text: $editor.draft.url, prompt: Text("https://example.com/playlist.m3u"))
                            .textContentType(.URL)
                            .focused($isFocused)
                    }
                } header: {
                    Text(editor.isNew ? "Add Playlist" : "Edit Playlist")
                } footer: {
                    SectionFooter("The http or https address of an M3U playlist.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editor.isNew ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { isFocused = true }
    }

    private func save() {
        guard let playlist = editor.validatedPlaylist() else { return }
        onSave(playlist)
        dismiss()
    }
}

/// A labelled form row whose control can show a message underneath.
private struct FieldRow<Control: View>: View {
    let title: String
    let message: String?
    /// A hint in the secondary colour, shown when there is no message.
    var note: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        LabeledContent {
            VStack(alignment: .leading, spacing: 4) {
                control()
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Grouped forms align values to the trailing edge; these are editable fields and
            // messages, which read better from the leading edge.
            .multilineTextAlignment(.leading)
            .frame(width: 300, alignment: .leading)
        } label: {
            Text(title)
        }
    }
}

/// A password field with a show/hide button. Hidden by default.
private struct PasswordField: View {
    @Binding var text: String
    @Binding var isVisible: Bool
    var focus: FocusState<AccountEditorModel.Field?>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if isVisible {
                    TextField("Password", text: $text)
                } else {
                    SecureField("Password", text: $text)
                }
            }
            .textContentType(.password)
            .focused(focus, equals: .password)
            Button {
                isVisible.toggle()
            } label: {
                Image(systemName: isVisible ? "eye.slash" : "eye")
                    .frame(width: 20)
            }
            .buttonStyle(.borderless)
            .help(isVisible ? "Hide password" : "Show password")
            .accessibilityLabel(isVisible ? "Hide password" : "Show password")
        }
    }
}
