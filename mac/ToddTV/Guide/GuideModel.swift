import Foundation
import Observation
import ToddTVCore

/// The guide grid's state: which three hours it shows, what time it is, and which show is selected.
///
/// The window changes only when the user pages it (Earlier, Later, Now), so the grid does not move under the
/// viewer as time passes; the clock moves the now line instead. The listings themselves are not kept here: each
/// table asks the program guide service for the rows it shows (`GuideListingLoader`).
@MainActor
@Observable
final class GuideModel {
    /// A show picked in the grid: its channel is kept whole so the detail strip does not need the row.
    struct Selection: Equatable {
        let channel: Channel
        let listing: ProgramListing
    }

    /// A request to scroll the grid to a channel's row. `id` changes with every request, so asking for the same
    /// channel twice scrolls twice.
    struct Reveal: Equatable {
        let id: Int
        let channelID: UUID
    }

    private(set) var window: GuideScheduleWindow
    /// The clock, moved on the guide tick; the now line, block states and "Starts in" texts follow it.
    private(set) var now: Date
    private(set) var selection: Selection?
    private(set) var reveal: Reveal?

    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var revealCount = 0
    @ObservationIgnored private var pendingSelection: Task<Void, Never>?
    /// The channel whose listings `pendingSelection` waits for.
    @ObservationIgnored private var pendingChannel: Channel?

    init(now: Date = Date()) {
        self.now = now
        window = GuideScheduleWindow(now: now)
    }

    var text: GuideScheduleText { GuideScheduleText() }

    /// The date control: "Today · Sat, Dec 12".
    var dayLabel: String { text.dayLabel(for: window, now: now) }

    /// The window the Now button returns to is the one on screen.
    var isShowingNow: Bool { window == GuideScheduleWindow(now: now) }

    // MARK: - Clock

    /// Moves the clock every `ProgramGuideTiming.tickInterval` seconds (the guide tick) for the life of the app.
    func startClock() {
        guard clock == nil else { return }
        // The waiting is off the main actor; only the tick comes back to it.
        clock = Task { @concurrent [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ProgramGuideTiming.tickInterval))
                guard !Task.isCancelled else { return }
                await self?.tick()
            }
        }
    }

    func stopClock() {
        clock?.cancel()
        clock = nil
        cancelPendingSelection()
    }

    func tick() {
        now = Date()
    }

    // MARK: - Paging

    func earlier() { window = window.earlier() }

    func later() { window = window.later() }

    /// The Now button: the window around now, with the clock brought up to date.
    func jumpToNow() {
        now = Date()
        window = GuideScheduleWindow(now: now)
    }

    /// The Guide was opened. The clock is brought up to date, and a window that no longer holds now (the guide
    /// was left on a later page, or open for hours) goes back to the one around now.
    func opened() {
        now = Date()
        if !window.contains(now) { window = GuideScheduleWindow(now: now) }
    }

    // MARK: - Selection

    func select(_ channel: Channel, _ listing: ProgramListing) {
        cancelPendingSelection()
        selection = Selection(channel: channel, listing: listing)
    }

    func clearSelection() {
        cancelPendingSelection()
        selection = nil
    }

    /// Scrolls the grid to `channel`'s row and selects the show it has on now (or its first show in the window,
    /// when nothing is on). The listings may not be loaded yet: the selection then follows when they arrive.
    func reveal(_ channel: Channel, service: ProgramGuideService?) {
        revealCount += 1
        reveal = Reveal(id: revealCount, channelID: channel.id)
        selection = nil
        selectDefault(of: channel, service: service)
    }

    /// A reloaded catalog made every channel anew (new ids). The selected show follows its channel into the new
    /// catalog, where `counterpart` finds it, or is cleared when the channel is gone; a selection still waiting
    /// for listings asks the new service instead. Without this, the strip's Watch button would play nothing.
    func catalogReloaded(service: ProgramGuideService?, counterpart: (Channel) -> Channel?) {
        if let waiting = pendingChannel {
            cancelPendingSelection()
            if let channel = counterpart(waiting) { selectDefault(of: channel, service: service) }
        }
        guard let current = selection else { return }
        if let channel = counterpart(current.channel) {
            selection = Selection(channel: channel, listing: current.listing)
        } else {
            clearSelection()
        }
    }

    /// Selects `channel`'s show on now, from listings already loaded or once `service` has them.
    private func selectDefault(of channel: Channel, service: ProgramGuideService?) {
        cancelPendingSelection()
        guard let service else { return }
        if let listings = service.cachedListings(for: channel) {
            selectDefault(of: channel, in: listings)
            return
        }
        pendingChannel = channel
        pendingSelection = Task { @concurrent [weak self] in
            guard let listings = try? await service.listings(for: channel), !Task.isCancelled else { return }
            await self?.pendingListingsArrived(listings, for: channel)
        }
    }

    /// The listings a selection waited for. A request that was cancelled or replaced while they came is ignored.
    private func pendingListingsArrived(_ listings: [ProgramListing], for channel: Channel) {
        guard pendingChannel?.id == channel.id else { return }
        pendingSelection = nil
        pendingChannel = nil
        selectDefault(of: channel, in: listings)
    }

    private func cancelPendingSelection() {
        pendingSelection?.cancel()
        pendingSelection = nil
        pendingChannel = nil
    }

    private func selectDefault(of channel: Channel, in listings: [ProgramListing]) {
        guard let listing = GuideDefaultSelection.listing(in: listings, window: window, now: now) else { return }
        selection = Selection(channel: channel, listing: listing)
    }

    /// The detail strip's words for the selected show, as of the clock.
    var selectionDetails: GuideShowDetails? {
        selection.map { text.details(of: $0.listing, channelName: $0.channel.name, now: now) }
    }
}
