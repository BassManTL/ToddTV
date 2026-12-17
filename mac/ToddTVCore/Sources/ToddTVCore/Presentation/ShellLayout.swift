import Foundation

/// Which half of the floating panel is showing: the channel list, or the TV guide.
public enum LibraryMode: Equatable, Sendable {
    case channels
    case guide
}

/// The window's measurements, in points.
public enum ShellLayout {
    public static let sidebarWidth = 200.0
    public static let channelColumnWidth = 300.0
    /// The hairline between the sidebar and the next column.
    public static let dividerWidth = 1.0
    /// The panel's gap to the window's left and bottom edges (and right, in guide mode).
    public static let panelMargin = 10.0
    public static let panelTop = 46.0
    public static let cardGap = 16.0

    /// The panel's width in `windowWidth`. The channel list is a fixed width with the sidebar beside it; the
    /// guide takes the rest of the window.
    public static func panelWidth(mode: LibraryMode, showsSidebar: Bool, windowWidth: Double) -> Double {
        switch mode {
        case .channels:
            return showsSidebar ? sidebarWidth + dividerWidth + channelColumnWidth : channelColumnWidth
        case .guide:
            return max(windowWidth - 2 * panelMargin, 0)
        }
    }

    /// How far in from the window's left edge the picture's area starts: past the panel while the channel list
    /// shows, and not at all while the guide covers the window (the picture then sits behind the glass).
    public static func videoLeadingInset(mode: LibraryMode, showsSidebar: Bool, isFullscreen: Bool) -> Double {
        guard !isFullscreen, mode == .channels else { return 0 }
        return panelMargin + panelWidth(mode: mode, showsSidebar: showsSidebar, windowWidth: 0)
    }
}

/// When the pill and the now-playing card show.
public enum FullscreenChrome {
    /// How long the pointer must be still before they hide again.
    public static let idleDelay: TimeInterval = 3

    /// Always visible in a window. In full screen they show while the pointer moves or rests on them, and
    /// while a popover is open, and hide `idleDelay` after the last movement.
    public static func isVisible(
        isFullscreen: Bool, secondsSinceActivity: TimeInterval, isPointerOverChrome: Bool, isPopoverOpen: Bool
    ) -> Bool {
        !isFullscreen || isPointerOverChrome || isPopoverOpen || secondsSinceActivity < idleDelay
    }
}
