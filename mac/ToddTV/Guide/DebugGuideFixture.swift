#if DEBUG
import Foundation
import os
import ToddTVCore

/// A catalog and a program guide made up at launch, for screenshots and for timing the grid on a big catalog,
/// with no files and no network (`ToddTVDebugFixture`, in `DebugLaunch`). Debug builds only.
///
/// The guide's times are relative to the moment each request is answered, so the show on now is always one that
/// started a little while ago. The data comes from a `URLProtocol` on a host that does not exist, which the
/// guide service reaches through the session `DebugLaunch.guideSession` gives it, so the requests go through the
/// real code: one XMLTV file for a small catalog, and `get_short_epg` answers (a few shows each, after a short
/// delay, two at a time) for a big one.
///
/// What the channels do, by number:
/// - every 9th, from the 5th, has no guide at all ("No guide info for this channel");
/// - every 9th, from the 8th, has a guide whose shows all come hours later ("No listings for this time");
/// - every 17th, from the 6th, has a guide that answers with nothing (also "No guide info");
/// - the rest have shows round the clock, some cut off by the window's edges, and a few of 10 minutes.
enum DebugGuideFixture {
    static let host = "guide.fixture.invalid"

    private static let started = OSAllocatedUnfairLock(initialState: 0)
    /// How many requests the "provider" has been asked, which is every one the service let through its queue.
    static var requestsStarted: Int { started.withLock { $0 } }
    fileprivate static func noteRequest() { started.withLock { $0 += 1 } }

    /// What `small` makes: one channel for each name below.
    static var smallCount: Int { names.count }
    /// What `big` makes: the size of the largest Xtream catalogs.
    static let bigCount = 30_000

    private static let names = [
        "00s Replay", "1KZN TV", "2GB", "3ABN Canada", "3ABN English", "3ABN International", "3ABN Kids",
        "3ABN Praise Him Music", "3AW", "3HD", "3 Stones TV", "3TV", "3.16 Channel", "A&E Classics", "ABC News Live",
        "Action Movies Now", "Animal Planet Pets", "Antenna Cartoons", "Arirang World", "BBC World News",
        "Bloomberg Business", "Cartoon Cove", "CBS Sports HQ", "Comedy Central Classics", "Court TV Live", "CNA Asia",
        "DW English", "Docu Planet", "Fashion One", "Food Network East", "France 24 English", "Fuel Sports",
        "Game Show Central", "Golf Channel Plus", "History Vault", "Kids Zone", "Local Now", "Movie Marathon",
        "Music Box", "NASA TV", "Newsmax Live", "Outdoor Life", "PBS Kids", "Pop Hits TV", "Retro Rewind",
        "Reuters Live", "Sci-Fi Central", "Sky News", "Stingray Classica", "Surf Channel", "TED Talks Live",
        "Travel XP", "Vevo Pop", "Weather Nation", "Xtreme Sports",
    ]
    private static let groups = [
        "Animation", "Business", "Classic", "Comedy", "Documentary", "Entertainment", "Kids", "Movies", "Music",
        "News", "Religious", "Sports",
    ]
    private static let titles = [
        "Midday News", "Weather & Traffic", "Community Hour", "Late Night Mix", "Classic Movie", "Health for Life",
        "Evening Worship", "Story Time", "Drive with Ben", "Throwback Countdown", "The Morning Show",
        "Cooking with Friends", "Match of the Day", "Documentary Hour", "Kids Cartoon Block", "Talk Back",
        "Prime Time Movie", "Gospel Hour", "World Report", "Music Videos Live", "Game Night", "Nature Walk",
        "Business Today", "Bedtime Stories",
    ]
    /// Lengths of the shows in a channel's day, in minutes; the channel's number picks where it starts.
    private static let lengths = [60, 30, 90, 45, 60, 120, 30, 60]

    private enum Behavior {
        case noGuide, emptyGuide, lateGuide, normal

        init(index: Int) {
            switch index {
            case _ where index % 9 == 4: self = .noGuide
            case _ where index % 17 == 5: self = .emptyGuide
            case _ where index % 9 == 7: self = .lateGuide
            default: self = .normal
            }
        }
    }

    private static let endpoint = XtreamProgramGuideEndpoint(
        serverURL: URL(string: "http://\(host)/")!, username: "fixture", password: "fixture")

    /// The channels: XMLTV-guided for a small catalog, Xtream-style for a big one.
    static func channels(count: Int) -> [Channel] {
        let useXMLTV = count <= 5_000
        let guideURL = URL(string: "http://\(host)/guide.xml")!
        let stream = DebugLaunch.fixtureStream
        return (0..<count).map { index in
            let name = index < names.count ? names[index] : "Channel \(String(format: "%05d", index))"
            let group = groups[(index * 5 + 3) % groups.count]
                + (index % 6 == 0 ? ";" + groups[(index * 7) % groups.count] : "")
            let route: ProgramGuideRoute?
            if Behavior(index: index) == .noGuide {
                route = nil
            } else if useXMLTV {
                route = .xmlTV(channelID: "ch\(index)", sourceURLs: [guideURL])
            } else {
                route = .xtream(endpoint: endpoint, streamID: String(index), channelID: nil)
            }
            return Channel(
                name: name, group: group, streamURL: stream ?? URL(string: "http://127.0.0.1:9/live/\(index).m3u8")!,
                guide: route)
        }
    }

    /// A session whose requests to `host` are answered here.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DebugGuideProtocol.self]
        return URLSession(configuration: configuration)
    }

    // MARK: Answers

    struct Answer {
        let body: Data
        let contentType: String
        /// How long the "provider" takes.
        let delay: TimeInterval
    }

    static func answer(to url: URL, now: Date) -> Answer? {
        guard url.host == host else { return nil }
        if url.path == "/guide.xml" {
            return Answer(body: Data(xmltv(count: smallCount, now: now).utf8), contentType: "application/xml", delay: 0.15)
        }
        if url.path == "/player_api.php", let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           query.first(where: { $0.name == "action" })?.value == "get_short_epg",
           let id = query.first(where: { $0.name == "stream_id" })?.value.flatMap(Int.init) {
            return Answer(body: shortGuide(index: id, now: now), contentType: "application/json", delay: 0.08 + Double(id % 7) * 0.02)
        }
        return nil
    }

    /// The shows of channel `index` from `from` for `hours` hours, in the order they follow each other.
    private static func shows(index: Int, from: Date, hours: Int) -> [(title: String, start: Date, stop: Date)] {
        var result: [(String, Date, Date)] = []
        var cursor = from
        let end = from.addingTimeInterval(Double(hours) * 3600)
        var step = index % lengths.count
        var n = 0
        while cursor < end {
            let isShort = index % 5 == 0 && n % 3 == 2
            let minutes = isShort ? 10 : lengths[step % lengths.count]
            let title = isShort ? "Weather Update" : titles[(index * 3 + n) % titles.count]
            let stop = cursor.addingTimeInterval(Double(minutes) * 60)
            result.append((title, cursor, stop))
            cursor = stop
            step += 1
            n += 1
        }
        return result
    }

    private static func minuteFloor(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    private static func xmltv(count: Int, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss ZZZ"
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }

        let base = minuteFloor(now)
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<tv generator-info-name=\"ToddTV debug fixture\">"]
        for index in 0..<count {
            lines.append("<channel id=\"ch\(index)\"><display-name>\(escape(names[index]))</display-name></channel>")
        }
        for index in 0..<count {
            let first: Date
            switch Behavior(index: index) {
            case .noGuide, .emptyGuide: continue
            case .lateGuide: first = base.addingTimeInterval(4 * 3600)
            case .normal: first = base.addingTimeInterval(-3 * 3600 - Double((index * 7) % 40) * 60)
            }
            for show in shows(index: index, from: first, hours: Behavior(index: index) == .lateGuide ? 8 : 18) {
                lines.append(
                    "<programme start=\"\(formatter.string(from: show.start))\" stop=\"\(formatter.string(from: show.stop))\" channel=\"ch\(index)\"><title>\(escape(show.title))</title></programme>")
            }
        }
        lines.append("</tv>")
        return lines.joined(separator: "\n")
    }

    /// A `get_short_epg` answer: the show on now and the next few.
    private static func shortGuide(index: Int, now: Date) -> Data {
        let base = minuteFloor(now)
        var listings: [[String: String]] = []
        switch Behavior(index: index) {
        case .noGuide, .emptyGuide:
            break
        case .lateGuide:
            listings = shows(index: index, from: base.addingTimeInterval(4 * 3600), hours: 6).prefix(5).map(listing)
        case .normal:
            let started = Double((index * 13) % 50 + 5) * 60
            listings = shows(index: index, from: base.addingTimeInterval(-started), hours: 8).prefix(6).map(listing)
        }
        return (try? JSONSerialization.data(withJSONObject: ["epg_listings": listings])) ?? Data()
    }

    private static func listing(_ show: (title: String, start: Date, stop: Date)) -> [String: String] {
        [
            "title": show.title,
            "start_timestamp": String(Int(show.start.timeIntervalSince1970)),
            "stop_timestamp": String(Int(show.stop.timeIntervalSince1970)),
        ]
    }
}

/// Answers the fixture's requests, each after its delay, and stops waiting when the request is cancelled.
final class DebugGuideProtocol: URLProtocol, @unchecked Sendable {
    private let pending = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == DebugGuideFixture.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        DebugGuideFixture.noteRequest()
        guard let url = request.url, let answer = DebugGuideFixture.answer(to: url, now: Date()) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        // The task holds the protocol until it has answered or been cancelled by `stopLoading`.
        let work = Task { @concurrent in
            try? await Task.sleep(for: .seconds(answer.delay + DebugLaunch.fixtureDelay))
            guard !Task.isCancelled, let client = self.client else { return }
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": answer.contentType, "Content-Length": String(answer.body.count)])!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: answer.body)
            client.urlProtocolDidFinishLoading(self)
        }
        pending.withLock { $0 = work }
    }

    override func stopLoading() {
        pending.withLock { $0?.cancel() }
    }
}
#endif
