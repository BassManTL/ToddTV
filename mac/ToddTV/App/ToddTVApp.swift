import AppKit
import SwiftUI

@main
struct ToddTVApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("ToddTV", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 960, minHeight: 600)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await model.start() }
                .onAppear { appDelegate.onTerminate = { [model] in model.shutDown() } }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .commands {
            // Replaces the standard Show Sidebar item, which only fits windows built on a navigation split view.
            CommandGroup(replacing: .sidebar) {
                Button(model.showsSidebar ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(model.isFullscreen)
            }
            CommandGroup(after: .textEditing) {
                Button("Find Channels") { model.focusSearch() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(model.isFullscreen)
            }
        }

        // ToddTV > Settings… (⌘,). The sources the person saves there reload the channel list.
        Settings {
            SettingsView(onSourcesChanged: { [model] in model.reloadSources() })
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Quits with the main window, like the Windows app (`WindowHost` asks for it when the window closes, even with
/// the Settings window open), and gives the model a chance to stop playback.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (@MainActor () -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A video app: menus, popovers and alerts follow the window's dark look.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { onTerminate?() }
    }
}
