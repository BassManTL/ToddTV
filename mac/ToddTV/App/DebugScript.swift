#if DEBUG
import AppKit
import AVFoundation
import ToddTVCore

/// `ToddTVDebugScript=<file>` (Debug builds only): runs a script of clicks, typing and checks against the running
/// app once its first catalog has loaded, writes PASS or FAIL lines to `ToddTVDebugOutput`, and quits. It is
/// how the Settings flow is checked end to end (see "Debug launch options" in `mac/PORTING.md`), with a temp
/// `ToddTVDebugSupportDirectory` and placeholder sources.
///
/// One command per line; `#` starts a comment. Positions are points from the top-left corner of a window, as in
/// a screenshot taken at 1x.
///
///     wait <seconds>
///     toggle-fullscreen   switch modes and check the resulting window size
///     verify-video   wait for a visible video frame and advancing playback
///     click <main|settings|sheet> <x> <y>      a click, as the mouse makes it
///     hover <main|settings|sheet> <x> <y>      the pointer moves there: the AppKit view under it (a guide
///                                              row's shows) is told, without moving the real pointer
///     type <text>                              into the text field that has the keyboard
///     key <return|escape|tab|delete>
///     shot <name>                              writes `SHOT <name>`; waits for `<output>.<name>.ack` (20 s)
///     set <selection|search|play|guide> <value>  selection: all, favorites, group:<name>; play: a row number;
///                                              guide: a row number, whose show on now the guide selects
///     mode <channels|guide>                    the Channels | Guide switch
///     watch                                    the detail strip's Watch button, for the selected show
///     reload                                   what the Settings window does when it saves
///     close main                               closes the main window, as its close button does
///     quit                                     ToddTV > Quit (⌘Q)
///     waitfor <query> <value>                  up to 25 s, then FAIL
///     expect <query> <value>                   PASS or FAIL
///     note <query>                             writes the value to the report, as information
///
/// Queries: `channels` (all), `rows` (shown), `status`, `source`, `phase`, `selection`, `search`, `invites`
/// (the footer's add-provider prompt), `playing`, `playingrow` (the row of the playing channel, the one the list
/// tints, or `none`), `panel` (what the picture shows: connecting, playing, …), `card` (the programme the
/// now-playing card shows), `next` (the card's Next line), `mode`,
/// `guideselection` (`<channel>@<row>` for the show selected in the guide, `@none` when its channel is not one of
/// the rows), `groups`, `windows`.
///
/// Every time the app shuts down (`AppModel.shutDown`) the report gains a `NOTE  shutdown` line, so a script
/// that closes the window or quits shows how many times it ran.
@MainActor
enum DebugScript {
    private static var report: [String] = []
    private static var failures = 0

    static func run(file: URL, model: AppModel) {
        Task {
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                let main = NSApp.windows.first { $0.isVisible && $0.contentView != nil }
                for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    if line.isEmpty || line.hasPrefix("#") { continue }
                    await command(line, number: number + 1, model: model, main: main)
                }
            } else {
                fail("cannot read the script \(file.path)")
            }
            report.append(failures == 0 ? "DONE  all checks passed" : "DONE  \(failures) check(s) failed")
            write()
            exit(failures == 0 ? 0 : 1)  // not `terminate`: an open sheet would hold the quit
        }
    }

    // MARK: - Commands

    private static func verifyVideo(in window: NSWindow?) async {
        func surface(in view: NSView) -> PlayerLayerView? {
            if let video = view as? PlayerLayerView { return video }
            for child in view.subviews {
                if let video = surface(in: child) { return video }
            }
            return nil
        }

        for _ in 0..<80 {
            await pause(0.25)
            guard let root = window?.contentView, let view = surface(in: root),
                  !view.isHiddenOrHasHiddenAncestor, view.playerLayer.isReadyForDisplay,
                  let player = view.playerLayer.player, player.timeControlStatus == .playing,
                  let size = player.currentItem?.presentationSize, size.width > 0, size.height > 0
            else { continue }
            let start = player.currentTime().seconds
            await pause(1)
            let elapsed = player.currentTime().seconds - start
            if elapsed > 0.5, view.playerLayer.isReadyForDisplay, player.timeControlStatus == .playing {
                report.append("PASS  video \(size), advanced \(elapsed) seconds")
                return
            }
        }
        fail("No visible video with advancing playback")
    }

    private static func command(_ line: String, number: Int, model: AppModel, main: NSWindow?) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let name = parts[0]
        let rest = parts.count > 1 ? parts[1] : ""
        switch name {
        case "toggle-fullscreen":
            report.append("NOTE  toggling \(String(describing: main?.frame))"); write()
            guard let main else { return fail("No player window") }
            let wasFull = main.styleMask.contains(.fullScreen)
            main.toggleFullScreen(nil)
            await pause(2)
            guard main.styleMask.contains(.fullScreen) != wasFull,
                  let screen = main.screen, main.frame.width <= screen.frame.width * 2 else {
                return fail("Unexpected full-screen transition: \(main.frame)")
            }
            report.append("PASS  window \(main.frame)")
        case "verify-video":
            await verifyVideo(in: main)
        case "wait":
            await pause(Double(rest) ?? 1)
        case "click":
            let words = rest.split(separator: " ").map(String.init)
            guard words.count == 3, let x = Double(words[1]), let y = Double(words[2]),
                  let window = window(words[0], main: main)
            else { return fail("line \(number): cannot click \(rest) (no such window?)") }
            await click(at: NSPoint(x: x, y: window.frame.height - y), in: window)
        case "hover":
            let words = rest.split(separator: " ").map(String.init)
            guard words.count == 3, let x = Double(words[1]), let y = Double(words[2]),
                  let window = window(words[0], main: main)
            else { return fail("line \(number): cannot hover \(rest) (no such window?)") }
            hover(at: NSPoint(x: x, y: window.frame.height - y), in: window)
        case "type":
            guard let field = typingWindow(main: main)?.firstResponder as? NSTextView else {
                return fail("line \(number): no text field has the keyboard")
            }
            field.insertText(rest, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "key":
            await key(rest, main: main)
        case "shot":
            await shot(rest)
        case "set":
            set(rest, model: model, number: number)
        case "reload":
            model.reloadSources()
        case "mode":
            guard let mode = ["channels": LibraryMode.channels, "guide": .guide][rest] else {
                return fail("line \(number): no mode \(rest)")
            }
            model.setMode(mode)
        case "watch":
            guard let selection = model.guide.selection else { return fail("line \(number): no show is selected") }
            model.watch(selection.channel, selection.listing)
        case "close":
            guard let window = window(rest, main: main) else { return fail("line \(number): no window \(rest)") }
            report.append("NOTE  closing the \(rest) window")
            write()
            window.performClose(nil)
        case "quit":
            report.append("NOTE  quitting")
            write()
            NSApp.terminate(nil)
        case "note":
            report.append("NOTE  \(rest) is \(query(rest, model: model))")
            write()
        case "waitfor", "expect":
            let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard words.count == 2 else { return fail("line \(number): \(name) needs a query and a value") }
            if name == "waitfor" {
                var polls = 0
                while query(words[0], model: model) != words[1], polls < 125 {
                    await pause(0.2)
                    polls += 1
                }
            }
            let actual = query(words[0], model: model)
            if actual == words[1] {
                report.append("PASS  \(words[0]) is \(words[1])")
            } else {
                fail("\(words[0]) is \(actual), not \(words[1])  (line \(number))")
            }
            write()
        default:
            fail("line \(number): unknown command \(name)")
        }
    }

    private static func window(_ name: String, main: NSWindow?) -> NSWindow? {
        let visible = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        switch name {
        case "main": return main
        case "sheet": return visible.first { $0.isSheet }
        case "settings": return visible.first { $0 !== main && !$0.isSheet && $0.styleMask.contains(.titled) }
        default: return nil
        }
    }

    private static func set(_ rest: String, model: AppModel, number: Int) {
        let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let value = words.count > 1 ? words[1] : ""
        let library = model.library
        switch words.first {
        case "selection":
            library.sidebarSelection = value == "all" ? .allChannels : value == "favorites" ? .favorites
                : .group(String(value.dropFirst("group:".count)))
        case "search":
            library.searchText = value
            library.applySearchNow()
        case "play":
            let rows = library.library.rows
            if let row = Int(value), rows.count > row { library.clickChannel(rows[row]) }
        case "guide":
            let rows = library.library.rows
            if let row = Int(value), rows.count > row { model.guide.reveal(rows[row], service: model.player.programGuide) }
        default:
            fail("line \(number): cannot set \(rest)")
        }
    }

    private static func query(_ name: String, model: AppModel) -> String {
        let library = model.library
        switch name {
        case "channels": return String(library.summary.allCount)
        case "rows": return String(library.library.visibleCount)
        case "status": return library.sourceStatus
        case "source": return library.sourceName ?? "nil"
        case "phase": return String(describing: library.loadPhase)
        case "selection":
            switch library.sidebarSelection {
            case .allChannels: return "all"
            case .favorites: return "favorites"
            case .group(let name): return "group:\(name)"
            }
        case "search": return "\(library.searchText)"
        case "invites": return String(library.invitesToAddProvider)
        case "playing": return model.player.activeChannel?.name ?? "nothing"
        case "playingrow":
            guard let id = model.player.activeChannel?.id else { return "none" }
            return row(of: id, in: library.library.rows).map(String.init) ?? "none"
        case "card": return model.player.nowPlayingCard?.nowTitle ?? "none"
        case "next": return model.player.nowPlayingCard?.nextLine ?? "none"
        case "mode": return String(describing: model.mode)
        case "panel": return String(describing: model.player.screen.panel)
        case "guideselection":
            guard let selection = model.guide.selection else { return "nothing" }
            let row = row(of: selection.channel.id, in: library.library.rows).map(String.init) ?? "none"
            return "\(selection.channel.name)@\(row)"
        case "groups": return library.summary.groups.map(\.name).joined(separator: ",")
        case "windows":
            return NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
                .map { $0.isSheet ? "sheet" : ($0.title.isEmpty ? "untitled" : $0.title) }.joined(separator: ",")
        default: return "unknown query \(name)"
        }
    }

    private static func row(of id: UUID, in rows: ChannelRows) -> Int? {
        for row in 0..<rows.count where rows[row].id == id { return row }
        return nil
    }

    /// `AppModel.shutDown` ran: one line per run, written at once (the app is about to exit).
    static func noteShutDown() {
        guard DebugLaunch.script != nil else { return }
        report.append("NOTE  shutdown")
        write()
    }

    // MARK: - Events, waiting, reporting

    /// A click on `point` (window coordinates), through the event queue like a real one, so a table's mouse-down
    /// can track the mouse until it finds the mouse-up.
    private static func click(at point: NSPoint, in window: NSWindow) async {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await pause(0.3)
        func event(_ type: NSEvent.EventType, pressure: Float) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: pressure)
        }
        guard let down = event(.leftMouseDown, pressure: 1), let up = event(.leftMouseUp, pressure: 0) else { return }
        NSApp.postEvent(down, atStart: false)
        await pause(0.1)
        NSApp.postEvent(up, atStart: false)
        await pause(0.2)
    }

    /// A mouse-moved event at `point` (window coordinates), handed to the view under it. A posted one would go to
    /// whatever view the real pointer is over.
    private static func hover(at point: NSPoint, in window: NSWindow) {
        guard let content = window.contentView, let view = content.superview?.hitTest(point) ?? content.hitTest(point),
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return }
        view.mouseMoved(with: event)
        report.append("NOTE  hover reached \(type(of: view))")
    }

    /// Where the keyboard goes: a sheet if one is open (it is the key window of its parent), else the key window.
    private static func typingWindow(main: NSWindow?) -> NSWindow? {
        window("sheet", main: main) ?? NSApp.keyWindow
    }

    private static func key(_ name: String, main: NSWindow?) async {
        let codes: [String: (UInt16, String)] = [
            "return": (36, "\r"), "escape": (53, "\u{1B}"), "tab": (48, "\t"), "delete": (51, "\u{7F}"),
        ]
        guard let window = typingWindow(main: main), let (code, characters) = codes[name] else {
            return fail("cannot press \(name)")
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            {
                NSApp.sendEvent(event)
            }
        }
        await pause(0.15)
    }

    private static func shot(_ name: String) async {
        guard let output = DebugLaunch.outputFile else { return }
        await pause(0.8)  // animations settle
        report.append("SHOT \(name)")
        write()
        let ack = URL(fileURLWithPath: output.path + ".\(name).ack")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: ack.path) {
            await pause(0.2)
        }
        if !FileManager.default.fileExists(atPath: ack.path) { fail("nobody acknowledged the screenshot \(name)") }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func fail(_ text: String) {
        failures += 1
        report.append("FAIL  \(text)")
        write()
    }

    private static func write() {
        guard let url = DebugLaunch.outputFile else { return }
        try? (report.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
