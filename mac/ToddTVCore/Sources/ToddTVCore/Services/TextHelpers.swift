import Foundation

extension String {
    /// .NET `string.IsNullOrWhiteSpace` for a non-nil string.
    public var isBlank: Bool {
        allSatisfy { $0.isWhitespace || $0.isNewline }
    }

    /// .NET `Trim()`.
    public var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Port of `Compatibility.SplitAndTrim`: split, trim each part, drop empty parts.
    public func splitAndTrim(_ separator: Character) -> [String] {
        split(separator: separator, omittingEmptySubsequences: true)
            .map { String($0).trimmed }
            .filter { !$0.isEmpty }
    }

    /// .NET `Contains(text, StringComparison.OrdinalIgnoreCase)`. An empty `text` matches.
    public func containsIgnoringCase(_ text: String) -> Bool {
        text.isEmpty || range(of: text, options: [.caseInsensitive]) != nil
    }
}

extension Optional where Wrapped == String {
    /// .NET `string.IsNullOrWhiteSpace`.
    public var isNilOrBlank: Bool {
        self?.isBlank ?? true
    }
}
