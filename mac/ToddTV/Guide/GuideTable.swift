import AppKit
import SwiftUI
import ToddTVCore

/// The guide grid's rows, drawn by an `NSTableView` for the same reason the channel list is: a catalog of 30,000
/// channels needs rows that are reused, with no SwiftUI view per channel. Each row is a sticky channel cell and
/// a timeline drawn by hand (`GuideTimelineView`).
///
/// The model owns the selection, and the table reports what the user does: a click on a show (`onSelect`), a
/// double click or Return (`onWatch`). The arrow keys work out the next show here, where the rows' listings
/// are, and report it the same way. Listings are loaded only for the rows on screen (`GuideListingLoader`).
struct GuideTable: NSViewRepresentable {
    /// The rows, as one snapshot, as in the channel list.
    let rows: ChannelRows
    let revision: Int
    let scrollResetRevision: Int
    let window: GuideScheduleWindow
    let now: Date
    let service: ProgramGuideService?
    let selection: GuideModel.Selection?
    let reveal: GuideModel.Reveal?
    /// Counts up to ask for the keyboard.
    let focusRequest: Int
    let onSelect: (Channel, ProgramListing) -> Void
    let onWatch: (Channel, ProgramListing) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = GuideTableView()
        let column = NSTableColumn(identifier: Coordinator.columnIdentifier)
        column.minWidth = 20
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = GuideStyle.rowHeight
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.setAccessibilityLabel("TV guide")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let scrollView = GuideScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.table = table
        context.coordinator.observeScrolling(of: scrollView.contentView)
        scrollView.onTile = { [weak coordinator = context.coordinator] in coordinator?.visibleRowsChanged(immediately: false) }
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let table = coordinator.table else { return }

        table.onMove = { [weak coordinator] direction in coordinator?.move(direction) }
        table.onWatch = { [weak coordinator] in coordinator?.watchSelection() }

        let isNewTable = coordinator.shownRevision == nil
        var needsRefresh = false
        var didReload = false

        // The service may have been replaced by a newly loaded catalog.
        coordinator.loader.use(service)

        if coordinator.shownRevision != revision || table.numberOfRows != rows.count {
            coordinator.shownRevision = revision
            table.reloadData()
            didReload = true
        }
        if coordinator.shownScrollResetRevision != scrollResetRevision {
            coordinator.shownScrollResetRevision = scrollResetRevision
            if rows.count > 0 { table.scrollRowToVisible(0) }
        }

        if coordinator.shownWindow != window || coordinator.shownNow != now {
            coordinator.shownWindow = window
            coordinator.shownNow = now
            needsRefresh = true
        }
        coordinator.selectionArrived()
        if coordinator.shownSelection != selection {
            coordinator.shownSelection = selection
            needsRefresh = true
        }
        // A reload already drew every row on screen from the new values.
        if needsRefresh && !didReload { coordinator.refreshVisibleCells() }

        if let reveal, coordinator.shownRevealID != reveal.id {
            coordinator.shownRevealID = reveal.id
            coordinator.scrollToCenter(channelID: reveal.channelID)
        } else if isNewTable, let selection {
            coordinator.scrollToCenter(channelID: selection.channel.id)
        }

        coordinator.visibleRowsChanged(immediately: isNewTable || didReload || needsRefresh)

        if coordinator.shownFocusRequest != focusRequest {
            coordinator.shownFocusRequest = focusRequest
            table.window?.makeFirstResponder(table)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static let columnIdentifier = NSUserInterfaceItemIdentifier("guide")

        var parent: GuideTable
        weak var table: GuideTableView?
        var shownRevision: Int?
        var shownScrollResetRevision: Int?
        var shownWindow: GuideScheduleWindow?
        var shownNow: Date?
        var shownSelection: GuideModel.Selection?
        var shownRevealID: Int?
        /// What the table selected since SwiftUI last handed it the model's selection. Keys can come faster than
        /// SwiftUI updates the table, and the next arrow must start from the show the last one chose.
        private var pendingSelection: GuideModel.Selection?
        var currentSelection: GuideModel.Selection? { pendingSelection ?? parent.selection }

        func select(_ channel: Channel, _ listing: ProgramListing) {
            pendingSelection = GuideModel.Selection(channel: channel, listing: listing)
            parent.onSelect(channel, listing)
        }

        func selectionArrived() { pendingSelection = nil }
        var shownFocusRequest: Int?

        private(set) var loader: GuideListingLoader!
        private var scrollObserver: NSObjectProtocol?
        private var lastVisible: Range<Int>?
        /// The time a vertical move keeps, as a fraction of the window (`GuideNavigation.anchor`).
        private var anchor: Double?
        /// The row the selection was last found on, checked before searching all rows for it.
        private var selectionRowHint: Int?
        private let text = GuideScheduleText()

        init(_ parent: GuideTable) {
            self.parent = parent
            super.init()
            loader = GuideListingLoader { [weak self] channel in self?.listingsLoaded(for: channel) }
        }

        func tearDown() {
            loader.cancelAll()
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            scrollObserver = nil
        }

        func observeScrolling(of clipView: NSClipView) {
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibleRowsChanged(immediately: false) }
            }
        }

        // MARK: Data source

        func numberOfRows(in tableView: NSTableView) -> Int { parent.rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            tableView.makeView(withIdentifier: GuideRowView.identifier, owner: nil) as? GuideRowView ?? GuideRowView()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < parent.rows.count else { return nil }
            let cell = tableView.makeView(withIdentifier: GuideCellView.identifier, owner: nil) as? GuideCellView
                ?? GuideCellView()
            configure(cell, channel: parent.rows[row])
            return cell
        }

        private func configure(_ cell: GuideCellView, channel: Channel) {
            let state = GuideRowState(channel: channel, loaded: loader.cached(for: channel))
            let display = GuideTimelineView.Display(
                content: GuideRowContent(state: state, window: parent.window, now: parent.now),
                window: parent.window, now: parent.now, text: text,
                selectedListing: parent.selection?.channel.id == channel.id ? parent.selection?.listing : nil)
            cell.configure(channel: channel, display: display)
            cell.timeline.onSelect = { [weak self] block in self?.clicked(channel, block) }
            cell.timeline.onWatch = { [weak self] block in self?.parent.onWatch(channel, block.listing) }
        }

        // MARK: Refreshing what is on screen

        /// Draws the rows on screen again: the window, the clock or the selection changed, or listings arrived.
        func refreshVisibleCells() {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                guard row < parent.rows.count, let cell = rowView.view(atColumn: 0) as? GuideCellView else { return }
                configure(cell, channel: parent.rows[row])
            }
        }

        private func listingsLoaded(for channel: Channel) {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                guard row < parent.rows.count, parent.rows[row].id == channel.id,
                      let cell = rowView.view(atColumn: 0) as? GuideCellView else { return }
                configure(cell, channel: channel)
            }
        }

        /// The rows on screen changed (a scroll, a reload, a resize): load listings for exactly those.
        func visibleRowsChanged(immediately: Bool) {
            guard let table else { return }
            let range = table.rows(in: table.visibleRect)
            let rows = range.length > 0
                ? max(range.location, 0)..<min(range.location + range.length, parent.rows.count) : 0..<0
            guard immediately || rows != lastVisible else { return }
            lastVisible = rows
            loader.setVisible(rows.map { parent.rows[$0] }, immediately: immediately)
        }

        // MARK: Scrolling

        /// Scrolls so `channelID`'s row is in the middle of the grid (or as near as the ends allow).
        func scrollToCenter(channelID: UUID) {
            guard let table, let scroll = table.enclosingScrollView, let row = row(of: channelID) else { return }
            let rect = table.rect(ofRow: row)
            let clip = scroll.contentView
            let maxY = max(table.bounds.height - clip.bounds.height, 0)
            let y = min(max(rect.midY - clip.bounds.height / 2, 0), maxY)
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
        }

        /// The row showing the channel: the hint first, since the selection rarely moves far.
        private func row(of channelID: UUID) -> Int? {
            let rows = parent.rows
            if let hint = selectionRowHint, hint < rows.count, rows[hint].id == channelID { return hint }
            var found: Int?
            for row in 0..<rows.count where rows[row].id == channelID {
                found = row
                break
            }
            selectionRowHint = found
            return found
        }

        // MARK: Selecting

        /// A click: the show is selected, and the time of its left edge is the one up and down will keep.
        private func clicked(_ channel: Channel, _ block: GuideRowBlock) {
            anchor = GuideNavigation.anchor(of: block)
            select(channel, block.listing)
        }

        func watchSelection() {
            guard let selection = currentSelection else { return }
            parent.onWatch(selection.channel, selection.listing)
        }

        private func blocks(ofRow row: Int) -> [GuideRowBlock] {
            let channel = parent.rows[row]
            let state = GuideRowState(channel: channel, loaded: loader.cached(for: channel))
            return GuideRowContent(state: state, window: parent.window, now: parent.now).blocks
        }

        /// An arrow key. With nothing selected it selects the show on now (or the first) in the first row on screen.
        func move(_ direction: GuideMove) {
            guard let table, parent.rows.count > 0 else { return }
            guard let selection = currentSelection, let row = row(of: selection.channel.id) else {
                selectFirstVisibleShow(in: table)
                return
            }
            switch direction {
            case .left, .right:
                let toward: GuideNavigation.Direction = direction == .left ? .left : .right
                guard let next = GuideNavigation.neighbor(in: blocks(ofRow: row), of: selection.listing, toward: toward) else { return }
                anchor = GuideNavigation.anchor(of: next)
                select(selection.channel, next.listing)
            case .up, .down:
                let current = blocks(ofRow: row).first { $0.listing == selection.listing }
                let keep = anchor ?? current.map(GuideNavigation.anchor(of:)) ?? 0
                guard let target = GuideNavigation.row(
                    from: row, step: direction == .down ? 1 : -1, count: parent.rows.count,
                    hasBlocks: { !blocks(ofRow: $0).isEmpty }),
                      let next = GuideNavigation.block(in: blocks(ofRow: target), at: keep)
                else { return }
                anchor = keep
                selectionRowHint = target
                table.scrollRowToVisible(target)
                select(parent.rows[target], next.listing)
            }
        }

        private func selectFirstVisibleShow(in table: NSTableView) {
            let range = table.rows(in: table.visibleRect)
            guard range.length > 0 else { return }
            let first = max(range.location, 0)
            guard let row = GuideNavigation.row(
                from: first - 1, step: 1, count: min(range.location + range.length, parent.rows.count),
                hasBlocks: { !self.blocks(ofRow: $0).isEmpty })
            else { return }
            let blocks = self.blocks(ofRow: row)
            let holdsNow = parent.window.contains(parent.now)
            guard let block = blocks.first(where: { $0.displayState(now: parent.now, windowHoldsNow: holdsNow) == .onNow })
                ?? blocks.first
            else { return }
            anchor = GuideNavigation.anchor(of: block)
            selectionRowHint = row
            select(parent.rows[row], block.listing)
        }
    }
}

/// An arrow key in the grid.
enum GuideMove {
    case left, right, up, down
}

/// The table: takes the arrow keys and Return, and never selects a row itself (a show is what is selected).
final class GuideTableView: NSTableView {
    var onMove: ((GuideMove) -> Void)?
    var onWatch: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Like the channel list, the grid takes the keyboard when it appears, so the arrow keys work at once; a
    /// text field that already has it (the search) keeps it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !(window.firstResponder is NSText) else { return }
            window.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        // A press on the empty part of a row: take the keyboard, and select nothing.
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        guard plain else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 123: onMove?(.left)
        case 124: onMove?(.right)
        case 125: onMove?(.down)
        case 126: onMove?(.up)
        case 36, 76: onWatch?()   // Return and the keypad's Enter
        default: super.keyDown(with: event)
        }
    }
}

/// Keeps the single column as wide as the visible area, so the timeline's width follows the window.
final class GuideScrollView: NSScrollView {
    /// The view was laid out again (it was resized, or it just got its size): the rows on screen may have changed.
    var onTile: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func tile() {
        super.tile()
        (documentView as? NSTableView)?.sizeLastColumnToFit()
        onTile?()
    }
}
