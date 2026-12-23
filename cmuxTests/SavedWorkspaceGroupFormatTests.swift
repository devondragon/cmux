import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Saved groups never expire, so every later build must read the files that this
/// format version wrote. If this test fails, files that people already have can
/// no longer be read: fix the snapshot types or migrate the file. Do not
/// regenerate the fixture to make it pass.
@Suite struct SavedWorkspaceGroupFormatTests {
    private let groupId = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

    @Test func readsAVersionOneFile() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-saved-group-format-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileName = "\(groupId.uuidString).json"
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SavedWorkspaceGroups/\(fileName)")
        try FileManager.default.copyItem(at: fixture, to: folder.appendingPathComponent(fileName))

        let saved = try await SavedWorkspaceGroupStore<SessionWindowSnapshot>(directory: folder).load(id: groupId)

        #expect(saved.id == groupId)
        #expect(saved.name == "Tribe")
        #expect(saved.workspaceCount == 2)
        #expect(!saved.closedItsWindow)
        #expect(saved.savedAt == Date(timeIntervalSinceReferenceDate: 819_500_000.5))
        let window = saved.snapshot.tabManager
        let group = try #require(window.workspaceGroups?.first)
        #expect(group.id == groupId)
        #expect(group.name == "Tribe")
        #expect(group.isPinned == true)
        #expect(!group.isCollapsed)
        #expect(group.customColor == "#112233")
        #expect(group.iconSymbol == "star.fill")
        #expect(window.selectedWorkspaceIndex == 1)
        #expect(window.workspaces.map(\.customTitle) == ["Docs", "API"])
        #expect(window.workspaces.allSatisfy { $0.groupId == groupId })
        #expect(group.anchorWorkspaceId == window.workspaces[0].workspaceId)
        #expect(window.workspaces[0].dock?.panels.map(\.type) == [.terminal])

        let workspace = window.workspaces[1]
        #expect(workspace.currentDirectory == "/Users/example/projects/api")
        #expect(workspace.panels.map(\.type) == [.terminal, .markdown, .browser, .terminal])
        guard case .split(let split) = workspace.layout,
              case .pane(let first) = split.first, case .pane(let second) = split.second else {
            Issue.record("The split is gone")
            return
        }
        #expect(split.orientation == .horizontal)
        #expect(split.dividerPosition == 0.5)
        #expect(first.panelIds.count == 3)
        #expect(second.panelIds == [workspace.panels[3].id])

        let terminal = try #require(workspace.panels[0].terminal)
        #expect(terminal.scrollback == "$ make test\r\nok\r\n")
        #expect(terminal.wasAgentRunning == true)
        #expect(terminal.agent?.kind == .codex)
        #expect(terminal.agent?.sessionId == "example-session")
        #expect(terminal.agent?.launchCommand?.arguments == ["/usr/local/bin/codex"])
        #expect(workspace.panels[1].markdown?.filePath == "/Users/example/projects/api/notes.md")
        #expect(workspace.panels[2].browser?.urlString == "http://127.0.0.1:9/page")
    }
}
