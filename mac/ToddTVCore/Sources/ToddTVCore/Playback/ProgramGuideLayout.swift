import Foundation

/// Where the header's pieces go. Port of the `Grid.SetColumn` and `SetColumnSpan` calls in
/// `UpdateProgramGuideDisplay` and `ClearProgramGuideDisplay`.
///
/// The header is a two-column grid (the title, and the guide panel in column 1). The guide panel is a
/// two-column grid of its own (the "now" row and the "next" text).
public struct ProgramGuideLayout: Sendable, Equatable {
    /// The guide panel shows in the header's second column. When it does, the title keeps only the first.
    public var showsPanel: Bool
    public var showsNow: Bool
    public var showsNext: Bool
    /// `Grid.SetColumnSpan(CurrentTitle, ...)`: 2 with no guide panel, 1 with one.
    public var titleColumnSpan: Int
    /// `Grid.SetColumnSpan(NowProgramRow, ...)`: the whole panel when there is no "next".
    public var nowColumnSpan: Int
    /// `Grid.SetColumn(NextProgram, ...)`: the first column when there is no "now".
    public var nextColumn: Int
    /// `Grid.SetColumnSpan(NextProgram, ...)`: the whole panel when there is no "now".
    public var nextColumnSpan: Int

    /// `nil` hides the panel (`ClearProgramGuideDisplay`).
    public init(display: ProgramGuideDisplayState?) {
        let hasNow = display?.nowText != nil
        let hasNext = display?.nextText != nil
        showsPanel = display != nil && (hasNow || hasNext)
        showsNow = showsPanel && hasNow
        showsNext = showsPanel && hasNext
        titleColumnSpan = showsPanel ? 1 : 2
        nowColumnSpan = hasNext ? 1 : 2
        nextColumn = hasNow ? 1 : 0
        nextColumnSpan = hasNow ? 1 : 2
    }

    /// The header grid (`*` with `MinWidth="140"`, `2*` with `MaxWidth="520"`).
    public static let headerColumns = [
        StarColumn(weight: 1, minWidth: 140),
        StarColumn(weight: 2, maxWidth: 520),
    ]
    /// The guide panel grid (`3*`, `2.5*`).
    public static let panelColumns = [
        StarColumn(weight: 3),
        StarColumn(weight: 2.5),
    ]
    /// The guide panel's left margin in the header grid.
    public static let panelLeadingMargin = 24.0
    /// The left margin of the "next" text, and of the elapsed time after the "now" text.
    public static let textGap = 12.0
}

/// One `*` column of a WPF `Grid`, with its `MinWidth` and `MaxWidth`.
public struct StarColumn: Sendable, Equatable {
    public var weight: Double
    public var minWidth: Double
    public var maxWidth: Double

    public init(weight: Double, minWidth: Double = 0, maxWidth: Double = .infinity) {
        self.weight = weight
        self.minWidth = minWidth
        self.maxWidth = maxWidth
    }

    /// WPF's star sizing: share `total` by weight, then pin columns that fall outside their limits and share
    /// what is left among the rest. Minimum violations are pinned first, or maximum violations when the
    /// minimums are all met (`Grid.ResolveStar`).
    public static func widths(_ columns: [StarColumn], total: Double) -> [Double] {
        var widths = [Double](repeating: 0, count: columns.count)
        var open = Array(columns.indices)
        var remaining = max(total, 0)

        while !open.isEmpty {
            let weightSum = open.reduce(0) { $0 + columns[$1].weight }
            guard weightSum > 0 else { break }
            var proposed: [Int: Double] = [:]
            var clamped: [Int: Double] = [:]
            var violation = 0.0
            for index in open {
                let share = remaining * columns[index].weight / weightSum
                let value = min(max(share, columns[index].minWidth), columns[index].maxWidth)
                proposed[index] = share
                clamped[index] = value
                violation += value - share
            }

            var pinned: [Int]
            if violation > 0 {
                pinned = open.filter { clamped[$0]! > proposed[$0]! }
            } else if violation < 0 {
                pinned = open.filter { clamped[$0]! < proposed[$0]! }
            } else {
                pinned = open
            }
            if pinned.isEmpty { pinned = open }
            for index in pinned {
                widths[index] = clamped[index]!
                remaining -= clamped[index]!
            }
            open.removeAll { pinned.contains($0) }
            remaining = max(remaining, 0)
        }
        return widths
    }
}
