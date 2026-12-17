import AppKit
import SwiftUI
import ToddTVCore

/// The channel list, drawn by an `NSTableView`.
///
/// A table view is used rather than a SwiftUI `List` because the channel list needs events a `List` doesn't give
/// (a click on a row plays it, the arrow keys move without playing, Return plays, and the model can clear the
/// selection with no event), and because it reuses its rows, so a catalog of 30,000 channels scrolls and
/// reloads as cheaply as one of 30. Each row is an AppKit view: no SwiftUI view is made per channel.
///
/// The model owns the selection. The table reports what the *user* does (`onMove`, `onClick`, `onActivate`) and
/// mirrors `selectedRow` back; changes it makes itself while mirroring are not reported.
struct ChannelTable: NSViewRepresentable {
    /// The rows, as one snapshot: a row number the table reads or reports refers to what it is showing even
    /// while the library changes underneath.
    let rows: ChannelRows
    /// Changes whenever the rows change; the table reloads.
    let revision: Int
    /// Changes when the list should scroll back to the top.
    let scrollResetRevision: Int
    let selectedRow: Int?
    /// The channel the player is on: its row is tinted with the accent.
    let playingID: UUID?
    /// Counts up to ask for the keyboard.
    let focusRequest: Int
    /// The second line of a row when the guide has nothing on now for it.
    let subtitle: (Channel) -> String
    /// The program guide of the loaded catalog: a row whose channel has a show on now says "Now · <show>".
    let service: ProgramGuideService?
    /// The guide clock; the second lines follow it.
    let now: Date
    /// Whether a channel is a favorite, for its context menu.
    let isFavorite: (Channel) -> Bool
    /// The context menu's "Add to Favorites" or "Remove from Favorites" on a row.
    let onToggleFavorite: (Channel) -> Void
    /// The arrow keys moved the selection (nil: nothing is selected now).
    let onMove: (Channel?) -> Void
    /// The mouse went down on a row.
    let onClick: (Channel) -> Void
    /// Return or Enter.
    let onActivate: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = ChannelTableView()
        let column = NSTableColumn(identifier: Coordinator.columnIdentifier)
        column.minWidth = 20
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Theme.Layout.channelRowHeight
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        // The search box is the way to find a channel.
        table.allowsTypeSelect = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.setAccessibilityLabel("Channels")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let scrollView = ChannelScrollView()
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
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let table = coordinator.table else { return }

        table.onClickRow = { [weak coordinator] row in coordinator?.clicked(row: row) }
        table.onActivate = onActivate
        table.contextMenuProvider = { [weak coordinator] row in coordinator?.contextMenu(forRow: row) }

        // Whatever happens to the table in here is the model's doing, not the user's.
        coordinator.isSyncing = true
        defer { coordinator.isSyncing = false }

        // A list that was just created (the panel came back after full screen) starts at the top, so bring the
        // selected row into view instead of leaving it somewhere off screen.
        let isNewList = coordinator.shownRevision == nil
        // The service may have been replaced by a newly loaded catalog; rows read what it has cached.
        coordinator.loader.use(service)
        var didReload = false
        if coordinator.shownRevision != revision || table.numberOfRows != rows.count {
            coordinator.shownRevision = revision
            table.reloadData()
            didReload = true
        }
        if coordinator.shownScrollResetRevision != scrollResetRevision {
            coordinator.shownScrollResetRevision = scrollResetRevision
            if rows.count > 0 { table.scrollRowToVisible(0) }
        }

        let wanted = selectedRow.flatMap { $0 >= 0 && $0 < rows.count ? $0 : nil }
        if table.selectedRow != (wanted ?? -1) {
            if let wanted {
                table.selectRowIndexes(IndexSet(integer: wanted), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
        }
        if isNewList, let wanted { table.scrollRowToVisible(wanted) }

        coordinator.setPlaying(playingID)

        // The clock moved: "Now · <show>" may have changed, and listings older than the refresh interval are asked for again.
        if coordinator.shownNow != now {
            coordinator.shownNow = now
            if !didReload { coordinator.refreshSubtitles() }
            coordinator.loader.refreshVisible(now: now)
        }
        coordinator.visibleRowsChanged(immediately: isNewList || didReload)

        if coordinator.shownFocusRequest != focusRequest {
            let isFirst = coordinator.shownFocusRequest == nil
            coordinator.shownFocusRequest = focusRequest
            if !isFirst { table.window?.makeFirstResponder(table) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        static let columnIdentifier = NSUserInterfaceItemIdentifier("channel")

        var parent: ChannelTable
        weak var table: ChannelTableView?
        /// True while `updateNSView` changes the table, so the delegate stays quiet.
        var isSyncing = false
        var shownRevision: Int?
        var shownScrollResetRevision: Int?
        var shownFocusRequest: Int?
        var shownNow: Date?
        private var playingID: UUID?
        private(set) var loader: GuideListingLoader!
        private var scrollObserver: NSObjectProtocol?
        private var lastVisible: Range<Int>?

        init(_ parent: ChannelTable) {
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

        // MARK: Second line

        /// "Now · <show>" when the guide has a show on now for the channel, otherwise the row's usual second line.
        /// It reads only what is cached, so a row never waits.
        private func subtitle(for channel: Channel) -> String {
            if let listings = loader.cached(for: channel),
               let now = GuideScheduleText.channelSubtitle(listings: listings, now: parent.now) {
                return now
            }
            return parent.subtitle(channel)
        }

        /// Listings arrived for `channel`: its row, if it is on screen, says what is on.
        private func listingsLoaded(for channel: Channel) {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                guard row < parent.rows.count, parent.rows[row].id == channel.id,
                      let cell = rowView.view(atColumn: 0) as? ChannelCellView else { return }
                cell.setSubtitle(subtitle(for: channel))
            }
        }

        /// The clock moved: the rows on screen read the guide again.
        func refreshSubtitles() {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                guard row < parent.rows.count, let cell = rowView.view(atColumn: 0) as? ChannelCellView else { return }
                cell.setSubtitle(subtitle(for: parent.rows[row]))
            }
        }

        /// The rows on screen changed (a scroll, a reload, a resize): ask the guide about exactly those channels.
        func visibleRowsChanged(immediately: Bool) {
            guard let table else { return }
            let range = table.rows(in: table.visibleRect)
            let rows = range.length > 0
                ? max(range.location, 0)..<min(range.location + range.length, parent.rows.count) : 0..<0
            guard immediately || rows != lastVisible else { return }
            lastVisible = rows
            loader.setVisible(rows.map { parent.rows[$0] }, immediately: immediately, now: parent.now)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = tableView.makeView(withIdentifier: ChannelRowView.identifier, owner: nil) as? ChannelRowView
                ?? ChannelRowView()
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < parent.rows.count else { return nil }
            let cell = tableView.makeView(withIdentifier: ChannelCellView.identifier, owner: nil) as? ChannelCellView
                ?? ChannelCellView()
            let channel = parent.rows[row]
            let isPlaying = channel.id == playingID
            cell.configure(channel: channel, subtitle: subtitle(for: channel), isPlaying: isPlaying)
            (tableView.rowView(atRow: row, makeIfNecessary: false) as? ChannelRowView)?.isPlaying = isPlaying
            return cell
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            guard let rowView = rowView as? ChannelRowView, row < parent.rows.count else { return }
            rowView.isPlaying = parent.rows[row].id == playingID
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let table else { return }
            let row = table.selectedRow
            parent.onMove(row >= 0 && row < parent.rows.count ? parent.rows[row] : nil)
        }

        // MARK: Context menu

        /// The row the open context menu is for, lightly marked so it is clear which channel the menu acts on.
        private var contextRow: Int? {
            didSet {
                guard contextRow != oldValue, let table else { return }
                for row in [oldValue, contextRow].compactMap({ $0 }) {
                    (table.rowView(atRow: row, makeIfNecessary: false) as? ChannelRowView)?.isContextTarget = row == contextRow
                }
            }
        }

        /// A menu with one item, for the channel on `row`: Add to Favorites, or Remove from Favorites.
        func contextMenu(forRow row: Int) -> NSMenu? {
            guard row >= 0, row < parent.rows.count else { return nil }
            let channel = parent.rows[row]
            let isFavorite = parent.isFavorite(channel)
            let item = NSMenuItem(
                title: isFavorite ? "Remove from Favorites" : "Add to Favorites",
                action: #selector(toggleFavoriteFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuChannel(channel)
            item.image = NSImage(systemSymbolName: isFavorite ? "star.slash" : "star", accessibilityDescription: nil)
            let menu = NSMenu()
            menu.delegate = self
            menu.addItem(item)
            contextRow = row
            return menu
        }

        @objc private func toggleFavoriteFromMenu(_ sender: NSMenuItem) {
            guard let target = sender.representedObject as? MenuChannel else { return }
            parent.onToggleFavorite(target.channel)
        }

        func menuDidClose(_ menu: NSMenu) {
            contextRow = nil
        }

        func clicked(row: Int) {
            guard row >= 0, row < parent.rows.count else { return }
            parent.onClick(parent.rows[row])
        }

        /// The player moved to another channel: retint the rows on screen.
        func setPlaying(_ id: UUID?) {
            guard id != playingID else { return }
            playingID = id
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                guard let rowView = rowView as? ChannelRowView, row < parent.rows.count else { return }
                let isPlaying = parent.rows[row].id == id
                rowView.isPlaying = isPlaying
                (rowView.view(atColumn: 0) as? ChannelCellView)?.isPlaying = isPlaying
            }
        }
    }
}

/// A channel carried by a menu item.
final class MenuChannel: NSObject {
    let channel: Channel
    init(_ channel: Channel) { self.channel = channel }
}

/// The table: reports a press on a row and the Enter key, and ignores presses on the empty space below the rows.
final class ChannelTableView: NSTableView {
    var onClickRow: ((Int) -> Void)?
    var onActivate: (() -> Void)?
    /// The context menu for a row; no menu for the empty space below the rows.
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? contextMenuProvider?(row) : nil
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// The window that has had its first responder settled, so that later table appearances (back from the
    /// guide, say) leave the keyboard where the user put it.
    private static weak var settledWindow: NSWindow?

    /// A window gives the keyboard to its first text field when it opens, and the search field is that, so the
    /// first letters typed would go into the search. The list takes it instead: the arrow keys work at once, and
    /// ⌘F or a click still goes to the search.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, Self.settledWindow !== window else { return }
        Self.settledWindow = window
        window.initialFirstResponder = self
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, window.firstResponder is NSText else { return }
            window.makeFirstResponder(self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else {
            window?.makeFirstResponder(self)
            return
        }
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain { onClickRow?(row) }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // 36 is Return, 76 is the keypad's Enter.
        if let onActivate, event.keyCode == 36 || event.keyCode == 76 {
            onActivate()
            return
        }
        super.keyDown(with: event)
    }
}

/// Keeps the single column as wide as the visible area, so rows truncate instead of scrolling sideways.
final class ChannelScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }

    override func tile() {
        super.tile()
        (documentView as? NSTableView)?.sizeLastColumnToFit()
    }
}

/// A row's background: tinted with the accent while the channel plays, lighter while it is the selected row, with
/// a thin accent outline when the list has the keyboard.
final class ChannelRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("ChannelRow")
    private static let cornerRadius: CGFloat = 9

    var isPlaying = false {
        didSet { if isPlaying != oldValue { needsDisplay = true } }
    }

    /// The row a context menu is open on.
    var isContextTarget = false {
        didSet { if isContextTarget != oldValue { needsDisplay = true } }
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    override var isEmphasized: Bool {
        didSet { if isEmphasized != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isContextTarget = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isPlaying || isSelected || isContextTarget else { return }
        let accent = NSColor(hex: 0x21D0B2)
        let fill: NSColor
        switch (isPlaying, isSelected) {
        case (true, true): fill = accent.withAlphaComponent(0.26)
        case (true, false): fill = accent.withAlphaComponent(0.16)
        default: fill = NSColor.white.withAlphaComponent(isSelected ? 0.12 : 0.08)
        }
        let path = NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        fill.setFill()
        path.fill()
        if isContextTarget {
            let outline = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            outline.lineWidth = 1
            NSColor.white.withAlphaComponent(0.35).setStroke()
            outline.stroke()
        }
        if isSelected, isEmphasized {
            let outline = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            outline.lineWidth = 1.5
            accent.withAlphaComponent(0.9).setStroke()
            outline.stroke()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

/// One row: the tile, the channel's name, and a second line.
final class ChannelCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ChannelCell")

    private let tile = ChannelTileView(cornerRadius: 7, fontSize: 11)
    private let nameField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private var subtitleText = ""

    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            applySubtitleColor()
            updateAccessibility()
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier

        for (field, font) in [(nameField, NSFont.systemFont(ofSize: 13, weight: .semibold)),
                              (subtitleField, NSFont.systemFont(ofSize: 11))] {
            field.font = font
            field.lineBreakMode = .byTruncatingTail
            field.usesSingleLineMode = true
            field.maximumNumberOfLines = 1
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        nameField.textColor = NSColor(hex: 0xF2F2F7)

        let texts = NSStackView(views: [nameField, subtitleField])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1

        tile.translatesAutoresizingMaskIntoConstraints = false
        texts.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tile)
        addSubview(texts)
        textField = nameField
        NSLayoutConstraint.activate([
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 28),
            tile.heightAnchor.constraint(equalToConstant: 28),
            texts.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 10),
            texts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            texts.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    @MainActor
    func configure(channel: Channel, subtitle: String, isPlaying: Bool) {
        nameField.stringValue = channel.name
        subtitleText = subtitle
        subtitleField.stringValue = subtitle
        self.isPlaying = isPlaying
        applySubtitleColor()
        tile.configure(name: channel.name, logo: channel.logo)
        toolTip = channel.name
        updateAccessibility()
    }

    /// The second line changed (the guide says what is on now).
    @MainActor
    func setSubtitle(_ subtitle: String) {
        guard subtitle != subtitleText else { return }
        subtitleText = subtitle
        subtitleField.stringValue = subtitle
        updateAccessibility()
    }

    /// Secondary text turns lighter on the accent-tinted row, where the usual grey is too dim to read.
    private func applySubtitleColor() {
        subtitleField.textColor = NSColor(hex: isPlaying ? 0xE5E5EA : 0xA1A1A6)
    }

    private func updateAccessibility() {
        let parts = [nameField.stringValue, subtitleText, isPlaying ? "Playing" : nil].compactMap { $0 }
        setAccessibilityLabel(parts.joined(separator: ", "))
    }
}
