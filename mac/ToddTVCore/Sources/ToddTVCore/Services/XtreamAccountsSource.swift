import Foundation
import os

/// Thrown when no Xtream account produced channels. `accountCount` is 0 for an empty list.
/// Port of `XtreamAccountsLoadException`.
public struct XtreamAccountsLoadError: Error, Sendable, Equatable {
    public let accountCount: Int

    public init(accountCount: Int) {
        self.accountCount = accountCount
    }
}

/// Port of `XtreamAccountsSource`: loads several Xtream accounts into one list. A failed account
/// does not hide the others. At most four loads run at once, and the channels come back in
/// account order.
public final class XtreamAccountsSource: PlaylistSource {
    private let profiles: [XtreamAccountProfile]
    private let session: URLSession
    private let successfulCount = OSAllocatedUnfairLock(initialState: 0)

    public init(profiles: [XtreamAccountProfile], session: URLSession = URLSession(configuration: .ephemeral)) {
        self.profiles = profiles
        self.session = session
    }

    public var accountCount: Int { profiles.count }

    /// How many accounts produced channels in the last `load()`.
    public var successfulAccountCount: Int { successfulCount.withLock { $0 } }

    public func load() async throws -> [Channel] {
        let profiles = profiles
        let session = session
        if profiles.isEmpty { throw XtreamAccountsLoadError(accountCount: 0) }

        let results = try await LimitedConcurrency.run(count: profiles.count, limit: 4) { index in
            try await Self.loadOne(XtreamAccountSource(profile: profiles[index], session: session))
        }
        try Task.checkCancellation()

        let successful = results.compactMap { $0 }
        successfulCount.withLock { $0 = successful.count }
        if successful.isEmpty { throw XtreamAccountsLoadError(accountCount: profiles.count) }
        return successful.flatMap { $0 }
    }

    /// A failing account is nil. Only the caller's own cancellation escapes.
    private static func loadOne(_ source: XtreamAccountSource) async throws -> [Channel]? {
        do {
            return try await source.load()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return nil
        }
    }
}

/// Port of `XtreamAccountSource`: one profile, with the profile's label in front of every group
/// (`Label — Group`) so same-named groups from different providers stay apart.
final class XtreamAccountSource: PlaylistSource {
    private let profile: XtreamAccountProfile
    private let session: URLSession

    init(profile: XtreamAccountProfile, session: URLSession) {
        self.profile = profile
        self.session = session
    }

    func load() async throws -> [Channel] {
        let channels = try await XtreamCodesSource(credentials: profile.credentials, session: session).load()
        let prefix = profile.label.replacingOccurrences(of: ";", with: " ").trimmed
        return channels.map { channel in
            var prefixed = channel
            prefixed.group = "\(prefix) — \(channel.group.replacingOccurrences(of: ";", with: " "))"
            return prefixed
        }
    }
}
