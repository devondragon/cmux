import CMUXMobileCore
import CmuxTerminal
import Foundation
import GhosttyKit
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: two real terminals. One is the host's, the other mirrors it from a
/// replay, as on a paired Mac.
@MainActor
@Suite("A mirrored terminal's lines after a replay", .serialized, .timeLimit(.minutes(1)))
struct MirroredTerminalReplayLineTests {
    @Test("Lines stay separate and as long as on the host, also after size changes and new output")
    func linesMatchTheHost() async throws {
        let host = try CloudRestoreReplayFixture(bindSurface: false)
        let mirror = try CloudRestoreReplayFixture(bindSurface: false)
        defer { host.close(); mirror.close() }
        for terminal in [host, mirror] { try await terminal.setGrid(columns: 60, rows: 12) }

        try output("one\r\ntwo  gap\r\n\u{754C}\r\n$ echo", to: host)
        try output(replay(of: host), to: mirror)
        let replayed = try text(of: mirror)
        #expect(replayed == ["one", "two  gap", "\u{754C}", "$ echo"])

        for terminal in [host, mirror] { try await terminal.setGrid(columns: 40, rows: 12) }
        let narrowed = try text(of: mirror)
        #expect(try narrowed == text(of: host))

        for terminal in [host, mirror] { try output("\r\nfrom-laptop\r\nfrom-host\r\n$ echo", to: terminal) }
        let overwritten = try text(of: mirror)
        #expect(try overwritten == text(of: host))

        for terminal in [host, mirror] { try await terminal.setGrid(columns: 60, rows: 12) }
        let widened = try text(of: mirror)
        #expect(try widened == text(of: host))
        #expect(widened == replayed + ["from-laptop", "from-host", "$ echo"])
    }

    @Test("Colors, full-width lines and history look the same, with nothing left from the old screen",
          arguments: [false, true])
    func screenLooksLikeTheHost(alternate: Bool) async throws {
        let host = try CloudRestoreReplayFixture(bindSurface: false)
        let mirror = try CloudRestoreReplayFixture(bindSurface: false)
        defer { host.close(); mirror.close() }
        for terminal in [host, mirror] { try await terminal.setGrid(columns: 40, rows: 6) }
        let full = String(repeating: "x", count: 40)

        try output("\u{1B}[41m" + Array(repeating: full, count: 12).joined(separator: "\r\n"), to: mirror)
        // Each short line follows a full-width colored one, whose color a new
        // row at the bottom would otherwise take over.
        try output((1...5).map { "\u{1B}[44m\(full)\u{1B}[0m\r\nline \($0)\r\n" }.joined(), to: host)
        try output("\r\n \u{1B}[42mbar   \u{1B}[0m  \u{1B}[7mend\u{1B}[0m\r\n\u{754C}", to: host)
        if alternate {
            try output("\u{1B}[?1049h\u{1B}[H\u{1B}[44m\u{1B}[K\u{1B}[0m\r\nmenu\r\n\u{1B}[42m a \u{1B}[0m b", to: host)
        }
        try output(replay(of: host), to: mirror)

        let expected = try frame(of: host), shown = try frame(of: mirror)
        #expect(MobileTerminalRenderGridVisualSnapshot(fullFrame: shown)
            == MobileTerminalRenderGridVisualSnapshot(fullFrame: expected))
        #expect(shown.activeScreen == (alternate ? .alternate : .primary))
        #expect(shown.scrollbackRows == expected.scrollbackRows)
        #expect(shown.scrollbackSpans.map(\.text) == expected.scrollbackSpans.map(\.text))
        #expect(shown.scrollbackSpans.map(\.column) == expected.scrollbackSpans.map(\.column))
    }

    private func frame(of terminal: CloudRestoreReplayFixture) throws -> MobileTerminalRenderGridFrame {
        try #require(terminal.surface.mobileRenderGridFrame(stateSeq: 0, scrollbackLines: 100)?.frame)
    }

    /// The bytes that a mirror writes to its terminal for the host's screen.
    private func replay(of host: CloudRestoreReplayFixture) throws -> Data {
        MobileTerminalRenderGridReplay(try frame(of: host)).patchBytes()
    }

    private func output(_ text: String, to terminal: CloudRestoreReplayFixture) throws {
        try output(Data(text.utf8), to: terminal)
    }

    /// Returns when Ghostty has parsed the bytes.
    private func output(_ bytes: Data, to terminal: CloudRestoreReplayFixture) throws {
        let runtime = try #require(terminal.surface.surface)
        bytes.map { CChar(bitPattern: $0) }.withUnsafeBufferPointer {
            ghostty_surface_process_output(runtime, $0.baseAddress, UInt($0.count))
        }
    }

    /// Lines as they are copied: soft-wrapped rows are one line, and printed
    /// spaces at the end count.
    private func text(of terminal: CloudRestoreReplayFixture) throws -> [String] {
        var lines = try #require(terminal.surface.readText(region: .screen)).components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        return lines
    }
}
