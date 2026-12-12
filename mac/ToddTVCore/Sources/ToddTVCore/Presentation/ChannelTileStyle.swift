import Foundation

/// How a channel without a logo is drawn in its tile: its initials on a colour picked from its name.
public enum ChannelTileStyle {
    /// Tile colours as sRGB hex. White text on each reaches a 4.5:1 contrast ratio (a test checks it).
    public static let palette: [UInt32] = [
        0x5E5CE6, 0xC2504A, 0x227E8F, 0x887152, 0x3B7C96, 0xA34DCE,
        0xA66706, 0x1F852F, 0x0973DE, 0xDB2F52, 0x737377, 0x24836C,
    ]

    /// The same name always gets the same colour, in every run (`Hasher` is seeded per launch, so it is not
    /// used): FNV-1a over the trimmed name's UTF-8 bytes.
    public static func colorIndex(for name: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.trimmed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(palette.count))
    }

    public static func color(for name: String) -> UInt32 {
        palette[colorIndex(for: name)]
    }

    /// Up to two upper-case characters: the first letters of the first two words ("3ABN Canada" is "3C"), or
    /// the first two characters of a single word ("CNN" is "CN"). Punctuation does not count. "TV" when nothing
    /// is left.
    public static func initials(for name: String) -> String {
        let cleaned = name.filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
        let words = cleaned.split(whereSeparator: \.isWhitespace)
        let letters: [Character]
        switch words.count {
        case 0: return "TV"
        case 1: letters = Array(words[0].prefix(2))
        default: letters = [words[0].first!, words[1].first!]
        }
        return String(letters).uppercased()
    }
}
