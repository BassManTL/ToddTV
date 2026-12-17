import Foundation

/// Reads the source's name out of the status line the startup load writes ("Loading IPTV-org English…").
public enum SourceStatus {
    /// The name of the source a status text is about, or nil when it names none ("Added to favorites.").
    ///
    /// - "Loading <name>…" and "Could not load <name>." name the source being loaded.
    /// - "<name>" alone is the final text of the default and the demo catalogs.
    /// - "<name> — 2 accounts loaded" is the final text of the Xtream and configured sources.
    public static func sourceName(in status: String) -> String? {
        let text = status.trimmed
        if text.hasPrefix("Loading "), text.hasSuffix("…") {
            return nonEmpty(String(text.dropFirst("Loading ".count).dropLast()))
        }
        if text.hasPrefix("Could not load "), text.hasSuffix(".") {
            return nonEmpty(String(text.dropFirst("Could not load ".count).dropLast()))
        }
        if text == StartupCatalog.defaultLabel || text == StartupCatalog.demoLabel { return text }
        if let dash = text.range(of: " — ") {
            let name = String(text[..<dash.lowerBound])
            if name == StartupCatalog.xtreamLabel || name == StartupCatalog.configuredLabel { return name }
        }
        return nil
    }

    private static func nonEmpty(_ name: String) -> String? {
        let trimmed = name.trimmed
        return trimmed.isEmpty ? nil : trimmed
    }
}
