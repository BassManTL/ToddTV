import AppKit
import ToddTVCore

/// A row of the guide table: draws only the hairline under it. Its one cell holds the channel and the timeline.
final class GuideRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("GuideRow")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func drawBackground(in dirtyRect: NSRect) {
        GuideStyle.rowDivider.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

/// One channel's row: the sticky channel cell (tile and name) and the timeline beside it.
final class GuideCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("GuideCell")

    private let tile = ChannelTileView(cornerRadius: 7, fontSize: 11)
    private let nameField = NSTextField(labelWithString: "")
    let timeline = GuideTimelineView()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier

        nameField.font = .systemFont(ofSize: 13, weight: .semibold)
        nameField.textColor = NSColor(hex: 0xF2F2F7)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.usesSingleLineMode = true
        nameField.maximumNumberOfLines = 1
        textField = nameField
        addSubview(tile)
        addSubview(nameField)
        addSubview(timeline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let height = bounds.height
        let tileSize: CGFloat = 28
        tile.frame = NSRect(x: 0, y: ((height - tileSize) / 2).rounded(), width: tileSize, height: tileSize)
        let nameX = tileSize + 10
        let nameHeight = nameField.intrinsicContentSize.height
        nameField.frame = NSRect(
            x: nameX, y: ((height - nameHeight) / 2).rounded(),
            width: max(GuideStyle.channelCellWidth - nameX - 10, 0), height: nameHeight)
        timeline.frame = NSRect(
            x: GuideStyle.channelCellWidth, y: 0,
            width: max(bounds.width - GuideStyle.channelCellWidth, 0), height: height)
    }

    @MainActor
    func configure(channel: Channel, display: GuideTimelineView.Display) {
        nameField.stringValue = channel.name
        tile.configure(name: channel.name, logo: channel.logo)
        timeline.configure(channelName: channel.name, display: display)
    }
}

/// A channel's shows across the window, drawn as one view: a block per show, or the message that stands in for
/// them. Drawing the blocks by hand, with an accessibility element each, keeps a row cheap enough for a table
/// of 30,000 rows.
final class GuideTimelineView: NSView {
    /// Everything the timeline needs to draw, so a refresh is one assignment.
    struct Display {
        var content: GuideRowContent
        var window: GuideScheduleWindow
        var now: Date
        var text: GuideScheduleText
        /// The selected show, when it is on this channel.
        var selectedListing: ProgramListing?
    }

    private var display = Display(
        content: .loading, window: GuideScheduleWindow(start: Date(timeIntervalSince1970: 0)),
        now: Date(timeIntervalSince1970: 0), text: GuideScheduleText(), selectedListing: nil)
    private var channelName = ""
    /// The blocks with what they show, worked out when the display or the width changes.
    private var cells: [BlockCell] = []
    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?
    private var accessibilityElements: [GuideBlockElement] = []

    var onSelect: ((GuideRowBlock) -> Void)?
    var onWatch: ((GuideRowBlock) -> Void)?

    private struct BlockCell {
        let block: GuideRowBlock
        let state: GuideListingState
        let time: String
        var rect: NSRect
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @MainActor
    func configure(channelName: String, display: Display) {
        self.channelName = channelName
        self.display = display
        hoveredIndex = nil
        rebuildCells()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed {
            layoutCells()
            needsDisplay = true
        }
    }

    // MARK: Cells

    private func rebuildCells() {
        let blocks = display.content.blocks
        let holdsNow = display.window.contains(display.now)
        cells = blocks.map { block in
            BlockCell(
                block: block,
                state: block.displayState(now: display.now, windowHoldsNow: holdsNow),
                time: display.text.blockTime(of: block.listing),
                rect: .zero)
        }
        layoutCells()
        accessibilityElements = []
    }

    /// The words for a show, which only a tool tip or VoiceOver needs: worked out when asked, not for every row
    /// that scrolls past.
    private func details(of cell: BlockCell) -> GuideShowDetails {
        display.text.details(of: cell.block.listing, channelName: channelName, now: display.now)
    }

    private func layoutCells() {
        let width = bounds.width
        for index in cells.indices {
            let block = cells[index].block
            let left = (block.startFraction * width).rounded() + GuideStyle.blockInsetX
            let right = (block.endFraction * width).rounded() - GuideStyle.blockInsetX
            let drawn = max(right - left, min(GuideStyle.minimumBlockWidth, (block.widthFraction * width).rounded()))
            cells[index].rect = NSRect(
                x: left, y: GuideStyle.blockInsetY, width: drawn,
                height: bounds.height - 2 * GuideStyle.blockInsetY)
        }
        removeAllToolTips()
        for index in cells.indices {
            addToolTip(cells[index].rect, owner: self, userData: UnsafeMutableRawPointer(bitPattern: index + 1))
        }
    }

    private func index(at point: NSPoint) -> Int? {
        cells.firstIndex { $0.rect.contains(point) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Where text was drawn: the now line passes behind it.
        var textRects: [NSRect] = []
        switch display.content {
        case .blocks:
            for index in cells.indices where cells[index].rect.insetBy(dx: -3, dy: -3).intersects(dirtyRect) {
                textRects += drawBlock(cells[index], isHovered: index == hoveredIndex, in: context)
            }
        case .loading:
            drawSkeleton(in: context)
        case .noGuide:
            textRects.append(drawMessage("No guide info for this channel", dashed: true, in: context))
        case .noListings:
            textRects.append(drawMessage("No listings for this time", dashed: false, in: context))
        }
        drawNowLine(around: textRects, in: context)
    }

    /// The red line at the current time, down this row: over the blocks, with a gap where it crosses text so the
    /// words stay whole. The ruler draws its own piece and the time pill (`NowLine` in GuideView).
    private func drawNowLine(around textRects: [NSRect], in context: CGContext) {
        guard let fraction = display.window.fraction(of: display.now) else { return }
        let x = (fraction * bounds.width).rounded()
        let line = NSRect(x: x - GuideStyle.nowLineWidth / 2, y: 0, width: GuideStyle.nowLineWidth, height: bounds.height)
        let gaps = textRects
            .map { $0.insetBy(dx: -GuideStyle.nowLineTextGap, dy: -1) }
            .filter { $0.intersects(line) }
            .map { ($0.minY, $0.maxY) }
        context.saveGState()
        context.setFillColor(GuideStyle.nowLineColor.cgColor)
        for (top, bottom) in Self.segments(from: 0, to: bounds.height, leavingOut: gaps) {
            context.fill(NSRect(x: line.minX, y: top, width: line.width, height: bottom - top))
        }
        context.restoreGState()
    }

    /// The pieces of `from...to` outside every gap; gaps may overlap and come in any order.
    private static func segments(
        from start: CGFloat, to end: CGFloat, leavingOut gaps: [(CGFloat, CGFloat)]
    ) -> [(CGFloat, CGFloat)] {
        var pieces: [(CGFloat, CGFloat)] = []
        var cursor = start
        for (top, bottom) in gaps.sorted(by: { $0.0 < $1.0 }) {
            if top > cursor { pieces.append((cursor, min(top, end))) }
            cursor = max(cursor, bottom)
            if cursor >= end { break }
        }
        if cursor < end { pieces.append((cursor, end)) }
        return pieces
    }

    private func blockPath(_ block: GuideRowBlock, in rect: NSRect, outset: CGFloat = 0) -> CGPath {
        let leading = (block.isStartClipped ? GuideStyle.clippedRadius : GuideStyle.blockRadius) + outset
        let trailing = (block.isEndClipped ? GuideStyle.clippedRadius : GuideStyle.blockRadius) + outset
        return Self.path(in: rect.insetBy(dx: -outset, dy: -outset), leading: leading, trailing: trailing)
    }

    /// Draws a show's block, and returns where its text went.
    private func drawBlock(_ cell: BlockCell, isHovered: Bool, in context: CGContext) -> [NSRect] {
        let rect = cell.rect
        let block = cell.block
        let isSelected = display.selectedListing == block.listing

        let fill: NSColor
        switch cell.state {
        case .onNow: fill = GuideStyle.onNowFill
        case .past: fill = GuideStyle.pastFill
        case .upcoming: fill = GuideStyle.upcomingFill
        }
        context.saveGState()
        context.addPath(blockPath(block, in: rect))
        context.setFillColor(fill.cgColor)
        context.fillPath()
        if isHovered {
            context.addPath(blockPath(block, in: rect))
            context.setFillColor(GuideStyle.hoverFill.cgColor)
            context.fillPath()
        }
        if isSelected {
            context.addPath(blockPath(block, in: rect, outset: 1))
            context.setStrokeColor(GuideStyle.accent.cgColor)
            context.setLineWidth(2)
            context.strokePath()
        }
        context.restoreGState()

        guard rect.width >= GuideStyle.minimumTextBlockWidth else { return [] }
        let textRect = rect.insetBy(dx: GuideStyle.blockTextInset, dy: 0)
        // A hovered block is lighter, so its grey texts are too (`GuideBlockPalette`).
        let titleColor = NSColor(hex: GuideBlockPalette.titleColor(for: cell.state, isHovered: isHovered))
        let timeColor = NSColor(hex: GuideBlockPalette.timeColor(for: cell.state, isHovered: isHovered))
        let title = Self.line(block.listing.title, font: GuideStyle.titleFont, color: titleColor)
        let time = Self.line(cell.time, font: GuideStyle.timeFont, color: timeColor)
        let titleHeight = ceil(GuideStyle.titleFont.ascender - GuideStyle.titleFont.descender + GuideStyle.titleFont.leading)
        let timeHeight = ceil(GuideStyle.timeFont.ascender - GuideStyle.timeFont.descender + GuideStyle.timeFont.leading)
        let gap: CGFloat = 1
        let top = rect.minY + ((rect.height - (titleHeight + gap + timeHeight)) / 2).rounded()
        let titleRect = NSRect(x: textRect.minX, y: top, width: min(ceil(title.size().width), textRect.width), height: titleHeight)
        let timeRect = NSRect(
            x: textRect.minX, y: top + titleHeight + gap, width: min(ceil(time.size().width), textRect.width), height: timeHeight)
        title.draw(in: NSRect(x: textRect.minX, y: top, width: textRect.width, height: titleHeight))
        time.draw(in: NSRect(x: textRect.minX, y: timeRect.minY, width: textRect.width, height: timeHeight))
        return [titleRect, timeRect]
    }

    /// The placeholder while a channel's listings load: two faint blocks, so the row's shape is there already.
    private func drawSkeleton(in context: CGContext) {
        let height = bounds.height - 2 * GuideStyle.blockInsetY
        let width = bounds.width
        context.saveGState()
        context.setFillColor(GuideStyle.emptyFill.cgColor)
        for (start, length) in [(0.02, 0.30), (0.36, 0.22)] {
            let rect = NSRect(
                x: (start * width).rounded(), y: GuideStyle.blockInsetY, width: (length * width).rounded(), height: height)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: GuideStyle.blockRadius, cornerHeight: GuideStyle.blockRadius, transform: nil))
            context.fillPath()
        }
        context.restoreGState()
    }

    /// Draws the message that stands in for a row's shows, and returns where its text went.
    private func drawMessage(_ text: String, dashed: Bool, in context: CGContext) -> NSRect {
        let rect = NSRect(
            x: 2, y: GuideStyle.blockInsetY, width: max(bounds.width - 4, 0), height: bounds.height - 2 * GuideStyle.blockInsetY)
        context.saveGState()
        let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: GuideStyle.blockRadius, cornerHeight: GuideStyle.blockRadius, transform: nil)
        if dashed {
            context.addPath(path)
            context.setStrokeColor(GuideStyle.dashedLine.cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.strokePath()
        } else {
            context.addPath(path)
            context.setFillColor(GuideStyle.emptyFill.cgColor)
            context.fillPath()
        }
        context.restoreGState()
        let line = Self.line(text, font: GuideStyle.messageFont, color: GuideStyle.message)
        let height = ceil(GuideStyle.messageFont.ascender - GuideStyle.messageFont.descender + GuideStyle.messageFont.leading)
        let textRect = NSRect(x: rect.minX + 10, y: rect.midY - height / 2, width: max(rect.width - 20, 0), height: height)
        line.draw(in: textRect)
        return NSRect(x: textRect.minX, y: textRect.minY, width: min(ceil(line.size().width), textRect.width), height: height)
    }

    /// One line of text that ends in an ellipsis when it does not fit.
    private static func line(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    /// A rounded rectangle whose left corners and right corners have their own radii.
    private static func path(in rect: NSRect, leading: CGFloat, trailing: CGFloat) -> CGPath {
        let leading = min(leading, rect.height / 2, rect.width / 2)
        let trailing = min(trailing, rect.height / 2, rect.width / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + leading, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - trailing, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + trailing), radius: trailing)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - trailing))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - trailing, y: rect.maxY), radius: trailing)
        path.addLine(to: CGPoint(x: rect.minX + leading, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - leading), radius: leading)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + leading))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + leading, y: rect.minY), radius: leading)
        path.closeSubpath()
        return path
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        setHovered(index(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(nil)
    }

    private func setHovered(_ index: Int?) {
        guard index != hoveredIndex else { return }
        for changed in [hoveredIndex, index].compactMap({ $0 }) where cells.indices.contains(changed) {
            setNeedsDisplay(cells[changed].rect.insetBy(dx: -3, dy: -3))
        }
        hoveredIndex = index
    }

    /// A press that brings the window forward still selects the show.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A press on a show selects it; a second press in a row (a double click) watches it. A press anywhere else
    /// in the row goes on to the table, which takes the keyboard.
    override func mouseDown(with event: NSEvent) {
        guard let index = index(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        let block = cells[index].block
        if let table = enclosingScrollView?.documentView { window?.makeFirstResponder(table) }
        onSelect?(block)
        if event.clickCount >= 2 { onWatch?(block) }
    }

    // MARK: Tool tips

    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let index = Int(bitPattern: data) - 1
        guard cells.indices.contains(index) else { return "" }
        let info = details(of: cells[index])
        return "\(info.title)\n\(info.timeSpan) \u{B7} \(info.status)"
    }

    #if DEBUG
    // What the Debug self-test reads.
    var debugBlocks: [(listing: ProgramListing, rect: NSRect)] { cells.map { ($0.block.listing, $0.rect) } }
    var debugContent: GuideRowContent { display.content }
    var debugWindow: GuideScheduleWindow { display.window }
    var debugHasBlocks: Bool { !cells.isEmpty }
    var debugIsLoading: Bool { display.content == .loading }
    #endif

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { cells.isEmpty }

    override func accessibilityLabel() -> String? {
        switch display.content {
        case .loading: "\(channelName), loading the guide"
        case .noGuide: "\(channelName), no guide info for this channel"
        case .noListings: "\(channelName), no listings for this time"
        case .blocks: "\(channelName) listings"
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { cells.isEmpty ? .staticText : .group }

    /// A button for each show: its label says the title, channel, time and status; pressing it selects the show.
    override func accessibilityChildren() -> [Any]? {
        guard !cells.isEmpty else { return nil }
        if accessibilityElements.count != cells.count {
            accessibilityElements = cells.indices.map { _ in
                let element = GuideBlockElement()
                element.setAccessibilityRole(.button)
                element.setAccessibilityParent(self)
                return element
            }
        }
        for (index, cell) in cells.enumerated() {
            let element = accessibilityElements[index]
            element.setAccessibilityLabel(details(of: cell).accessibilityLabel)
            element.setAccessibilitySelected(display.selectedListing == cell.block.listing)
            element.setAccessibilityFrame(screenFrame(of: cell.rect))
            element.onPress = { [weak self] in self?.onSelect?(cell.block) }
        }
        return accessibilityElements
    }

    private func screenFrame(of rect: NSRect) -> NSRect {
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }
}

/// One show's block, for VoiceOver.
final class GuideBlockElement: NSAccessibilityElement {
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
