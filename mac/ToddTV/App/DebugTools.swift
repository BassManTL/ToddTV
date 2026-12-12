#if DEBUG
import AppKit
import Foundation
import QuartzCore
import ToddTVCore

/// Debug-only checks that run inside the app, because nothing outside it may post events to it:
///
/// - `Benchmark` scrolls and filters the loaded catalog and writes the timings (`ToddTVDebugBenchmark`).
/// - `SelfTest` drives the window with synthesized events (clicks, arrow keys, Return, ⌃⌘S, ⌘F, full screen,
///   Esc) and writes PASS or FAIL per check (`ToddTVDebugSelfTest`).
///
/// Both write to the file in `ToddTVDebugOutput` (or standard error) and quit the app when done.
@MainActor
enum DebugReport {
    private static var lines: [String] = []

    static func add(_ line: String) {
        lines.append(line)
    }

    static func finish() {
        let text = lines.joined(separator: "\n") + "\n"
        if let url = DebugLaunch.outputFile {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        } else {
            FileHandle.standardError.write(Data(text.utf8))
        }
        NSApp.terminate(nil)
    }
}

private extension NSView {
    func firstSubview<T: NSView>(ofType type: T.Type) -> T? {
        if let match = self as? T { return match }
        for subview in subviews {
            if let match = subview.firstSubview(ofType: type) { return match }
        }
        return nil
    }
}

/// Longest gap between ticks of a main-actor timer: how long the main thread was busy at a stretch.
@MainActor
private final class MainThreadGap {
    private(set) var longest = 0.0
    private var task: Task<Void, Never>?

    func start() {
        task = Task {
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(4))
                let now = clock.now
                let gap = Double((now - last).components.attoseconds) / 1e15 + Double((now - last).components.seconds) * 1000
                longest = max(longest, gap)
                last = now
            }
        }
    }

    func stop() { task?.cancel() }
}

@MainActor
enum Benchmark {
    fileprivate static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// Runs `work`, then lets the window lay out and draw, and returns both times in milliseconds: the model
    /// call, and everything up to the next drawn frame.
    fileprivate static func timed(_ window: NSWindow, _ work: () -> Void) -> (model: Double, frame: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        work()
        let afterModel = clock.now
        // SwiftUI applies the change on the next turn of the run loop; spin it, then draw.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        window.displayIfNeeded()
        CATransaction.flush()
        return (milliseconds(afterModel - start), milliseconds(clock.now - start))
    }

    static func run(model: AppModel) {
        Task {
            guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible }) else {
                DebugReport.add("no window")
                DebugReport.finish()
                return
            }
            try? await Task.sleep(for: .seconds(2))
            let library = model.library
            DebugReport.add("channels: \(library.library.visibleCount)   groups: \(library.summary.groups.count)")
            DebugReport.add("model: ms the model call blocks the main thread; frame: ms until the next frame is drawn")

            // Loading: the catalog is built away from the main thread, and the main thread only receives it.
            let rows = library.library.rows
            let channels = (0..<rows.count).map { rows[$0] }
            let gap = MainThreadGap()
            gap.start()
            let clock = ContinuousClock()
            let buildStart = clock.now
            let catalog = await Task.detached(priority: .userInitiated) { ChannelCatalog(channels: channels) }.value
            let buildMs = milliseconds(clock.now - buildStart)
            gap.stop()
            DebugReport.add(String(
                format: "load: ChannelCatalog build %.0f ms off the main thread; longest main-thread stretch while it ran %.1f ms",
                buildMs, gap.longest))
            let scratchFile = FileManager.default.temporaryDirectory.appendingPathComponent("todd-bench-favorites-\(ProcessInfo.processInfo.processIdentifier).json")
            let store = FavoritesStore(fileURL: scratchFile)
            var scratch = ChannelLibrary(favorites: store)
            var start = clock.now
            scratch.load(catalog)
            let loadMs = milliseconds(clock.now - start)
            start = clock.now
            let favorites = SidebarSummary.favoriteCount(in: catalog, favorites: store)
            let countMs = milliseconds(clock.now - start)
            DebugReport.add(String(
                format: "load: on the main thread, ChannelLibrary.load %.1f ms, favorites count %.1f ms (%d favorites)",
                loadMs, countMs, favorites))

            @MainActor func report(_ name: String, _ work: () -> Void) {
                let t = timed(window, work)
                DebugReport.add(String(format: "%-34@ model %7.1f ms   frame %7.1f ms   rows %d", name as NSString, t.model, t.frame, library.library.visibleCount))
            }
            report("search \"channel 29\"") { library.searchText = "channel 29"; library.applySearchNow() }
            report("search \"channel 299\"") { library.searchText = "channel 299"; library.applySearchNow() }
            report("clear search") { library.searchText = "" }
            report("group \"Group 42\"") { library.sidebarSelection = .group("Group 42") }
            report("group \"Mixed 3\" (4,286 rows)") { library.sidebarSelection = .group("Mixed 3") }
            report("favorites") { library.sidebarSelection = .favorites }
            report("all channels") { library.sidebarSelection = .allChannels }

            // Typing: the list holds still until the typist pauses, then filters once.
            library.searchText = "channel 2"
            library.searchText = "channel 29"
            library.searchText = "channel 299"
            let immediately = library.library.visibleCount
            try? await Task.sleep(for: .milliseconds(400))
            DebugReport.add("typing \"channel 299\" in 3 keystrokes: rows right after \(immediately), 400 ms later \(library.library.visibleCount)")
            library.searchText = ""
            try? await Task.sleep(for: .milliseconds(600))

            if let table = window.contentView?.firstSubview(ofType: ChannelTableView.self),
               let scroll = table.enclosingScrollView {
                await scrollTest(table: table, scroll: scroll, window: window)
            } else {
                DebugReport.add("no channel table found")
            }
            DebugReport.finish()
        }
    }

    /// Scrolls the whole list top to bottom at a steady number of rows per frame, counting the frames a display
    /// link delivers, and how long each took.
    private static func scrollTest(table: NSTableView, scroll: NSScrollView, window: NSWindow) async {
        let rowHeight = table.rowHeight + table.intercellSpacing.height
        let total = CGFloat(table.numberOfRows) * rowHeight
        for rowsPerFrame in [8.0, 40.0] {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            try? await Task.sleep(for: .milliseconds(300))
            let driver = FrameDriver(view: table, step: CGFloat(rowsPerFrame) * rowHeight, limit: total - scroll.contentView.bounds.height)
            let result = await driver.run()
            let intervals = result.intervals.sorted()
            let nominal = result.nominal
            let p95 = intervals.isEmpty ? 0 : intervals[min(intervals.count - 1, Int(Double(intervals.count) * 0.95))]
            let late = intervals.filter { $0 > nominal * 1.5 }.count
            DebugReport.add(String(
                format: "scroll %4.0f rows/frame (%.0f rows/s at %.0f Hz): %d frames, interval avg %.1f ms, p95 %.1f ms, max %.1f ms, late (>1.5x) %d",
                rowsPerFrame, rowsPerFrame / nominal, 1 / nominal, intervals.count,
                (intervals.reduce(0, +) / Double(max(intervals.count, 1))) * 1000, p95 * 1000,
                (intervals.last ?? 0) * 1000, late))
        }
    }
}

/// Moves a scroll view by a fixed step on every display refresh until it reaches the bottom.
@MainActor
private final class FrameDriver: NSObject {
    private let view: NSView
    private let step: CGFloat
    private let limit: CGFloat
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var nominal = 1.0 / 60
    private var continuation: CheckedContinuation<(intervals: [Double], nominal: Double), Never>?

    init(view: NSView, step: CGFloat, limit: CGFloat) {
        self.view = view
        self.step = step
        self.limit = limit
    }

    func run() async -> (intervals: [Double], nominal: Double) {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last != 0 { intervals.append(link.timestamp - last) }
        last = link.timestamp
        nominal = link.targetTimestamp - link.timestamp
        guard let scroll = view.enclosingScrollView else { return finish() }
        let clip = scroll.contentView
        let next = min(clip.bounds.origin.y + step, limit)
        clip.scroll(to: NSPoint(x: 0, y: next))
        scroll.reflectScrolledClipView(clip)
        if next >= limit { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        continuation?.resume(returning: (intervals, nominal))
        continuation = nil
    }
}

@MainActor
enum SelfTest {
    fileprivate static var window: NSWindow? { NSApp.windows.first { $0.contentView != nil && $0.isVisible } }

    fileprivate static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        DebugReport.add("\(passed ? "PASS" : "FAIL")  \(name)\(passed ? "" : "  \(detail())")")
    }

    fileprivate static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    fileprivate static func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) {
        guard let window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            {
                NSApp.sendEvent(event)
            }
        }
    }

    private static func mouseMoved(to point: NSPoint) {
        guard let window,
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return }
        NSApp.sendEvent(event)
    }

    /// A click on `point` (window coordinates). The mouse-up goes in the queue first, because the table's
    /// mouse-down tracks the mouse until it finds one.
    fileprivate static func click(at point: NSPoint, clickCount: Int = 1) {
        guard let window,
              let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 0),
              let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1)
        else { return }
        NSApp.postEvent(up, atStart: false)
        NSApp.sendEvent(down)
    }

    static func run(model: AppModel) {
        Task {
            // The window and its table come up a moment after the catalog loads; wait up to 10 s for them.
            var found: (NSWindow, ChannelTableView)?
            for _ in 0..<50 {
                if let window, let table = window.contentView?.firstSubview(ofType: ChannelTableView.self), table.numberOfRows > 5 {
                    found = (window, table)
                    break
                }
                await pause(0.2)
            }
            guard let (window, table) = found else {
                let all = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
                DebugReport.add("FAIL  no window or channel table; windows: \(all)")
                DebugReport.finish()
                return
            }
            await pause(0.5)
            let player = model.player
            let library = model.library
            let rows = library.library.rows
            check("catalog loaded", rows.count > 5, "\(rows.count) rows")
            check("nothing is typing into the search field at launch", !(window.firstResponder is NSText) && library.searchText.isEmpty,
                  "first responder \(String(describing: window.firstResponder)), search \"\(library.searchText)\"")

            // A click on a row plays it.
            let rowRect = table.convert(table.rect(ofRow: 2), to: nil)
            click(at: NSPoint(x: rowRect.midX, y: rowRect.midY))
            await pause(0.5)
            check("click on a row plays that channel", player.activeChannel?.name == rows[2].name,
                  "playing \(player.activeChannel?.name ?? "nothing"), wanted \(rows[2].name)")
            check("the clicked row is the selected one", library.library.selectedRow == 2)

            // Arrow keys move the selection and do not play.
            window.makeFirstResponder(table)
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            await pause(0.5)
            check("arrow keys move the selection", library.library.selectedRow == 4, "row \(String(describing: library.library.selectedRow))")
            check("arrow keys do not play", player.activeChannel?.name == rows[2].name,
                  "playing \(player.activeChannel?.name ?? "nothing")")

            // Return plays the selection.
            key(36, "\r")
            await pause(0.5)
            check("Return plays the selected row", player.activeChannel?.name == rows[4].name,
                  "playing \(player.activeChannel?.name ?? "nothing")")

            // The star acts on the playing channel (row 4), whichever row is selected.
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            await pause(0.3)
            check("a pill star is for the playing channel, not the selection",
                  library.library.selectedRow == 5 && player.activeChannel?.name == rows[4].name)
            model.toggleFavoriteOfPlayingChannel()
            await pause(0.3)
            check("the star favorites the playing channel", library.isFavorite(rows[4]) && !library.isFavorite(rows[5]),
                  "playing \(library.isFavorite(rows[4])), selected \(library.isFavorite(rows[5]))")
            check("the sidebar counts it", library.summary.favoritesCount == 1, "\(library.summary.favoritesCount)")

            // A row's context menu acts on that row's channel, with no playing and no selecting.
            let menuRowRect = table.convert(table.rect(ofRow: 6), to: nil)
            if let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: menuRowRect.midX, y: menuRowRect.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 1),
               let menu = table.menu(for: event), let item = menu.items.first
            {
                check("the row menu offers Add to Favorites", item.title == "Add to Favorites", item.title)
                if let action = item.action { _ = NSApp.sendAction(action, to: item.target, from: item) }
                await pause(0.3)
                check("the row menu favorites that row's channel only",
                      library.isFavorite(rows[6]) && player.activeChannel?.name == rows[4].name
                          && library.library.selectedRow == 5,
                      "row 6 \(library.isFavorite(rows[6])), playing \(player.activeChannel?.name ?? "nothing"), selected \(String(describing: library.library.selectedRow))")
                if let again = table.menu(for: event), let undo = again.items.first {
                    check("and then offers Remove from Favorites", undo.title == "Remove from Favorites", undo.title)
                    if let action = undo.action { _ = NSApp.sendAction(action, to: undo.target, from: undo) }
                }
            } else {
                check("the row menu exists", false, "no menu for row 6")
            }
            model.toggleFavoriteOfPlayingChannel()
            await pause(0.3)
            check("the favorites are put back", !library.isFavorite(rows[4]) && !library.isFavorite(rows[6])
                      && library.summary.favoritesCount == 0, "count \(library.summary.favoritesCount)")

            // ⌃⌘S hides and shows the sidebar.
            let shown = model.showsSidebar
            key(1, "s", flags: [.control, .command])
            await pause(0.6)
            let hidden = model.showsSidebar
            key(1, "s", flags: [.control, .command])
            await pause(0.6)
            check("⌃⌘S hides the sidebar, and shows it again", shown && !hidden && model.showsSidebar,
                  "\(shown) \(hidden) \(model.showsSidebar)")

            // ⌘F focuses the search field.
            window.makeFirstResponder(nil)
            key(3, "f", flags: [.command])
            await pause(0.5)
            check("⌘F focuses the search field", window.firstResponder is NSText, "\(String(describing: window.firstResponder))")
            window.makeFirstResponder(nil)

            // Full screen: controls hide when idle, wake on movement, and Esc leaves with nothing focused.
            window.toggleFullScreen(nil)
            await pause(2.5)
            check("entered full screen", model.isFullscreen && window.styleMask.contains(.fullScreen))
            check("the pill and card are up on entering", model.isChromeVisible)
            await pause(3.6)
            check("the pill and card hide after about 3 s", !model.isChromeVisible)
            mouseMoved(to: NSPoint(x: 400, y: 400))
            await pause(0.4)
            check("moving the mouse brings them back", model.isChromeVisible)
            await pause(3.6)
            check("and they hide again", !model.isChromeVisible)
            window.makeFirstResponder(window)
            key(53, "\u{1b}")
            await pause(2.5)
            check("Esc leaves full screen with nothing focused", !model.isFullscreen && !window.styleMask.contains(.fullScreen))
            check("the pill is back in a window", model.isChromeVisible)

            DebugReport.finish()
        }
    }
}


// MARK: - The guide

private extension NSTableView {
    /// The timeline of the guide row on `row`, drawn if it was not yet.
    func guideTimeline(row: Int) -> GuideTimelineView? {
        (view(atColumn: 0, row: row, makeIfNecessary: true) as? GuideCellView)?.timeline
    }
}

/// Times the guide on a big catalog (`ToddTVDebugFixture=big`, `ToddTVDebugBenchmark=guide`): opening it, paging
/// it, scrolling it top to bottom, and switching modes, plus how many requests the "provider" saw.
@MainActor
enum GuideBenchmark {
    private static func guideTable(in window: NSWindow) -> GuideTableView? {
        window.contentView?.firstSubview(ofType: GuideTableView.self)
    }

    static func run(model: AppModel) {
        Task {
            guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible }) else {
                DebugReport.add("no window")
                DebugReport.finish()
                return
            }
            try? await Task.sleep(for: .seconds(2))
            let library = model.library
            DebugReport.add("channels: \(library.library.visibleCount)   refresh rate: \(window.screen?.maximumFramesPerSecond ?? 0) Hz")
            DebugReport.add("model: ms the call blocks the main thread; frame: ms until the next frame is drawn")

            @MainActor func report(_ name: String, _ work: () -> Void) {
                let t = Benchmark.timed(window, work)
                DebugReport.add(String(format: "%-34@ model %7.1f ms   frame %7.1f ms", name as NSString, t.model, t.frame))
            }

            // Modes: the guide opens on the playing channel, or on the top of the list.
            for round in 1...3 {
                report("open the guide (round \(round))") { model.setMode(.guide) }
                try? await Task.sleep(for: .milliseconds(500))
                report("back to the channel list (round \(round))") { model.setMode(.channels) }
                try? await Task.sleep(for: .milliseconds(500))
            }
            model.setMode(.guide)
            try? await Task.sleep(for: .seconds(2))
            guard let table = guideTable(in: window), let scroll = table.enclosingScrollView else {
                DebugReport.add("no guide table found")
                DebugReport.finish()
                return
            }
            let loaded = (0..<min(table.numberOfRows, 40)).filter { table.guideTimeline(row: $0)?.debugHasBlocks == true }.count
            DebugReport.add("rows with shows among the first 40 two seconds after opening: \(loaded) (requests the provider saw so far: \(DebugGuideFixture.requestsStarted))")

            // Paging: every row on screen is drawn again for the new window.
            for _ in 1...3 {
                report("Later") { model.guide.later() }
                report("Earlier") { model.guide.earlier() }
            }
            report("Now") { model.guide.jumpToNow() }
            report("tick (the clock moves)") { model.guide.tick() }

            // Scrolling: the whole catalog top to bottom, at a steady number of rows per frame.
            let gap = MainThreadGap()
            let rowHeight = table.rowHeight + table.intercellSpacing.height
            let total = CGFloat(table.numberOfRows) * rowHeight
            for rowsPerFrame in [2.0, 8.0, 40.0] {
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                try? await Task.sleep(for: .milliseconds(600))
                let startedBefore = DebugGuideFixture.requestsStarted
                gap.start()
                let limit = rowsPerFrame < 8 ? min(total, 3000 * rowHeight) : total   // the slow pass covers the first 3,000 rows
                let driver = FrameDriver(view: table, step: CGFloat(rowsPerFrame) * rowHeight, limit: limit - scroll.contentView.bounds.height)
                let result = await driver.run()
                gap.stop()
                let intervals = result.intervals.sorted()
                let nominal = result.nominal
                let p95 = intervals.isEmpty ? 0 : intervals[min(intervals.count - 1, Int(Double(intervals.count) * 0.95))]
                let late = intervals.filter { $0 > nominal * 1.5 }.count
                try? await Task.sleep(for: .seconds(1))
                DebugReport.add(String(
                    format: "scroll %4.0f rows/frame (%.0f rows/s at %.0f Hz): %d frames, interval avg %.1f ms, p95 %.1f ms, max %.1f ms, late (>1.5x) %d; main thread busy at most %.1f ms at a stretch; requests the provider saw %d for %.0f rows",
                    rowsPerFrame, rowsPerFrame / nominal, 1 / nominal, intervals.count,
                    (intervals.reduce(0, +) / Double(max(intervals.count, 1))) * 1000, p95 * 1000,
                    (intervals.last ?? 0) * 1000, late, gap.longest,
                    DebugGuideFixture.requestsStarted - startedBefore, (limit / rowHeight).rounded()))
            }

            // Stopping somewhere in the middle: the rows on screen fill in, two requests at a time.
            let beforeStop = DebugGuideFixture.requestsStarted
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 12_000 * rowHeight))
            scroll.reflectScrolledClipView(scroll.contentView)
            let stopped = ContinuousClock.now
            var filled = 0
            while ContinuousClock.now - stopped < .seconds(5) {
                try? await Task.sleep(for: .milliseconds(50))
                let range = table.rows(in: table.visibleRect)
                let rows = Array(range.location..<(range.location + range.length))
                filled = rows.filter { table.guideTimeline(row: $0)?.debugHasBlocks == true }.count
                let wanted = rows.filter { table.guideTimeline(row: $0)?.debugIsLoading == false || table.guideTimeline(row: $0)?.debugHasBlocks == true }.count
                if wanted == rows.count { break }
            }
            DebugReport.add(String(
                format: "stopping at row 12,000: %d rows on screen drawn after %.2f s, %d requests",
                filled, Double((ContinuousClock.now - stopped).components.seconds) + Double((ContinuousClock.now - stopped).components.attoseconds) / 1e18,
                DebugGuideFixture.requestsStarted - beforeStop))
            DebugReport.finish()
        }
    }
}

/// Drives the guide with synthesized events and writes PASS or FAIL per check (`ToddTVDebugSelfTest=guide`, with
/// `ToddTVDebugFixture=small`, and `ToddTVDebugMode=guide` is not needed): clicks, arrow keys, Return, a double
/// click, paging, the search, "Full schedule →", and what VoiceOver is given.
@MainActor
enum GuideSelfTest {
    private static let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
    private static let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
    private static let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private static let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    private static func guideTable(in window: NSWindow) -> GuideTableView? {
        window.contentView?.firstSubview(ofType: GuideTableView.self)
    }

    private static func centre(of rect: NSRect, in timeline: GuideTimelineView) -> NSPoint {
        let inWindow = timeline.convert(rect, to: nil)
        return NSPoint(x: inWindow.midX, y: inWindow.midY)
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        SelfTest.check(name, passed, detail())
    }

    private static func pause(_ seconds: Double) async {
        await SelfTest.pause(seconds)
    }

    static func run(model: AppModel) {
        Task {
            var found: (NSWindow, GuideTableView)?
            for _ in 0..<50 {
                if let window = SelfTest.window, let table = guideTable(in: window), table.numberOfRows > 8,
                   table.guideTimeline(row: 0)?.debugHasBlocks == true {
                    found = (window, table)
                    break
                }
                await pause(0.2)
            }
            guard let (window, table) = found else {
                DebugReport.add("FAIL  no window or guide table with shows (is ToddTVDebugMode=guide and ToddTVDebugFixture=small set?)")
                DebugReport.finish()
                return
            }
            await pause(0.5)
            let guide = model.guide
            let library = model.library
            let rows = library.library.rows
            @MainActor func blocks(_ row: Int) -> [(listing: ProgramListing, rect: NSRect)] { table.guideTimeline(row: row)?.debugBlocks ?? [] }

            check("the guide shows", model.mode == .guide)
            check("the grid has a row for every channel", table.numberOfRows == rows.count, "\(table.numberOfRows) rows, \(rows.count) channels")
            check("the date control says Today", guide.dayLabel.hasPrefix("Today"), guide.dayLabel)
            check("the window holds now", guide.window.contains(guide.now))
            check("a channel with a guide has blocks", !blocks(0).isEmpty && !blocks(1).isEmpty && !blocks(3).isEmpty)
            check("a channel with no guide has none, and says so", table.guideTimeline(row: 4)?.debugContent == .noGuide,
                  "\(String(describing: table.guideTimeline(row: 4)?.debugContent))")
            check("a guide that answers with nothing says no guide", table.guideTimeline(row: 5)?.debugContent == .noGuide)
            check("a guide whose shows are all hours away says no listings", table.guideTimeline(row: 7)?.debugContent == .noListings,
                  "\(String(describing: table.guideTimeline(row: 7)?.debugContent))")
            check("nothing is selected, and the strip asks for a show", guide.selection == nil)

            // A click on a show selects it.
            let row1 = blocks(1)
            guard row1.count >= 3, let timeline1 = table.guideTimeline(row: 1) else {
                check("row 1 has three shows", false, "\(row1.count)")
                DebugReport.finish()
                return
            }
            let clickPoint = centre(of: row1[1].rect, in: timeline1)
            SelfTest.click(at: clickPoint)
            await pause(0.4)
            check("a click selects the show", guide.selection?.channel.id == rows[1].id && guide.selection?.listing == row1[1].listing,
                  "\(String(describing: guide.selection?.listing.title)) on \(String(describing: guide.selection?.channel.name))")
            check("a click does not play it", model.player.activeChannel == nil)
            check("the table has the keyboard", window.firstResponder === table, "\(String(describing: window.firstResponder))")

            // Arrow keys move through the shows and the rows.
            SelfTest.key(124, right)
            await pause(0.3)
            check("→ selects the next show", guide.selection?.listing == row1[2].listing, "\(String(describing: guide.selection?.listing.title))")
            SelfTest.key(123, left)
            SelfTest.key(123, left)
            await pause(0.3)
            check("← twice selects the one before", guide.selection?.listing == row1[0].listing, "\(String(describing: guide.selection?.listing.title))")
            SelfTest.key(123, left)
            await pause(0.3)
            check("← at the start of the row stays", guide.selection?.listing == row1[0].listing)
            SelfTest.key(125, down)
            await pause(0.3)
            let row2 = blocks(2)
            // The left edge of row 1's first show, in the timeline's coordinates, less the block inset.
            let anchorX: CGFloat = row1[0].rect.minX - GuideStyle.blockInsetX
            let holding = row2.first { (block: (listing: ProgramListing, rect: NSRect)) -> Bool in
                block.rect.minX - GuideStyle.blockInsetX <= anchorX && block.rect.maxX + GuideStyle.blockInsetX > anchorX
            }
            let expected = (holding ?? row2[0]).listing
            let movedDown = guide.selection?.channel.id == rows[2].id && guide.selection?.listing == expected
            check("↓ selects the show on at the same time in the next row", movedDown,
                  "\(String(describing: guide.selection?.listing.title)) on \(String(describing: guide.selection?.channel.name)), wanted \(expected.title)")
            SelfTest.key(125, down)
            await pause(0.3)
            check("↓ is on row 3", guide.selection?.channel.id == rows[3].id)
            SelfTest.key(125, down)
            await pause(0.3)
            check("↓ skips rows with no shows (4 to 5 have none, 6 is next)", guide.selection?.channel.id == rows[6].id,
                  "\(String(describing: guide.selection?.channel.name))")
            SelfTest.key(126, up)
            await pause(0.3)
            check("↑ goes back over them", guide.selection?.channel.id == rows[3].id)
            SelfTest.key(126, up)
            SelfTest.key(126, up)
            SelfTest.key(126, up)
            SelfTest.key(126, up)
            await pause(0.4)
            check("↑ at the top row stays", guide.selection?.channel.id == rows[0].id, "\(String(describing: guide.selection?.channel.name))")

            // Return watches.
            SelfTest.key(125, down)
            await pause(0.3)
            let watched = guide.selection?.channel
            SelfTest.key(36, "\r")
            await pause(0.8)
            check("Return plays the selected show's channel", model.player.activeChannel?.id == watched?.id && watched != nil,
                  "\(model.player.activeChannel?.name ?? "nothing") vs \(watched?.name ?? "nothing")")
            check("Return goes back to the channel list", model.mode == .channels)
            check("the list selects that channel", library.library.selectedChannel?.id == watched?.id)

            // "Full schedule →": the grid opens on the playing channel's current show.
            model.showGuide()
            await pause(1.0)
            check("Full schedule opens the guide", model.mode == .guide)
            let playing = model.player.activeChannel
            check("it selects the playing channel's show on now",
                  guide.selection?.channel.id == playing?.id && guide.selection.map { $0.listing.start <= guide.now && $0.listing.stop > guide.now } == true,
                  "\(String(describing: guide.selection?.listing.title))")
            if let table = guideTable(in: window), let playing, let row = (0..<rows.count).first(where: { rows[$0].id == playing.id }) {
                let visible = table.rows(in: table.visibleRect)
                check("and scrolls to its row", NSLocationInRange(row, visible), "row \(row), visible \(visible)")
            }

            // A double click watches.
            if let table = guideTable(in: window), let other = Optional(blocks(1)), other.count > 1, let timeline = table.guideTimeline(row: 1) {
                SelfTest.click(at: centre(of: other[0].rect, in: timeline), clickCount: 1)
                SelfTest.click(at: centre(of: other[0].rect, in: timeline), clickCount: 2)
                await pause(0.8)
                check("a double click plays that channel and goes back to the list",
                      model.player.activeChannel?.id == rows[1].id && model.mode == .channels,
                      "\(model.player.activeChannel?.name ?? "nothing"), mode \(model.mode)")
            }

            // Paging.
            model.setMode(.guide)
            await pause(1.0)
            let start = guide.window.start
            guide.later()
            await pause(0.5)
            check("Later moves the window three hours on", guide.window.start == start.addingTimeInterval(3 * 3600))
            check("the date control follows the window", !guide.dayLabel.isEmpty)
            check("rows are drawn for the new window", guideTable(in: window)?.guideTimeline(row: 1)?.debugWindow == guide.window)
            guide.earlier()
            guide.earlier()
            await pause(0.4)
            check("Earlier twice goes three hours before the start", guide.window.start == start.addingTimeInterval(-3 * 3600))
            guide.jumpToNow()
            await pause(0.4)
            check("Now comes back", guide.window.contains(guide.now) && guide.isShowingNow)
            model.setMode(.channels)
            await pause(0.6)
            guide.later()
            guide.later()
            model.setMode(.guide)
            await pause(0.8)
            check("opening the guide returns a window that no longer holds now to the one around now", guide.window.contains(guide.now))

            // The search filters the guide's rows as well as the list's.
            library.searchText = "3ABN"
            library.applySearchNow()
            await pause(0.6)
            if let table = guideTable(in: window) {
                check("the search filters the grid", table.numberOfRows == library.library.visibleCount && table.numberOfRows < rows.count,
                      "\(table.numberOfRows) rows")
            }
            // A search that hides the playing channel: "Full schedule" still finds it.
            let others = (0..<rows.count).map { rows[$0] }
            guard let hidden = model.player.activeChannel, let other = others.first(where: { $0.id != hidden.id }) else {
                check("a playing channel to hide", false)
                DebugReport.finish()
                return
            }
            model.setMode(.channels)
            library.searchText = other.name
            library.applySearchNow()
            await pause(0.6)
            let hiddenByTheSearch = !(0..<library.library.rows.count).contains { library.library.rows[$0].id == hidden.id }
            check("the search now hides the playing channel", hiddenByTheSearch, "\(library.library.visibleCount) rows")
            model.showGuide()
            await pause(1.0)
            check("a channel the search hides is brought back for Full schedule",
                  library.library.visibleCount == rows.count && guide.selection?.channel.id == hidden.id,
                  "\(library.library.visibleCount) rows, \(String(describing: guide.selection?.channel.name))")

            // VoiceOver.
            for _ in 0..<25 where guideTable(in: window)?.guideTimeline(row: 3)?.debugHasBlocks != true { await pause(0.2) }
            if let table = guideTable(in: window), let timeline = table.guideTimeline(row: 3), let children = timeline.accessibilityChildren() as? [NSAccessibilityElement] {
                let shown = timeline.debugBlocks
                check("every show is an accessibility button", children.count == shown.count && children.allSatisfy { $0.accessibilityRole() == .button })
                let label = children.first?.accessibilityLabel() ?? ""
                check("its label has the title, channel, time and status",
                      label.contains(shown[0].listing.title) && label.contains(rows[3].name) && label.contains("–") && (label.contains("On now") || label.contains("Starts in") || label.contains("Ended")),
                      label)
                check("its frame is on screen", (children.first?.accessibilityFrame() ?? .zero).width > 0)
                _ = children.last?.accessibilityPerformPress()
                await pause(0.3)
                check("pressing it selects the show", guide.selection?.listing == shown.last?.listing && guide.selection?.channel.id == rows[3].id)
            } else {
                check("accessibility children exist", false)
            }
            if let message = guideTable(in: window)?.guideTimeline(row: 4) {
                check("a row with no guide is one static text element", message.isAccessibilityElement() && (message.accessibilityLabel() ?? "").contains("no guide info"),
                      message.accessibilityLabel() ?? "")
            }

            // The clock.
            let before = guide.now
            await pause(1.1)
            guide.tick()
            check("the tick moves the clock", guide.now > before)
            DebugReport.finish()
        }
    }
}
#endif
