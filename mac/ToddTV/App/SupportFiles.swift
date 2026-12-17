import Foundation
import ToddTVCore

/// Where the app keeps its files: `~/Library/Application Support/ToddTV`. A Debug build can name another folder
/// (`ToddTVDebugSupportDirectory`), so a test run, a screenshot or the Settings window never reads or writes
/// the real `xtream.json` and `favorites.json`.
enum SupportFiles {
    static var directory: URL {
        #if DEBUG
        if let directory = DebugLaunch.supportDirectory { return directory }
        #endif
        return StartupCatalog.defaultApplicationSupportDirectory()
    }

    /// The sources the app loads, and the Settings window edits.
    static var sourcesFile: URL {
        directory.appendingPathComponent(SourcesSettingsFile.fileName)
    }
}
