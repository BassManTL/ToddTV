import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaybackGuideLayoutTests {
    private func display(now: String? = nil, next: String? = nil) -> ProgramGuideDisplayState {
        ProgramGuideDisplayState(
            nowText: now.map { "Now: \($0)" }, nowTitle: now, elapsedText: now == nil ? nil : "5m elapsed",
            nextText: next.map { "Next 1:00 PM: \($0)" }, nextTitle: next)
    }

    // MARK: Column spans

    @Test func noGuideHidesThePanelAndTheTitleTakesBothColumns() {
        let layout = ProgramGuideLayout(display: nil)
        #expect(!layout.showsPanel)
        #expect(!layout.showsNow)
        #expect(!layout.showsNext)
        #expect(layout.titleColumnSpan == 2)
    }

    @Test func nowAndNextShareThePanel() {
        let layout = ProgramGuideLayout(display: display(now: "News", next: "Weather"))
        #expect(layout.showsPanel)
        #expect(layout.showsNow)
        #expect(layout.showsNext)
        #expect(layout.titleColumnSpan == 1)
        #expect(layout.nowColumnSpan == 1)
        #expect(layout.nextColumn == 1)
        #expect(layout.nextColumnSpan == 1)
    }

    @Test func nowAloneTakesTheWholePanel() {
        let layout = ProgramGuideLayout(display: display(now: "News"))
        #expect(layout.showsPanel)
        #expect(layout.showsNow)
        #expect(!layout.showsNext)
        #expect(layout.titleColumnSpan == 1)
        #expect(layout.nowColumnSpan == 2)
    }

    @Test func nextAloneMovesToTheFirstColumnAndTakesTheWholePanel() {
        let layout = ProgramGuideLayout(display: display(next: "Weather"))
        #expect(layout.showsPanel)
        #expect(!layout.showsNow)
        #expect(layout.showsNext)
        #expect(layout.titleColumnSpan == 1)
        #expect(layout.nextColumn == 0)
        #expect(layout.nextColumnSpan == 2)
    }

    @Test func anEmptyDisplayHidesThePanel() {
        let layout = ProgramGuideLayout(display: ProgramGuideDisplayState())
        #expect(!layout.showsPanel)
        #expect(layout.titleColumnSpan == 2)
    }

    @Test func layoutFollowsTheRealDisplayText() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let current = ProgramListing(title: "Midday News", start: now.addingTimeInterval(-600), stop: now.addingTimeInterval(600))
        let upcoming = ProgramListing(title: "Weather", start: now.addingTimeInterval(600), stop: now.addingTimeInterval(1200))

        let both = ProgramGuideLayout(display: ProgramGuideDisplay.make(listings: [current, upcoming], now: now))
        #expect(both.showsNow && both.showsNext)
        let onlyNow = ProgramGuideLayout(display: ProgramGuideDisplay.make(listings: [current], now: now))
        #expect(onlyNow.showsNow && !onlyNow.showsNext && onlyNow.nowColumnSpan == 2)
        let onlyNext = ProgramGuideLayout(display: ProgramGuideDisplay.make(listings: [upcoming], now: now))
        #expect(!onlyNext.showsNow && onlyNext.showsNext && onlyNext.nextColumn == 0)
        let neither = ProgramGuideLayout(display: ProgramGuideDisplay.make(listings: [], now: now))
        #expect(!neither.showsPanel)
    }

    @Test func theMarginsAreTheXamlOnes() {
        #expect(ProgramGuideLayout.panelLeadingMargin == 24)
        #expect(ProgramGuideLayout.textGap == 12)
    }

    // MARK: Star columns

    @Test func theHeaderGivesTheGuideTwoThirdsUpToItsMaximum() {
        // 900 wide: 1* = 300, 2* = 600 which is over 520, so the guide stops at 520 and the title gets 380.
        let widths = StarColumn.widths(ProgramGuideLayout.headerColumns, total: 900)
        #expect(widths == [380, 520])
    }

    @Test func theHeaderSplitsOneToTwoWhenThereIsRoom() {
        let widths = StarColumn.widths(ProgramGuideLayout.headerColumns, total: 600)
        #expect(widths.count == 2)
        #expect(abs(widths[0] - 200) < 0.0001)
        #expect(abs(widths[1] - 400) < 0.0001)
    }

    @Test func theTitleColumnKeepsItsMinimumWidth() {
        // 150 wide: 1* = 50 is under 140, so the title gets 140 and the guide the remaining 10.
        let widths = StarColumn.widths(ProgramGuideLayout.headerColumns, total: 150)
        #expect(widths == [140, 10])
    }

    @Test func aTinyHeaderNeverGoesNegative() {
        let widths = StarColumn.widths(ProgramGuideLayout.headerColumns, total: 100)
        #expect(widths == [140, 0])
    }

    @Test func thePanelSplitsThreeToTwoAndAHalf() {
        let widths = StarColumn.widths(ProgramGuideLayout.panelColumns, total: 550)
        #expect(abs(widths[0] - 300) < 0.0001)
        #expect(abs(widths[1] - 250) < 0.0001)
    }

    @Test func equalWeightsShareEvenly() {
        #expect(StarColumn.widths([StarColumn(weight: 1), StarColumn(weight: 1)], total: 101) == [50.5, 50.5])
    }

    @Test func zeroWidthGivesZeroWidths() {
        #expect(StarColumn.widths(ProgramGuideLayout.panelColumns, total: 0) == [0, 0])
    }

    @Test func noColumnsGiveNoWidths() {
        #expect(StarColumn.widths([], total: 100).isEmpty)
    }

    @Test func aMaximumFreesSpaceForTheOthers() {
        let columns = [StarColumn(weight: 1), StarColumn(weight: 1, maxWidth: 100), StarColumn(weight: 1)]
        let widths = StarColumn.widths(columns, total: 600)
        #expect(widths == [250, 100, 250])
    }
}
