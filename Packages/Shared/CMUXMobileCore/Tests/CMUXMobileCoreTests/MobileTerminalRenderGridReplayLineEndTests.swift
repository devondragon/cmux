import Foundation
import Testing
@testable import CMUXMobileCore

/// Fork: printed spaces are content. They end up in copied text, and a row full
/// of them becomes two joined rows when the grid gets narrower.
@Suite("Render grid replay: the end of a short line")
struct MobileTerminalRenderGridReplayLineEndTests {
    private static let erase = "\u{1B}[K"

    @Test("A short line ends with an erase, not with printed spaces",
          arguments: [MobileTerminalRenderGridFrame.Screen.primary, .alternate])
    func shortLinesAreErasedToTheirEnd(screen: MobileTerminalRenderGridFrame.Screen) throws {
        let vt = try replay(MobileTerminalRenderGridFrame(
            surfaceID: "terminal-a",
            stateSeq: 1,
            columns: 6,
            rows: 3,
            // The first one leaves a single free column.
            rowSpans: [.init(row: 0, column: 0, text: "alpha"), .init(row: 2, column: 0, text: "$")],
            activeScreen: screen,
            scrollbackRows: 2,
            scrollbackSpans: [.init(row: 0, column: 0, text: "old")]
        ))

        for line in ["old\u{1B}[4G", "alpha\u{1B}[6G", "$\u{1B}[2G"] {
            #expect(vt.contains(line + Self.erase))
        }
        #expect(vt.components(separatedBy: Self.erase).count - 1 == 5, "Every line is erased, also an empty one")
        // The cursor shape commands are the only ones with a space in them.
        #expect(!vt.replacingOccurrences(of: " q", with: "").contains(" "))
    }

    @Test("Printed or colored cells at the end of a line are still printed, and the erase uses the default style")
    func styledTrailingCellsStay() throws {
        let vt = try replay(MobileTerminalRenderGridFrame(
            surfaceID: "terminal-a",
            stateSeq: 1,
            columns: 8,
            rows: 1,
            styles: [.init(id: 0, background: "#101010"), .init(id: 1, background: "#0000FF")],
            rowSpans: [.init(row: 0, column: 2, styleID: 1, text: "bar  ")]
        ))

        // The gap before the bar, the bar with its two blank cells, then the rest.
        #expect(vt.contains(
            "\u{1B}[1G  \u{1B}[3G\u{1B}[0;48;2;0;0;255mbar  " +
            "\u{1B}[0;48;2;16;16;16m\u{1B}[8G" + Self.erase
        ))
    }

    @Test("A full-width line isn't erased", arguments: ["12345678", "123456界"])
    func fullWidthLineIsNotErased(text: String) throws {
        let vt = try replay(MobileTerminalRenderGridFrame(
            surfaceID: "terminal-a",
            stateSeq: 1,
            columns: 8,
            rows: 1,
            rowSpans: [.init(row: 0, column: 0, text: text, cellWidth: 8)]
        ))

        #expect(!vt.contains(Self.erase))
    }

    @Test("The erase starts after a wide character")
    func eraseStartsAfterAWideCharacter() throws {
        let vt = try replay(MobileTerminalRenderGridFrame(
            surfaceID: "terminal-a",
            stateSeq: 1,
            columns: 8,
            rows: 1,
            rowSpans: [.init(row: 0, column: 0, text: "界", cellWidth: 2)]
        ))

        #expect(vt.contains("界\u{1B}[3G" + Self.erase))
    }

    private func replay(_ frame: MobileTerminalRenderGridFrame) throws -> String {
        try #require(String(data: frame.vtReplacementBytes(), encoding: .utf8))
    }
}
