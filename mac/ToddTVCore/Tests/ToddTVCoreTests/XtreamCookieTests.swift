import Foundation
import Testing
@testable import ToddTVCore

/// Windows makes a new HTTP handler for every Xtream API call and every guide request, so a cookie a
/// server sets is never sent again. The Mac shares one `URLSession`, so those requests must not handle
/// cookies, or two accounts on one server would share a session cookie.
@Suite struct XtreamCookieTests {
    /// A real Xtream-like server on loopback that sets a cookie naming the account on every answer.
    private func cookieServer() async throws -> LocalUpstreamServer {
        try await LocalUpstreamServer { request in
            let user = URLComponents(string: request.path)?.queryItems?.first { $0.name == "username" }?.value ?? "none"
            let headers = ["Content-Type": "application/json", "Set-Cookie": "session=\(user); Path=/"]
            let action = URLComponents(string: request.path)?.queryItems?.first { $0.name == "action" }?.value
            let body: String
            switch action {
            case nil: body = #"{"user_info":{"auth":1}}"#
            case "get_live_categories": body = #"[{"category_id":"1","category_name":"News"}]"#
            case "get_live_streams": body = #"[{"name":"A","stream_id":7,"category_id":"1"}]"#
            case "get_short_epg": body = #"{"epg_listings":[]}"#
            default: body = "{}"
            }
            return .response(headers: headers, body: Data(body.utf8))
        }
    }

    private func credentials(_ server: LocalUpstreamServer, user: String) throws -> XtreamCredentials {
        try #require(XtreamCredentials.make(serverURL: server.url("/").absoluteString, username: user, password: "pw-\(user)"))
    }

    /// The session the app uses: ephemeral, which keeps cookies in memory for its lifetime.
    private func appSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }

    @Test func twoAccountsOnOneServerNeverSendEachOthersCookie() async throws {
        let server = try await cookieServer()
        defer { server.stop() }
        let session = appSession()
        let first = XtreamCodesSource(credentials: try credentials(server, user: "alice"), session: session)
        let second = XtreamCodesSource(credentials: try credentials(server, user: "bob"), session: session)

        #expect(try await first.load().count == 1)
        #expect(try await second.load().count == 1)

        #expect(server.requests.count == 6)
        for request in server.requests {
            #expect(request.headers["cookie"] == nil, "\(request.headers["cookie"] ?? "")")
        }
    }

    @Test func aSignInCheckSendsNoCookieFromAnEarlierOne() async throws {
        let server = try await cookieServer()
        defer { server.stop() }
        let check = XtreamSignInCheck(session: appSession())
        for user in ["alice", "bob"] {
            let account = SourcesSettings.Account(
                name: user, serverURL: server.url("/").absoluteString, username: user, password: "pw-\(user)")
            guard case .signedIn = try await check.check(account) else {
                Issue.record("\(user) did not sign in")
                continue
            }
        }
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.headers["cookie"] == nil })
    }

    @Test func guideRequestsSendNoCookieFromAnEarlierOne() async throws {
        let server = try await cookieServer()
        defer { server.stop() }
        let session = appSession()
        let limits = GuideDownloadLimits(maxContentLength: 1 << 20, maxPlainBytes: 1 << 20, maxGzipBytes: nil)
        for user in ["alice", "bob"] {
            let url = server.url("/player_api.php?username=\(user)&password=pw&action=get_short_epg&stream_id=7&limit=6")
            _ = try await GuideDownload.fetch(session: session, url: url, limits: limits, destination: nil)
        }
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.headers["cookie"] == nil })
    }

    /// The server really does set the cookie, and a session that handles cookies sends it back: without
    /// this, the tests above could pass for the wrong reason.
    @Test func theServerCookieIsSentBackWhenCookiesAreHandled() async throws {
        let server = try await cookieServer()
        defer { server.stop() }
        let session = appSession()
        for _ in 0..<2 {
            _ = try await session.data(from: server.url("/player_api.php?username=alice&password=pw"))
        }
        #expect(server.requests.last?.headers["cookie"] == "session=alice")
    }
}
