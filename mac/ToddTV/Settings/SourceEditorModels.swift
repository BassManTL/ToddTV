import Foundation
import Observation
import ToddTVCore

/// The account sheet: a draft of one account, which fields show their message, and the
/// "Check Sign-In" state.
@MainActor
@Observable
final class AccountEditorModel: Identifiable {
    enum Field: Hashable {
        case name
        case server
        case username
        case password
    }

    enum SignInState: Equatable {
        case idle
        case checking
        case finished(XtreamSignInResult)
    }

    let id = UUID()
    /// Adding a new account (the button says Add) rather than editing one (Save).
    let isNew: Bool
    /// What an unnamed account at this place in the list is called.
    let defaultName: String

    var draft: SourcesSettings.Account {
        didSet {
            // A result is about the values it checked; editing them makes it stale.
            if draft.serverURL != oldValue.serverURL || draft.username != oldValue.username
                || draft.password != oldValue.password
            {
                cancelSignInCheck()
                signIn = .idle
            }
        }
    }

    /// Show every field's message, not only the ones the person has left. Set by Save and by
    /// Check Sign-In when the form is incomplete.
    var showsAllMessages = false
    /// Fields the person has typed in and left, so their message can show.
    var visitedFields: Set<Field> = []
    var isPasswordVisible = false
    private(set) var signIn: SignInState = .idle

    @ObservationIgnored private let others: SourcesSettings
    @ObservationIgnored private let signInCheck: XtreamSignInCheck
    @ObservationIgnored private var signInTask: Task<Void, Never>?

    init(account: SourcesSettings.Account, position: Int, isNew: Bool, settings: SourcesSettings, signInCheck: XtreamSignInCheck) {
        draft = account
        self.isNew = isNew
        defaultName = SourcesSettings.Account.defaultLabel(at: position)
        others = settings
        self.signInCheck = signInCheck
    }

    // MARK: - Messages

    /// The message to show under `field` now, if any.
    func message(for field: Field) -> String? {
        guard showsAllMessages || visitedFields.contains(field) else { return nil }
        let validation = draft.formValidation
        switch field {
        case .name: return nil
        case .server: return validation.server ?? duplicateMessage
        case .username: return validation.username
        case .password: return validation.password
        }
    }

    /// "Will use http://provider.example.com:8080", under the server field while it is typed without a scheme
    /// and nothing is wrong with it. The same address is what gets saved.
    var serverNote: String? {
        message(for: .server) == nil ? draft.assumedServerNote : nil
    }

    /// Set when the draft signs in to the same server as another account in the list.
    var duplicateMessage: String? {
        guard let other = others.account(duplicating: draft.assumingScheme),
              let label = others.label(forAccount: other.id) else { return nil }
        return "“\(label)” already signs in to this server with this username."
    }

    /// Marks a field as visited when focus leaves it, so its message appears.
    func leave(_ field: Field) {
        visitedFields.insert(field)
    }

    /// The account to store, tidied and with its server's scheme filled in, or nil (and every message
    /// shown) while it isn't valid.
    func validatedAccount() -> SourcesSettings.Account? {
        guard draft.formValidation.isValid, duplicateMessage == nil else {
            showsAllMessages = true
            return nil
        }
        return draft.assumingScheme.tidied
    }

    // MARK: - Check Sign-In

    var isChecking: Bool { signIn == .checking }

    func checkSignIn() {
        guard draft.formValidation.isValid else {
            showsAllMessages = true
            return
        }
        cancelSignInCheck()
        signIn = .checking
        let account = draft.assumingScheme.tidied
        let check = signInCheck
        signInTask = Task {
            guard let result = try? await check.check(account), !Task.isCancelled else { return }
            signIn = .finished(result)
        }
    }

    func cancelSignInCheck() {
        signInTask?.cancel()
        signInTask = nil
        if signIn == .checking { signIn = .idle }
    }
}

/// The playlist sheet: a draft address and whether its message shows.
@MainActor
@Observable
final class PlaylistEditorModel: Identifiable {
    let id = UUID()
    let isNew: Bool
    var draft: SourcesSettings.Playlist
    var showsMessage = false

    @ObservationIgnored private let others: SourcesSettings

    init(playlist: SourcesSettings.Playlist, isNew: Bool, settings: SourcesSettings) {
        draft = playlist
        self.isNew = isNew
        others = settings
    }

    /// The address's problem, or the duplicate it would make, once the message should show.
    var message: String? {
        guard showsMessage else { return nil }
        if let problem = draft.validationMessage { return problem }
        if others.playlist(duplicating: draft) != nil { return "This playlist is already in your list." }
        return nil
    }

    func validatedPlaylist() -> SourcesSettings.Playlist? {
        showsMessage = true
        return message == nil ? draft.tidied : nil
    }
}
