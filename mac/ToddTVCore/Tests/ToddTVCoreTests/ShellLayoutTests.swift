import Testing
@testable import ToddTVCore

@Suite struct ShellLayoutTests {
    @Test func theChannelListIsASidebarPlusAColumn() {
        #expect(ShellLayout.panelWidth(mode: .channels, showsSidebar: true, windowWidth: 1280) == 501)
        #expect(ShellLayout.panelWidth(mode: .channels, showsSidebar: false, windowWidth: 1280) == 300)
    }

    @Test func theGuideFillsTheWindowLeavingTheMargins() {
        #expect(ShellLayout.panelWidth(mode: .guide, showsSidebar: true, windowWidth: 1280) == 1260)
        #expect(ShellLayout.panelWidth(mode: .guide, showsSidebar: false, windowWidth: 1280) == 1260)
        #expect(ShellLayout.panelWidth(mode: .guide, showsSidebar: false, windowWidth: 5) == 0)
    }

    @Test func thePictureStartsPastThePanelOnlyWhileTheChannelListShows() {
        #expect(ShellLayout.videoLeadingInset(mode: .channels, showsSidebar: true, isFullscreen: false) == 511)
        #expect(ShellLayout.videoLeadingInset(mode: .channels, showsSidebar: false, isFullscreen: false) == 310)
        #expect(ShellLayout.videoLeadingInset(mode: .guide, showsSidebar: true, isFullscreen: false) == 0)
        #expect(ShellLayout.videoLeadingInset(mode: .channels, showsSidebar: true, isFullscreen: true) == 0)
    }

    @Test func chromeAlwaysShowsInAWindow() {
        #expect(FullscreenChrome.isVisible(isFullscreen: false, secondsSinceActivity: 600, isPointerOverChrome: false, isPopoverOpen: false))
    }

    @Test func chromeHidesThreeSecondsAfterTheLastMovementInFullScreen() {
        func visible(_ seconds: Double, over: Bool = false, popover: Bool = false) -> Bool {
            FullscreenChrome.isVisible(isFullscreen: true, secondsSinceActivity: seconds, isPointerOverChrome: over, isPopoverOpen: popover)
        }
        #expect(visible(0))
        #expect(visible(2.9))
        #expect(!visible(3))
        #expect(!visible(30))
        #expect(visible(30, over: true), "resting the pointer on it keeps it")
        #expect(visible(30, popover: true), "an open popover keeps it")
    }
}
