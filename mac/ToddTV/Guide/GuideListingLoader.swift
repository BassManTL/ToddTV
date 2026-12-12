import Foundation
import ToddTVCore

/// Asks the program guide for the channels a list or grid is showing, and only those: it starts a load for each
/// visible channel, cancels the load of a channel that scrolls away, and tells its owner when a load finished so
/// the row can be drawn again. Reading what is already known never waits (`cached(for:)`).
///
/// The service shares loads and caps Xtream requests at two at a time, in the order they were asked for, so a
/// load that has not started when its caller is cancelled leaves the line and costs the provider nothing.
/// Loads for channels that just came into view therefore wait for the view to hold still for `settleDelay`:
/// a fast flick through thousands of rows asks for nothing, while leaving a row cancels its load at once.
///
/// The owner (a table's coordinator) calls this on the main actor only.
@MainActor
final class GuideListingLoader {
    /// How long the visible rows must stay the same before loads start for them.
    static let settleDelay = Duration.milliseconds(120)

    private struct Load {
        /// Tells a finished load from the one that replaced it after it was cancelled.
        let token: Int
        let task: Task<Void, Never>
    }

    private(set) var service: ProgramGuideService?
    private var loads: [UUID: Load] = [:]
    private var nextToken = 0
    /// When each channel's listings were last asked for, so scrolling back does not ask again within the
    /// service's own refresh interval.
    private var askedAt: [UUID: Date] = [:]
    private var visible: [Channel] = []
    private var settle: Task<Void, Never>?
    private let onLoaded: (Channel) -> Void

    /// - Parameter onLoaded: called on the main actor after a load for `channel` finished, so its listings may
    ///   have changed.
    init(onLoaded: @escaping (Channel) -> Void) {
        self.onLoaded = onLoaded
    }

    /// Follows the service of the loaded catalog. A new service has none of the old one's loads or listings.
    func use(_ newService: ProgramGuideService?) {
        guard newService !== service else { return }
        cancelAll()
        askedAt = [:]
        service = newService
        requestVisible(now: Date())
    }

    /// What the service last finished loading for `channel`, or `nil` while it has not: the row is loading.
    func cached(for channel: Channel) -> [ProgramListing]? {
        service?.cachedListings(for: channel)
    }

    /// The channels on screen now. Loads for channels no longer in view are cancelled at once; loads for the new
    /// ones start when the view settles (`immediately` starts them now).
    func setVisible(_ channels: [Channel], immediately: Bool = false, now: Date = Date()) {
        visible = channels
        let wanted = Set(channels.lazy.filter { $0.guide != nil }.map(\.id))
        for (id, load) in loads where !wanted.contains(id) {
            load.task.cancel()
            loads[id] = nil
            askedAt[id] = nil
        }
        settle?.cancel()
        settle = nil
        if immediately {
            requestVisible(now: now)
            return
        }
        settle = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.requestVisible(now: Date())
        }
    }

    /// Asks again for every visible channel whose listings are older than the refresh interval (the clock tick).
    func refreshVisible(now: Date) {
        requestVisible(now: now)
    }

    func cancelAll() {
        settle?.cancel()
        settle = nil
        for load in loads.values { load.task.cancel() }
        loads = [:]
        askedAt = [:]
    }

    private func requestVisible(now: Date) {
        guard let service else { return }
        for channel in visible where channel.guide != nil && loads[channel.id] == nil {
            if let asked = askedAt[channel.id], cached(for: channel) != nil,
               now.timeIntervalSince(asked) < ProgramGuideTiming.refetchInterval { continue }
            askedAt[channel.id] = now
            nextToken += 1
            let token = nextToken
            // The wait is off the main actor; only the redraw comes back to it. A cancelled load throws and
            // ends here: whoever cancelled it has already forgotten it.
            let task = Task { @concurrent [weak self] in
                guard (try? await service.listings(for: channel)) != nil, !Task.isCancelled else { return }
                await self?.finish(channel, token: token, service: service)
            }
            loads[channel.id] = Load(token: token, task: task)
        }
    }

    private func finish(_ channel: Channel, token: Int, service finished: ProgramGuideService) {
        guard finished === service else { return }
        if loads[channel.id]?.token == token { loads[channel.id] = nil }
        onLoaded(channel)
    }
}
