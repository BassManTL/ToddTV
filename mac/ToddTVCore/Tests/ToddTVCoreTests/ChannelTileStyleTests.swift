import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ChannelTileStyleTests {
    // MARK: Initials

    @Test(arguments: [
        ("3ABN Canada", "3C"),
        ("BBC One", "BO"),
        ("00s Replay", "0R"),
        ("CNN", "CN"),
        ("A&E", "AE"),
        ("3TV", "3T"),
        ("a", "A"),
        ("  spaced   out  name ", "SO"),
        ("Sky (HD) Sports", "SH"),
    ])
    func initialsUseTheFirstTwoWordsOrTheFirstTwoCharacters(name: String, initials: String) {
        #expect(ChannelTileStyle.initials(for: name) == initials)
    }

    @Test func aNameWithNothingToShowGetsTV() {
        #expect(ChannelTileStyle.initials(for: "") == "TV")
        #expect(ChannelTileStyle.initials(for: "   ") == "TV")
        #expect(ChannelTileStyle.initials(for: "***") == "TV")
    }

    @Test func nonLatinNamesKeepTheirLetters() {
        #expect(ChannelTileStyle.initials(for: "Россия 24") == "Р2")
        #expect(ChannelTileStyle.initials(for: "央视") == "央视")
    }

    // MARK: Colour

    @Test func theColourIsStableForAName() {
        // These indexes are what the hash gives; if they change, every tile changes colour. Pinned on purpose.
        #expect(ChannelTileStyle.colorIndex(for: "BBC One") == ChannelTileStyle.colorIndex(for: "BBC One"))
        #expect(ChannelTileStyle.colorIndex(for: "BBC One") == ChannelTileStyle.colorIndex(for: "  BBC One "))
        #expect(ChannelTileStyle.colorIndex(for: "") == Int(0xcbf2_9ce4_8422_2325 % UInt64(ChannelTileStyle.palette.count)))
        #expect(ChannelTileStyle.colorIndex(for: "a") == Int(0xaf63_dc4c_8601_ec8c % UInt64(ChannelTileStyle.palette.count)))
    }

    @Test func colourIndexesStayInsideThePalette() {
        for index in 0..<2_000 {
            let value = ChannelTileStyle.colorIndex(for: "Channel \(index)")
            #expect(ChannelTileStyle.palette.indices.contains(value))
        }
    }

    @Test func namesSpreadAcrossThePalette() {
        let used = Set((0..<500).map { ChannelTileStyle.colorIndex(for: "Channel \($0)") })
        #expect(used.count == ChannelTileStyle.palette.count)
    }

    @Test func whiteTextOnEveryTileColourReachesFourAndAHalfToOne() {
        for hex in ChannelTileStyle.palette {
            #expect(whiteContrast(on: hex) >= 4.5, "0x\(String(hex, radix: 16))")
        }
    }

    /// WCAG contrast ratio of white text on an sRGB colour.
    private func whiteContrast(on hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear((hex >> 16) & 0xFF) + 0.7152 * linear((hex >> 8) & 0xFF) + 0.0722 * linear(hex & 0xFF)
        return 1.05 / (luminance + 0.05)
    }
}
