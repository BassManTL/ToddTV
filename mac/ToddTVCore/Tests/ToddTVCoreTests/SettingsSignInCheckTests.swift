import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SettingsSignInCheckTests {
    private func account(host: String, base: String = "") -> SourcesSettings.Account {
        SourcesSettings.Account(name: "Test", serverURL: "https://\(host)\(base)", username: "demo user", password: "p&ss word")
    }

    private func check(host: String, reply: XtreamReply, base: String = "") async throws -> XtreamSignInResult {
        try XtreamStub.register(host: host, account: reply)
        return try await XtreamSignInCheck(session: StubURLProtocol.makeSession()).check(account(host: host, base: base))
    }

    // MARK: - Signed in

    @Test func signsInWithOneRequestAndReportsTheAccount() async throws {
        let host = StubURLProtocol.uniqueHost()
        let result = try await check(host: host, reply: .json("""
        {"user_info":{"auth":1,"status":"Active","exp_date":"1798761600","max_connections":"2","active_cons":"0"}}
        """), base: "/base/player_api.php")
        #expect(result == .signedIn(XtreamAccountInfo(
            status: "Active", expiryDate: Date(timeIntervalSince1970: 1_798_761_600), maxConnections: 2)))
        #expect(result.succeeded)
        #expect(result.message == "Signed in.")

        // Only the sign-in call: no categories, no channel list.
        #expect(XtreamStub.actions(host: host) == [nil])
        let request = try #require(StubURLProtocol.requests(host: host).first?.url)
        #expect(request.absoluteString == "https://\(host)/base/player_api.php?username=demo%20user&password=p%26ss%20word")
    }

    @Test func numbersWorkAsWellAsText() async throws {
        let result = try await check(host: StubURLProtocol.uniqueHost(), reply: .json("""
        {"user_info":{"auth":true,"status":"Active","exp_date":1798761600,"max_connections":1}}
        """))
        #expect(result == .signedIn(XtreamAccountInfo(
            status: "Active", expiryDate: Date(timeIntervalSince1970: 1_798_761_600), maxConnections: 1)))
    }

    @Test(arguments: [
        #"{"user_info":{"auth":1}}"#,
        #"{"user_info":{"auth":1,"status":" ","exp_date":null,"max_connections":"0"}}"#,
        #"{"user_info":{"auth":1,"exp_date":"0","max_connections":"unlimited"}}"#,
        #"{"user_info":{"auth":1,"exp_date":"","max_connections":null}}"#,
    ])
    func valuesThatAreMissingOrMeaninglessAreLeftOut(body: String) async throws {
        let result = try await check(host: StubURLProtocol.uniqueHost(), reply: .json(body))
        guard case .signedIn(let info) = result else {
            Issue.record("expected a sign-in, got \(result)")
            return
        }
        #expect(info.expiryDate == nil)
        #expect(info.maxConnections == nil)
        #expect(info.details().allSatisfy { $0.hasPrefix("Status") })
    }

    @Test func detailsReadLikeASentence() {
        let info = XtreamAccountInfo(status: "Active", expiryDate: Date(timeIntervalSince1970: 1_798_761_600), maxConnections: 3)
        let lines = info.details(locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(lines == ["Status: Active", "Expires: January 1, 2027", "Connections: up to 3 at a time"])
        #expect(XtreamAccountInfo(maxConnections: 1).details() == ["Connections: 1 at a time"])
        #expect(XtreamAccountInfo().details().isEmpty)
    }

    // MARK: - Failures use the app's own texts

    @Test(arguments: [
        (XtreamReply.json(#"{"user_info":{"auth":0}}"#), XtreamLoadFailure.credentialsRejected),
        (.json(#"{"user_info":{"auth":1,"status":"Expired"}}"#), .credentialsRejected),
        (.json(#"{"user_info":{"auth":"yes","status":"Banned"}}"#), .credentialsRejected),
        (.status(401), .credentialsRejected),
        (.status(403), .credentialsRejected),
        (.json(#"{"server_info":{}}"#), .serverInvalid),
        (.json("<html>Welcome</html>"), .serverInvalid),
        (.json("[]"), .serverInvalid),
        (.status(500), .connection),
        (.status(404), .connection),
    ])
    func mapsFailures(reply: XtreamReply, reason: XtreamLoadFailure) async throws {
        let result = try await check(host: StubURLProtocol.uniqueHost(), reply: reply)
        #expect(result == .failed(reason))
        #expect(!result.succeeded)
    }

    @Test func failureMessagesAreTheLibrarysStatusTexts() {
        #expect(XtreamSignInResult.failed(.credentialsRejected).message == "Xtream sign-in was rejected.")
        #expect(XtreamSignInResult.failed(.serverInvalid).message == "The Xtream server response was invalid.")
        #expect(XtreamSignInResult.failed(.connection).message == "Could not connect to the Xtream service.")
    }

    @Test func failuresComeWithAdviceAndSuccessDoesNot() {
        #expect(XtreamSignInResult.signedIn(XtreamAccountInfo()).advice == nil)
        #expect(XtreamSignInResult.invalid("x").advice == nil)
        for reason in [XtreamLoadFailure.credentialsRejected, .serverInvalid, .connection] {
            let advice = XtreamSignInResult.failed(reason).advice
            #expect(advice?.hasPrefix("Check the") == true)
        }
    }

    @Test func anUnknownHostCannotConnect() async throws {
        // Nothing registered for this host: the stub fails it like DNS would.
        let result = try await XtreamSignInCheck(session: StubURLProtocol.makeSession())
            .check(account(host: StubURLProtocol.uniqueHost()))
        #expect(result == .failed(.connection))
    }

    @Test func aServerThatNeverAnswersTimesOutAsAConnectionFailure() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let started = Date()
        let result = try await XtreamSignInCheck(session: ScriptedURLProtocol.makeSession(), timeoutSeconds: 0.2)
            .check(account(host: host))
        #expect(result == .failed(.connection))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func redirectsAreNotFollowed() async throws {
        let target = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: target) { _ in .response(body: Data(XtreamStub.account.utf8)) }
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .redirect(to: URL(string: "https://\(target)/player_api.php")!) }
        let result = try await XtreamSignInCheck(session: ScriptedURLProtocol.makeSession()).check(account(host: host))
        #expect(result == .failed(.connection))
        #expect(ScriptedURLProtocol.requests(host: target).isEmpty)
    }

    @Test func theDefaultDeadlineIsShort() {
        #expect(XtreamSignInCheck.defaultTimeoutSeconds == 10)
        #expect(XtreamSignInCheck.defaultTimeoutSeconds < SourceHTTP.timeoutSeconds)
    }

    // MARK: - Nothing sent

    @Test func anInvalidFormSendsNothing() async throws {
        let host = StubURLProtocol.uniqueHost()
        var incomplete = account(host: host)
        incomplete.password = ""
        let result = try await XtreamSignInCheck(session: StubURLProtocol.makeSession()).check(incomplete)
        #expect(result == .invalid(SourcesValidationText.passwordMissing))
        #expect(result.message == SourcesValidationText.passwordMissing)
        #expect(StubURLProtocol.requests(host: host).isEmpty)
    }

    @Test func cancellingTheCheckIsNotAFailure() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let checker = XtreamSignInCheck(session: ScriptedURLProtocol.makeSession())
        let task = Task { try await checker.check(account(host: host)) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
