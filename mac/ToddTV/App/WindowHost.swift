import AppKit
import SwiftUI

/// Reaches the window that hosts the SwiftUI content: sets it up (full-size content under a transparent title
/// bar, black, dark), follows full screen, and watches the keyboard and the pointer for the things SwiftUI
/// cannot see once the library's views are gone in full screen.
struct WindowHost: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.model = model
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.model = model
    }

    static func dismantleNSView(_ view: HostView, coordinator: ()) {
        view.detach()
    }

    final class HostView: NSView {
        weak var model: AppModel?
        private weak var attachedWindow: NSWindow?
        private var eventMonitor: Any?
        private var isQuitting = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                attach(to: window)
            } else {
                detach()
            }
        }

        private func attach(to window: NSWindow) {
            guard attachedWindow !== window else { return }
            detach()
            attachedWindow = window
            window.contentMinSize = NSSize(width: 960, height: 600)
            // Recover an oversized frame restored after a previous layout failure.
            if let screen = window.screen, window.frame.width > screen.frame.width * 2 {
                window.setFrame(screen.visibleFrame, display: false)
            }

            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(hex: 0x050506)
            window.appearance = NSAppearance(named: .darkAqua)
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.acceptsMouseMovedEvents = true

            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(fullscreenChanged), name: NSWindow.willEnterFullScreenNotification, object: window)
            center.addObserver(
                self, selector: #selector(fullscreenChanged), name: NSWindow.didEnterFullScreenNotification, object: window)
            center.addObserver(
                self, selector: #selector(fullscreenChanged), name: NSWindow.didExitFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
            model?.fullscreenChanged(window.styleMask.contains(.fullScreen))

            // Esc leaves full screen even when nothing has keyboard focus: SwiftUI's `onKeyPress` only fires
            // for a focused view, and in full screen the library and its focusable views are gone. A local
            // monitor sees every key-down of the app before any view does. Mouse movement wakes the pill and
            // card.
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel]
            ) { [weak self] event in
                let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return consumed ? nil : event
            }

            #if DEBUG
            if DebugLaunch.entersFullscreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak window] in
                    if let window, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                }
            }
            #endif
        }

        func detach() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            NotificationCenter.default.removeObserver(self)
            attachedWindow = nil
        }

        @objc private func fullscreenChanged(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            if notification.name == NSWindow.didExitFullScreenNotification {
                // Restore the panel after AppKit finishes restoring the window frame.
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let window, !window.styleMask.contains(.fullScreen) else { return }
                    self?.model?.fullscreenChanged(false)
                }
            } else {
                model?.fullscreenChanged(true)
            }
        }

        /// The main window is closing: ToddTV quits, as the Windows app does when its window closes
        /// (`Window_Closing`). Quitting after the last window closes is not enough, because the Settings window
        /// may still be open, and the stream would play on with no window to stop it. A sheet open in Settings
        /// (the account or playlist editor) would hold the quit, as it holds ⌘Q, so the windows are told not to.
        /// Quitting runs `AppModel.shutDown()` once, from `applicationWillTerminate`, as ⌘Q does.
        @objc private func windowWillClose(_ notification: Notification) {
            // Quitting closes the window again; once is enough.
            guard !isQuitting else { return }
            isQuitting = true
            for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
            NSApp.terminate(nil)
        }

        /// Returns true when the event is used up.
        private func handle(_ event: NSEvent) -> Bool {
            guard let window = attachedWindow, event.window === window else { return false }
            model?.noteActivity()
            if event.type == .keyDown, event.keyCode == 53, window.styleMask.contains(.fullScreen),
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
                window.toggleFullScreen(nil)
                return true
            }
            return false
        }
    }
}
