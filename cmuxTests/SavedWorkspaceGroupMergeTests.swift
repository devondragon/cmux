import CMUXAgentLaunch
import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What a save of an open group writes over the copy that is already there.
@Suite struct SavedWorkspaceGroupMergeTests {
    struct DetailChange: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let apply: @Sendable (inout SavedWorkspaceGroupCapture) -> Void
        let isSaved: @Sendable (SavedSidebarGroup) -> Bool

        /// A change to one of the group's own values.
        static func detail<Value: Equatable & Sendable>(
            _ name: String,
            _ path: WritableKeyPath<SessionWorkspaceGroupSnapshot, Value> & Sendable,
            _ value: Value
        ) -> DetailChange {
            DetailChange(
                testDescription: name,
                apply: { $0.group[keyPath: path] = value },
                isSaved: { $0.snapshot.tabManager.workspaceGroups?.first?[keyPath: path] == value }
            )
        }
    }

    enum SavedTerminal: CaseIterable, Sendable {
        case sameTabId, newTabId, inDock
    }

    /// How a tab with text leaves its place. The last three leave nothing behind, so its workspace closes.
    enum TabMove: CaseIterable, Sendable {
        case toOtherWorkspace, toNewWorkspace, toOtherDock, fromPaneToDock, fromDockToPane
        case lastTabToOtherWorkspace, lastTabToNewWorkspace, lastTabToOtherDock

        var closesWorkspace: Bool {
            [.lastTabToOtherWorkspace, .lastTabToNewWorkspace, .lastTabToOtherDock].contains(self)
        }
    }

    /// What a saved view of a workspace on another Mac has besides that workspace's own terminal.
    enum Beside: CaseIterable, Sendable {
        case nothing, tabOfAnotherMac, cloudTab, otherWorkspaceOfTheMac, paneWithoutAWorkspace, localTab, dockTab
    }

    private static let host = String(repeating: "ab", count: 32)

    private let groupId = UUID()
    private let savedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let capturedAt = Date(timeIntervalSinceReferenceDate: 810_000_000)

    // MARK: Which workspaces stay

    @Test func closedWorkspaceLeavesTheCopy() throws {
        let (a, b) = (workspace("A"), workspace("B"))

        let merged = try capture([a], departed: [b]).merged(into: copy([a, b]))

        #expect(try names(#require(merged)) == ["A"])
        #expect(merged?.workspaceCount == 1)
    }

    @Test func workspaceNeverSeenStays() throws {
        var a = workspace("A")
        let b = workspace("B", terminals: [SessionTerminalPanelSnapshot(scrollback: "b", agent: agent())])
        let earlier = copy([a, b])
        a.customDescription = "changed"

        let merged = try #require(try capture([a]).merged(into: earlier))

        #expect(names(merged) == ["A", "B"])
        #expect(merged.workspaceCount == 2)
        #expect(try encoded(merged.snapshot.tabManager.workspaces[1]) == encoded(b))
    }

    /// It cannot be matched with an open one, so nothing shows that it was closed.
    @Test func workspaceWithoutAStableIdStays() throws {
        let a = workspace("A")
        var old = workspace("Old")
        old.stableId = nil

        let merged = try capture([a, workspace("New")]).merged(into: copy([a, old]))

        #expect(try names(#require(merged)) == ["A", "New", "Old"])
    }

    @Test func lastWorkspaceStays() throws {
        let a = workspace("A")

        #expect(try capture([], departed: [a]).merged(into: copy([a])) == nil)
    }

    @Test func emptyGroupKeepsTheHeaderOfItsCopy() throws {
        let (a, b) = (workspace("A"), workspace("B"))
        var earlier = copy([a, b])
        earlier.snapshot.tabManager.workspaceGroups = [group(anchor: b, at: 1)]
        var capture = capture([], departed: [a, b])
        capture.group.name = "Renamed"

        let merged = try #require(try capture.merged(into: earlier))

        #expect(names(merged) == ["A", "B"])
        let saved = try savedGroup(merged)
        #expect(saved.name == "Renamed")
        #expect(saved.anchorMemberIndex == 1)
        #expect(saved.anchorWorkspaceId == b.workspaceId)
        #expect(saved.anchorWorkspaceProvenance == WorkspaceGroupAnchorProvenance.generated.rawValue)
        #expect(saved.anchorIsEmpty == nil)
    }

    @Test func nextWorkspaceReplacesTheClosedOne() throws {
        let a = workspace("A")

        let merged = try capture([workspace("C")], departed: [a]).merged(into: copy([a]))

        #expect(try names(#require(merged)) == ["C"])
    }

    @Test func groupSavedEmptyStaysEmpty() throws {
        #expect(try capture([]).merged(into: copy([])) == nil)
    }

    @Test func replacingKeepsNothing() throws {
        let b = workspace("B", terminals: [SessionTerminalPanelSnapshot(scrollback: "old", agent: agent())])
        var now = b
        now.panels[0].terminal = SessionTerminalPanelSnapshot()
        var capture = capture([now], hasScrollback: false, hasFreshAgents: false)
        capture.replacesCopy = true

        let merged = try #require(try capture.merged(into: copy([workspace("A"), b])))

        #expect(names(merged) == ["B"])
        let terminal = try #require(merged.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.scrollback == nil)
        #expect(terminal.agent == nil)
    }

    @Test func replacingAlwaysWrites() throws {
        let a = workspace("A")
        var capture = capture([a])
        capture.replacesCopy = true

        #expect(try capture.merged(into: copy([a]))?.savedAt == capturedAt)
    }

    /// A save without workspaces never empties a copy, whatever asked for it.
    @Test(arguments: [false, true])
    func replacingWithNothingKeepsTheCopy(closesWindow: Bool) throws {
        let a = workspace("A")
        var capture = capture([], departed: [a])
        capture.replacesCopy = true
        capture.closesWindow = closesWindow
        capture.group.name = "Renamed"

        #expect(try capture.merged(into: copy([a])) == nil)
        // There is nothing to lose here.
        #expect(try capture.merged(into: copy([]))?.name == "Renamed")
        #expect(try capture.merged(into: nil)?.name == "Renamed")
    }

    @Test func firstSaveNeedsNoEarlierCopy() throws {
        let merged = try #require(try capture([workspace("A")]).merged(into: nil))

        #expect(merged.id == groupId)
        #expect(merged.name == "Tribe")
        #expect(merged.savedAt == capturedAt)
        #expect(names(merged) == ["A"])
        #expect(merged.snapshot.describesGroup(groupId))
    }

    // MARK: What counts as a change

    @Test func outputAloneIsNotAChange() throws {
        let (a, b) = (workspace("A"), workspace("B"))
        var busy = a
        busy.processTitle = "make"
        busy.statusEntries = [SessionStatusEntrySnapshot(key: "build", value: "42%", icon: nil, color: nil, timestamp: 1)]
        busy.panels[0].title = "make"
        busy.panels[0].terminal?.scrollback = "new output"
        var capture = capture([busy, b])
        capture.selectedStableId = b.stableId

        #expect(try capture.merged(into: copy([a, b])) == nil)
    }

    /// Nothing else would store the new scrollback, because the comparison leaves it out.
    @Test func captureWithScrollbackIsAlwaysWritten() throws {
        let a = workspace("A", terminals: [SessionTerminalPanelSnapshot(scrollback: "old")])
        var busy = a
        busy.panels[0].terminal?.scrollback = "new"

        let merged = try #require(try capture([busy], hasScrollback: true).merged(into: copy([a])))

        #expect(merged.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == "new")
        #expect(merged.savedAt == capturedAt)
    }

    @Test(arguments: [
        DetailChange(
            testDescription: "name",
            apply: { $0.group.name = "Renamed" },
            isSaved: { $0.name == "Renamed" && $0.snapshot.tabManager.workspaceGroups?.first?.name == "Renamed" }
        ),
        .detail("color", \SessionWorkspaceGroupSnapshot.customColor, "#112233"),
        .detail("icon", \SessionWorkspaceGroupSnapshot.iconSymbol, "star.fill"),
        .detail("pin", \SessionWorkspaceGroupSnapshot.isPinned, true),
        .detail("collapsed", \SessionWorkspaceGroupSnapshot.isCollapsed, true),
        .detail("sort setting", \SessionWorkspaceGroupSnapshot.keepsSortedByName, true),
        .detail(
            "followed group", \SessionWorkspaceGroupSnapshot.follows,
            FollowedGroup(hostID: "host", groupID: "remote", name: "Website", dismissed: ["w1"])
        ),
        DetailChange(
            testDescription: "workspace order",
            apply: { $0.workspaces.reverse() },
            isSaved: { $0.snapshot.tabManager.workspaces.map(\.customTitle) == ["B", "A"] }
        ),
    ])
    func groupDetailsAreChanges(_ change: DetailChange) throws {
        let (a, b) = (workspace("A"), workspace("B"))
        var capture = capture([a, b])
        change.apply(&capture)

        let merged = try #require(try capture.merged(into: copy([a, b])))

        #expect(change.isSaved(merged))
        #expect(merged.savedAt == capturedAt)
        #expect(capture.digest() != self.capture([a, b]).digest())
    }

    /// The digest decides whether a capture is compared with its copy at all. A
    /// change that it misses is never saved, and one that the comparison ignores
    /// would only cost time.
    @Test func digestChangesExactlyWhenTheComparisonCanSeeAChange() throws {
        let sleepingTab = SavedWorkspaceGroupTab(workspaceStableId: UUID(), isInDock: false, panelId: UUID())
        let extra = workspace("C")
        let otherAgent = agent("other")
        let changes: [(name: String, apply: (inout SavedWorkspaceGroupCapture) -> Void)] = [
            ("workspace added", { $0.workspaces.append(extra) }),
            ("workspace closed", { $0.departedStableIds = [$0.workspaces.removeLast().stableId!] }),
            ("workspace replaced", { $0.workspaces[1] = extra }),
            ("workspace name", { $0.workspaces[0].customTitle = "Renamed" }),
            ("workspace description", { $0.workspaces[0].customDescription = "changed" }),
            ("workspace color", { $0.workspaces[0].customColor = "#112233" }),
            ("workspace pin", { $0.workspaces[0].isPinned = true }),
            ("folder", { $0.workspaces[0].currentDirectory = "/tmp/other" }),
            ("focused tab", { $0.workspaces[0].focusedPanelId = $0.workspaces[0].panels[1].id }),
            ("layout", { $0.workspaces[0].layout = self.layout($0.workspaces[0].panels.reversed()) }),
            ("tab closed", { $0.workspaces[0].panels.removeLast() }),
            ("tab name", { $0.workspaces[0].panels[0].customTitle = "Renamed" }),
            ("new tab id", { $0.workspaces[0].panels[0].id = UUID() }),
            ("page", { $0.workspaces[0].panels[1].browser?.urlString = "http://127.0.0.1:9/other" }),
            ("other agent", { $0.workspaces[0].panels[0].terminal?.agent = otherAgent }),
            ("agent ended", { $0.workspaces[0].panels[0].terminal = SessionTerminalPanelSnapshot() }),
            ("agent asleep", { $0.workspaces[0].panels[0].terminal?.hibernation = nil }),
            ("resume command", { $0.workspaces[0].panels[0].terminal?.resumeBinding?.command = "ssh other" }),
            ("managed command", { $0.workspaces[0].panels[0].terminal?.managedAgentResumeBinding = nil }),
            ("viewer", { $0.workspaces[0].panels[0].terminal?.claudeBackgroundViewer = nil }),
            ("Dock tab closed", { $0.workspaces[0].dock?.panels = [] }),
            ("Dock agent", { $0.workspaces[0].dock?.panels[0].terminal?.agent = otherAgent }),
            ("header", { $0.headerStableId = $0.workspaces[1].stableId }),
            ("header by its workspace id", { $0.group.anchorWorkspaceId = $0.workspaces[1].workspaceId }),
            ("tab limit", { $0.exceedsTabLimit = true }),
        ]
        let output: [(name: String, apply: (inout SavedWorkspaceGroupCapture) -> Void)] = [
            ("date", { $0.capturedAt += 8 }),
            ("selection", { $0.selectedStableId = $0.workspaces[1].stableId }),
            ("window frame", { $0.shell.frame = nil }),
            ("title", { $0.workspaces[0].processTitle = "make" }),
            ("tab title", { $0.workspaces[0].panels[0].title = "make" }),
            ("status", {
                $0.workspaces[0].statusEntries = [
                    SessionStatusEntrySnapshot(key: "build", value: "42%", icon: nil, color: nil, timestamp: 1),
                ]
            }),
            ("log", {
                $0.workspaces[0].logEntries = [
                    SessionLogEntrySnapshot(message: "ok", level: "info", source: nil, timestamp: 1),
                ]
            }),
            ("progress", { $0.workspaces[0].progress = SessionProgressSnapshot(value: 0.5, label: nil) }),
            ("notification", { $0.workspaces[0].panels[0].hasUnreadIndicator = true }),
            ("text", { $0.workspaces[0].panels[0].terminal?.scrollback = "new output" }),
            ("branch", { $0.workspaces[0].gitBranch = SessionGitBranchSnapshot(branch: "main", isDirty: true) }),
            ("agent report", { $0.workspaces[0].panels[0].terminal?.managedAgentResumeBinding?.updatedAt = 99 }),
            ("Dock tab title", { $0.workspaces[0].dock?.panels[0].title = "make" }),
        ]
        var a = workspace("A", terminals: [agentTerminal()])
        a.panels.append(browserPanel())
        a.layout = layout(a.panels)
        a.dock = dock([panel(agentTerminal())])
        let workspaces = [a, workspace("B")]
        let base = capture(workspaces)
        let copy = copy(workspaces)
        let digest = try #require(base.digest())
        #expect(try base.merged(into: copy) == nil)

        for change in changes {
            var changed = base
            change.apply(&changed)
            // Past a limit it throws, which must not be taken for an unchanged group either.
            let isUnchanged = try? changed.merged(into: copy) == nil
            #expect(isUnchanged != true, "\(change.name) must be a change")
            #expect(changed.digest() != digest, "\(change.name) must change the digest")
        }
        for change in output {
            var changed = base
            change.apply(&changed)
            #expect(try changed.merged(into: copy) == nil, "\(change.name) must not be a change")
            #expect(changed.digest() == digest, "\(change.name) must not change the digest")
        }

        // These say what the merge takes from the copy.
        #expect(capture(workspaces, hasFreshAgents: false).digest() != digest)
        #expect(capture(workspaces, departed: [extra]).digest() != digest)
        #expect(capture(workspaces, notRunning: [sleepingTab]).digest() != digest)
    }

    /// "Not saved" describes the open group, so a copy never says it.
    @Test func ignoringTheCopyIsNeverSavedAndIsNotAChange() throws {
        let a = workspace("A")
        var capture = capture([a])
        capture.group.ignoresSavedCopy = true
        #expect(try capture.merged(into: copy([a])) == nil)

        capture.replacesCopy = true
        let merged = try #require(try capture.merged(into: copy([a])))
        #expect(try savedGroup(merged).ignoresSavedCopy == nil)
        capture.workspaces = []
        let empty = try #require(try capture.merged(into: nil))
        #expect(try savedGroup(empty).ignoresSavedCopy == nil)

        let plain = copy([a]).snapshot.tabManager
        var flagged = plain
        flagged.workspaceGroups?[0].ignoresSavedCopy = true
        #expect(try flagged.savedGroupContents() == plain.savedGroupContents())
    }

    /// The copies in the other tests were never encoded. Reading a file can change
    /// a value, and the group would then be written again on every autosave.
    @Test func unchangedGroupMatchesItsCopyOnDisk() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-saved-group-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var terminal = agentTerminal()
        terminal.workingDirectory = "/tmp/a"
        terminal.fontSize = 13.3
        terminal.scrollback = "$ make\r\nok"
        terminal.agent?.workingDirectory = "/tmp/a"
        terminal.agent?.launchCommand = launchCommand()
        terminal.hibernation = SessionAgentHibernationSnapshot(
            hibernatedAt: 1_798_000_000.123456, lastActivityAt: 1_797_999_999.7654321
        )
        terminal.resumeBinding = SurfaceResumeBindingSnapshot(
            kind: "claude",
            command: "claude --resume saved-session",
            cwd: "/tmp/a",
            checkpointId: "saved-session",
            source: "agent-hook",
            environment: ["B": "2", "A": "1"],
            launchCommand: launchCommand(),
            autoResume: true,
            updatedAt: 1_798_000_000.654321
        )
        var a = workspace("A", terminals: [terminal])
        a.panels.append(browserPanel())
        a.layout = layout(a.panels)
        a.environment = ["B": "2", "A": "1"]
        a.dock = dock([panel(SessionTerminalPanelSnapshot(scrollback: "dock")), browserPanel()])
        a.dock?.sourceWorkspaceIdsByPanelId = [UUID(): UUID(), UUID(): UUID()]
        let store = SavedWorkspaceGroupStore<SessionWindowSnapshot>(directory: folder)
        try await store.save(copy([a]))

        let loaded = try await store.load(id: groupId)

        #expect(try capture([a]).merged(into: loaded) == nil)
    }

    @Test func selectionIsRecordedWithTheNextChange() throws {
        let (a, b) = (workspace("A"), workspace("B"))
        var capture = capture([a, b])
        capture.selectedStableId = b.stableId
        capture.group.name = "Renamed"

        let merged = try capture.merged(into: copy([a, b]))

        #expect(merged?.snapshot.tabManager.selectedWorkspaceIndex == 1)
    }

    @Test func layoutSaveHasNoFrame() throws {
        let merged = try #require(try capture([workspace("A")]).merged(into: copy([])))

        #expect(!merged.closedItsWindow)
        #expect(merged.snapshot.frame == nil)
        #expect(merged.snapshot.display == nil)
        #expect(merged.snapshot.configFrames == nil)
    }

    @Test func closingTheWindowAlwaysWrites() throws {
        let a = workspace("A")
        var capture = capture([a])
        capture.closesWindow = true

        let merged = try #require(try capture.merged(into: copy([a])))

        #expect(merged.savedAt == capturedAt)
        #expect(merged.closedItsWindow)
        #expect(merged.snapshot.frame == capture.shell.frame)
        #expect(merged.snapshot.display == capture.shell.display)
        #expect(merged.snapshot.configFrames == capture.shell.configFrames)
        #expect(merged.snapshot.dock == nil)
    }

    // MARK: Scrollback

    @Test(arguments: SavedTerminal.allCases)
    func scrollbackSurvivesALayoutSave(_ kind: SavedTerminal) throws {
        let saved = SessionTerminalPanelSnapshot(scrollback: "$ make\r\nok")
        var earlier = workspace("A", terminals: [kind == .inDock ? SessionTerminalPanelSnapshot() : saved])
        if kind == .inDock { earlier.dock = dock([panel(saved)]) }
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal?.scrollback = nil
        now.dock?.panels[0].terminal?.scrollback = nil
        if kind == .newTabId { now.panels[0].id = UUID() }

        let merged = try #require(try capture([now], hasScrollback: false).merged(into: copy([earlier])))

        let workspace = merged.snapshot.tabManager.workspaces[0]
        let panel = kind == .inDock ? workspace.dock?.panels.first : workspace.panels.first
        #expect(panel?.terminal?.scrollback == "$ make\r\nok")
    }

    /// Both tabs have the same ids here, so only where they are tells them apart.
    @Test func dockAndPaneTerminalsKeepTheirOwnScrollback() throws {
        var earlier = workspace("A", terminals: [SessionTerminalPanelSnapshot(scrollback: "pane")])
        var docked = panel(SessionTerminalPanelSnapshot(scrollback: "dock"))
        docked.id = earlier.panels[0].id
        docked.stableSurfaceId = earlier.panels[0].stableSurfaceId
        earlier.dock = dock([docked])
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal?.scrollback = nil
        now.dock?.panels[0].terminal?.scrollback = nil

        let merged = try #require(try capture([now], hasScrollback: false).merged(into: copy([earlier])))

        let workspace = merged.snapshot.tabManager.workspaces[0]
        #expect(workspace.panels[0].terminal?.scrollback == "pane")
        #expect(workspace.dock?.panels[0].terminal?.scrollback == "dock")
    }

    @Test func stableSurfaceIdDecidesBeforeTheTabId() throws {
        let earlier = workspace("A", terminals: [
            SessionTerminalPanelSnapshot(scrollback: "first"), SessionTerminalPanelSnapshot(scrollback: "second"),
        ])
        var now = earlier
        now.panels = [earlier.panels[0]]
        now.panels[0].id = earlier.panels[1].id
        now.panels[0].terminal?.scrollback = nil

        let merged = try capture([now], hasScrollback: false).merged(into: copy([earlier]))

        #expect(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == "first")
    }

    /// A Dock terminal that is running a command is captured without its text.
    @Test(arguments: [false, true])
    func scrollbackMissingFromAFullCaptureIsKept(inDock: Bool) throws {
        let saved = SessionTerminalPanelSnapshot(scrollback: "saved")
        var earlier = workspace("A", terminals: [inDock ? SessionTerminalPanelSnapshot() : saved])
        if inDock { earlier.dock = dock([panel(saved)]) }
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal?.scrollback = nil
        now.dock?.panels[0].terminal?.scrollback = nil

        let merged = try #require(
            try capture([now], hasScrollback: true, hasFreshAgents: true).merged(into: copy([earlier]))
        )

        let workspace = merged.snapshot.tabManager.workspaces[0]
        let panel = inDock ? workspace.dock?.panels.first : workspace.panels.first
        #expect(panel?.terminal?.scrollback == "saved")
    }

    @Test(arguments: TabMove.allCases, [false, true])
    func scrollbackFollowsATabThatMoves(_ move: TabMove, hasScrollback: Bool) throws {
        let tab = panel(SessionTerminalPanelSnapshot(scrollback: "moved"))
        var source = workspace("A", terminals: [SessionTerminalPanelSnapshot(scrollback: "source")])
        var target = workspace("B", terminals: [SessionTerminalPanelSnapshot(scrollback: "target")])
        target.dock = dock([panel(SessionTerminalPanelSnapshot(scrollback: "dock"))])
        let (sourceAlone, targetAlone) = (source, target)
        if move == .fromDockToPane {
            source.dock = dock([tab])
        } else {
            source.panels = move.closesWorkspace ? [tab] : source.panels + [tab]
        }
        let earlier = copy([source, target])

        (source, target) = (sourceAlone, targetAlone)
        var now: [SessionWorkspaceSnapshot]
        switch move {
        case .toOtherWorkspace, .lastTabToOtherWorkspace:
            target.panels.append(tab)
            now = [source, target]
        case .toOtherDock, .lastTabToOtherDock:
            target.dock?.panels.append(tab)
            now = [source, target]
        case .toNewWorkspace, .lastTabToNewWorkspace:
            var new = workspace("New")
            new.panels = [tab]
            now = [source, target, new]
        case .fromPaneToDock:
            source.dock = dock([tab])
            now = [source, target]
        case .fromDockToPane:
            source.panels.append(tab)
            now = [source, target]
        }
        if move.closesWorkspace { now.removeFirst() }
        let capture = capture(
            now.map(withoutText), departed: move.closesWorkspace ? [source] : [], hasScrollback: hasScrollback
        )

        let merged = try #require(try capture.merged(into: earlier))

        #expect(merged.snapshot.tabManager.workspaces.map(texts) == now.map(texts))
    }

    /// The tab gets the text it had, also if that is none, and nothing of the
    /// tab that had its id in the other workspace. Agents never move with it.
    @Test(arguments: ["moved", nil], [false, true])
    func movedTabTakesOnlyItsOwnText(text: String?, inDock: Bool) throws {
        var saved = agentTerminal()
        saved.scrollback = text
        let tab = panel(saved)
        var a = workspace("A")
        a.panels.append(tab)
        var b = workspace("B")
        var other = panel(agentTerminal())
        other.id = tab.id
        other.terminal?.scrollback = "other"
        if inDock { b.dock = dock([other]) } else { b.panels.append(other) }
        let earlier = copy([a, b])
        a.panels.removeLast()
        var moved = tab
        moved.terminal = SessionTerminalPanelSnapshot()
        if inDock { b.dock = dock([moved]) } else { b.panels[1] = moved }
        let notRunning = SavedWorkspaceGroupTab(
            workspaceStableId: try #require(b.stableId), isInDock: inDock, panelId: tab.id
        )

        for now in [capture([a, b], hasFreshAgents: false), capture([a, b], notRunning: [notRunning])] {
            let merged = try #require(try now.merged(into: earlier)).snapshot.tabManager.workspaces[1]
            let terminal = try #require((inDock ? merged.dock?.panels : merged.panels)?.last?.terminal)
            #expect(terminal.scrollback == text)
            #expect(terminal.agent == nil)
            #expect(terminal.resumeBinding == nil)
            #expect(terminal.managedAgentResumeBinding == nil)
            #expect(terminal.claudeBackgroundViewer == nil)
        }
    }

    /// Tab ids can repeat, so in another place they say nothing.
    @Test func tabWithTheIdOfATabElsewhereTakesNothing() throws {
        var a = workspace("A", terminals: [SessionTerminalPanelSnapshot(scrollback: "a")])
        a.dock = dock([panel(SessionTerminalPanelSnapshot(scrollback: "dock"))])
        let b = workspace("B")
        let earlier = copy([a, b])
        let ids = try [a.panels[0].id, #require(a.dock?.panels.first).id]
        // One of them has no stable id either.
        var tabs = ids.map { id in
            var tab = panel(SessionTerminalPanelSnapshot())
            tab.id = id
            return tab
        }
        tabs[1].stableSurfaceId = nil
        var (known, new) = (b, workspace("New"))
        known.panels += tabs
        known.dock = dock(tabs)
        new.panels = tabs
        new.dock = dock(tabs)

        let merged = try #require(try capture([withoutText(a), known, new]).merged(into: earlier))

        #expect(merged.snapshot.tabManager.workspaces.map(texts) == [
            ["a", "dock"], [nil, nil, nil, nil, nil], [nil, nil, nil, nil],
        ])
    }

    @Test func repeatedStableIdPrefersTheSamePlaceThenTheFirst() throws {
        let tab = panel(SessionTerminalPanelSnapshot())
        func saved(_ name: String, _ text: String?) -> SessionWorkspaceSnapshot {
            var workspace = workspace(name)
            workspace.panels = [tab]
            workspace.panels[0].terminal?.scrollback = text
            return workspace
        }
        let earlier = [saved("A", nil), saved("B", "b"), saved("C", "c")]
        let now = [earlier[1], earlier[2], saved("New", nil)].map(withoutText)

        let merged = try #require(try capture(now, departed: [earlier[0]]).merged(into: copy(earlier)))

        #expect(merged.snapshot.tabManager.workspaces.map(texts) == [["b"], ["c"], ["b"]])
    }

    @Test func scrollbackThatTheCopyDoesNotHaveIsSaved() throws {
        let earlier = workspace("A")
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal?.scrollback = "captured"

        let merged = try capture([now], hasScrollback: false).merged(into: copy([earlier]))

        #expect(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == "captured")
    }

    @Test func newScrollbackWins() throws {
        let earlier = workspace("A", terminals: [SessionTerminalPanelSnapshot(scrollback: "old")])
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal?.scrollback = "new"

        let merged = try capture([now], hasScrollback: true).merged(into: copy([earlier]))

        #expect(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == "new")
    }

    // MARK: Agents

    @Test(arguments: [false, true])
    func staleCaptureKeepsTheAgent(inDock: Bool) throws {
        let saved = agentTerminal()
        var earlier = workspace("A", terminals: [inDock ? SessionTerminalPanelSnapshot() : saved])
        if inDock { earlier.dock = dock([panel(saved)]) }
        var now = earlier
        now.customDescription = "changed"
        if inDock {
            now.dock?.panels[0].terminal = SessionTerminalPanelSnapshot(wasAgentRunning: false)
        } else {
            now.panels[0].terminal = SessionTerminalPanelSnapshot(wasAgentRunning: false)
        }

        let merged = try #require(try capture([now], hasFreshAgents: false).merged(into: copy([earlier])))

        let workspace = merged.snapshot.tabManager.workspaces[0]
        let terminal = try #require((inDock ? workspace.dock?.panels[0] : workspace.panels[0])?.terminal)
        #expect(try encoded(terminal.agent) == encoded(saved.agent))
        #expect(try encoded(terminal.hibernation) == encoded(saved.hibernation))
        #expect(terminal.resumeBinding == saved.resumeBinding)
        #expect(terminal.managedAgentResumeBinding == saved.managedAgentResumeBinding)
        #expect(terminal.claudeBackgroundViewer == saved.claudeBackgroundViewer)
        #expect(terminal.wasAgentRunning == true)
    }

    /// The viewer is read from the running process, so it is current even if the agents are not.
    @Test func staleCaptureKeepsAViewerThatItFound() throws {
        let viewer = ClaudeBackgroundSessionViewer(reference: "new", launchArguments: ["claude"], environment: nil)
        let earlier = workspace("A", terminals: [agentTerminal()])
        var now = earlier
        now.panels[0].terminal = SessionTerminalPanelSnapshot(claudeBackgroundViewer: viewer)

        let merged = try capture([now], hasFreshAgents: false).merged(into: copy([earlier]))

        let terminal = try #require(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.claudeBackgroundViewer == viewer)
        // The copy's agent is another session, and one terminal resumes only one.
        #expect(terminal.agent == nil)
        #expect(terminal.resumeBinding == nil)
        #expect(terminal.managedAgentResumeBinding == nil)
    }

    @Test func staleCaptureWithTheViewerOfItsCopyKeepsTheAgent() throws {
        let saved = agentTerminal()
        let earlier = workspace("A", terminals: [saved])
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal = SessionTerminalPanelSnapshot(claudeBackgroundViewer: saved.claudeBackgroundViewer)

        let merged = try capture([now], hasFreshAgents: false).merged(into: copy([earlier]))

        let terminal = try #require(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.claudeBackgroundViewer == saved.claudeBackgroundViewer)
        #expect(terminal.agent?.sessionId == "saved-session")
        #expect(terminal.resumeBinding == saved.resumeBinding)
        #expect(terminal.managedAgentResumeBinding == saved.managedAgentResumeBinding)
    }

    @Test func staleCaptureKeepsAManagedBindingThatItFound() throws {
        let binding = SurfaceResumeBindingSnapshot(
            kind: "claude", command: "claude --resume new-session", source: "agent-hook", updatedAt: 9
        )
        let earlier = workspace("A", terminals: [agentTerminal()])
        var now = earlier
        now.panels[0].terminal = SessionTerminalPanelSnapshot(managedAgentResumeBinding: binding)

        let merged = try capture([now], hasFreshAgents: false).merged(into: copy([earlier]))

        let terminal = try #require(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.managedAgentResumeBinding == binding)
        // The copy's agent is another session, and one terminal resumes only one.
        #expect(terminal.agent == nil)
        #expect(terminal.resumeBinding == nil)
    }

    @Test func staleCaptureWithAnAgentIsSavedAsItIs() throws {
        let earlier = workspace("A", terminals: [agentTerminal()])
        var now = earlier
        now.panels[0].terminal = SessionTerminalPanelSnapshot(agent: agent("other"), wasAgentRunning: true)

        let merged = try capture([now], hasFreshAgents: false).merged(into: copy([earlier]))

        let terminal = try #require(merged?.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.agent?.sessionId == "other")
        #expect(terminal.hibernation == nil)
        #expect(terminal.resumeBinding == nil)
    }

    @Test func freshCaptureDropsAnAgentThatExited() throws {
        let earlier = workspace("A", terminals: [agentTerminal()])
        var now = earlier
        now.panels[0].terminal = SessionTerminalPanelSnapshot()

        let merged = try #require(try capture([now], hasFreshAgents: true).merged(into: copy([earlier])))

        let terminal = try #require(merged.snapshot.tabManager.workspaces[0].panels[0].terminal)
        #expect(terminal.agent == nil)
        #expect(terminal.resumeBinding == nil)
    }

    /// A tab gets a process only when it is shown, so finding no command in it proves nothing.
    @Test(arguments: ["tmux", "ssh"], [false, true])
    func commandOfATabThatIsNotRunningIsKept(kind: String, inDock: Bool) throws {
        let saved = SessionTerminalPanelSnapshot(resumeBinding: detectedBinding(kind))
        var earlier = workspace("A", terminals: [inDock ? SessionTerminalPanelSnapshot() : saved])
        if inDock { earlier.dock = dock([panel(saved)]) }
        var now = earlier
        now.customDescription = "changed"
        now.panels[0].terminal = SessionTerminalPanelSnapshot()
        now.dock?.panels[0].terminal = SessionTerminalPanelSnapshot()
        let tab = try self.tab(in: now, isInDock: inDock)

        let kept = try #require(try capture([now], notRunning: [tab]).merged(into: copy([earlier])))
        let running = try #require(try capture([now]).merged(into: copy([earlier])))

        #expect(resumeBinding(in: kept, isInDock: inDock) == saved.resumeBinding)
        #expect(resumeBinding(in: running, isInDock: inDock) == nil)
    }

    /// All four tabs have the same id, so only the workspace and the Dock tell them apart.
    @Test(arguments: [0, 1], [false, true])
    func onlyTheTabThatIsNotRunningKeepsItsCommand(index: Int, inDock: Bool) throws {
        let docked = panel(SessionTerminalPanelSnapshot(resumeBinding: detectedBinding("tmux")))
        let earlier = ["A", "B"].map { name in
            var workspace = workspace(name)
            workspace.panels = [docked]
            workspace.dock = dock([docked])
            return workspace
        }
        let now = earlier.map { workspace in
            var workspace = workspace
            workspace.panels[0].terminal = SessionTerminalPanelSnapshot()
            workspace.dock?.panels[0].terminal = SessionTerminalPanelSnapshot()
            return workspace
        }
        let tab = try self.tab(in: now[index], isInDock: inDock)

        let merged = try #require(try capture(now, notRunning: [tab]).merged(into: copy(earlier)))

        for (other, isInDock) in [(0, false), (0, true), (1, false), (1, true)] {
            let isKept = resumeBinding(in: merged, at: other, isInDock: isInDock) != nil
            #expect(isKept == (other == index && isInDock == inDock))
        }
    }

    /// Without this, a tab that starts would look like the capture before it, and
    /// an unordered set would make every capture look new.
    @Test func digestHasTheTabsThatAreNotRunningInAFixedOrder() throws {
        let a = workspace("A")
        let tabs = (0..<64).map { number in
            SavedWorkspaceGroupTab(workspaceStableId: UUID(), isInDock: number.isMultiple(of: 2), panelId: UUID())
        }
        var reordered = Set<SavedWorkspaceGroupTab>(minimumCapacity: 1024)
        tabs.reversed().forEach { reordered.insert($0) }
        try #require(Array(Set(tabs)) != Array(reordered))

        let digest = try #require(capture([a], notRunning: Set(tabs)).digest())

        #expect(capture([a], notRunning: reordered).digest() == digest)
        #expect(capture([a], notRunning: Set(tabs.dropLast())).digest() != digest)
        #expect(capture([a]).digest() != digest)
    }

    // MARK: Limits

    @Test func pastALimitThrows() throws {
        let workspaces = (0..<129).map { workspace("\($0)", terminals: []) }
        let atLimit = try capture([workspaces[0]]).merged(into: copy(Array(workspaces[1..<128])))
        #expect(atLimit?.workspaceCount == 128)

        #expect(errorDescription {
            try capture([workspaces[0]]).merged(into: copy(Array(workspaces[1...])))
        } == "tooManyWorkspaces(limit: 128)")

        var tooManyTabs = capture([workspaces[0]])
        tooManyTabs.exceedsTabLimit = true
        #expect(errorDescription { try tooManyTabs.merged(into: nil) } == "tooManyTabs(limit: 512)")
    }

    // MARK: A group that follows another Mac

    /// "docs" didn't open, and the follower opened the Mac's version. The saved one goes only if that replaces
    /// all of it. Otherwise its other tab would have no saved place any more.
    @Test(arguments: Beside.allCases)
    func aSavedViewGoesOnlyIfTheOpenOneReplacesIt(_ beside: Beside) throws {
        let website = view("Website", of: "w1"), docs = view("docs", of: "w2")
        var saved = view("docs", of: "w2")
        let second = panel(SessionTerminalPanelSnapshot())
        func add(_ machine: SurfaceMachineID, _ workspace: String?) {
            saved.panels.append(second)
            saved.surfaceProjections?.append(record(second, on: machine, workspace))
        }
        switch beside {
        case .nothing: break
        case .tabOfAnotherMac: add(mac(String(repeating: "cd", count: 32)), "w9")
        case .cloudTab: add(.cloud("brave-otter"), nil)
        case .otherWorkspaceOfTheMac: add(mac(Self.host), "w3")
        case .paneWithoutAWorkspace: add(mac(Self.host), nil)
        case .localTab: saved.panels.append(second)
        case .dockTab: saved.dock = dock([second])
        }
        var capture = capture([website, docs])
        #expect(try names(#require(try capture.merged(into: copy([website, saved])))) == ["Website", "docs", "docs"])

        capture.group.follows = follows(opened: ["w1", "w2"])
        let merged = try #require(try capture.merged(into: copy([website, saved])))
        #expect(names(merged) == (beside == .nothing ? ["Website", "docs"] : ["Website", "docs", "docs"]))
    }

    /// The open group has "docs" in a workspace with a tab of this Mac. Only the view itself replaces the saved one,
    /// not a workspace of the user that has one of its tabs.
    @Test(arguments: [true, false])
    func onlyTheOpenViewReplacesTheSavedOne(isView: Bool) throws {
        let website = view("Website", of: "w1"), saved = view("docs", of: "w2")
        var open = view("open", of: "w2")
        open.panels.append(panel(SessionTerminalPanelSnapshot()))
        if isView { open.viewedHostWorkspace = HostWorkspaceReference(hostID: Self.host, workspaceID: "w2") }
        var capture = capture([website, open])
        capture.group.follows = follows(opened: ["w1", "w2"])
        let merged = try #require(try capture.merged(into: copy([website, saved])))
        #expect(names(merged) == (isView ? ["Website", "open"] : ["Website", "open", "docs"]))
    }

    /// The Mac closed everything in a pinned group. The copy keeps its last workspaces, and has to know which of
    /// them the Mac had in the group. "notes" was put there by the user.
    @Test func workspacesThatStayInTheCopyStayInItsRecord() throws {
        let kept = [view("Website", of: "w1"), view("docs", of: "w2"), view("notes", of: "w7")]
        var earlier = copy(kept)
        earlier.snapshot.tabManager.workspaceGroups?[0].follows = follows(opened: ["w1", "w4"], dismissed: ["w2", "w5"])
        var capture = capture([], departed: kept)
        capture.group.follows = follows("Shop", dismissed: ["w6"])

        let merged = try #require(try capture.merged(into: earlier))

        #expect(names(merged) == ["Website", "docs", "notes"])
        #expect(try savedGroup(merged).follows == follows("Shop", opened: ["w1"], dismissed: ["w2", "w6"]))
        // The next automatic save finds no change.
        #expect(try capture.merged(into: merged) == nil)

        // The record of another group says nothing about this one.
        capture.group.follows = FollowedGroup(hostID: Self.host, groupID: "another", name: "Shop")
        #expect(try savedGroup(#require(try capture.merged(into: earlier))).follows == capture.group.follows)
    }

    /// A record that is full takes nothing back from its copy. The views then count as the user's own, and stay.
    @Test func aFullRecordTakesNothingFromItsCopy() {
        let copy = follows(opened: ["w1", "w2"])
        for (room, fits) in [(2, true), (1, false)] {
            let full = follows(dismissed: Set((0..<(FollowedGroup.maximumIDCount - room)).map { "closed-\($0)" }))
            var now = full
            now.remember([view("Website", of: "w1"), view("docs", of: "w2")], from: copy)
            #expect(now.opened == (fits ? ["w1", "w2"] : []))
            #expect(now.dismissed == full.dismissed)
        }
    }

    private func mac(_ id: String) -> SurfaceMachineID { .device(SurfaceDeviceInstanceID(deviceID: id, tag: "dmux")) }

    private func record(
        _ panel: SessionPanelSnapshot, on machine: SurfaceMachineID, _ workspace: String?
    ) -> SurfaceProjectionRecord {
        SurfaceProjectionRecord(
            panelID: panel.id, resource: SurfaceResourceID(machine: machine, kind: .terminal, key: panel.id.uuidString),
            remoteWorkspaceID: workspace
        )
    }

    /// A workspace that shows one terminal of a workspace on the followed Mac.
    private func view(_ name: String, of remote: String) -> SessionWorkspaceSnapshot {
        var view = workspace(name)
        view.surfaceProjections = view.panels.map { record($0, on: mac(Self.host), remote) }
        return view
    }

    private func follows(
        _ name: String = "Website", opened: Set<String> = [], dismissed: Set<String> = []
    ) -> FollowedGroup {
        FollowedGroup(hostID: Self.host, groupID: "g1", name: name, opened: opened, dismissed: dismissed)
    }

    // MARK: Header workspace

    @Test func anchorIsRemappedOrBecomesTheUsers() throws {
        let (a, b, c) = (workspace("A"), workspace("B"), workspace("C"))
        // The index counted a workspace before it that cannot be saved.
        var remapped = capture([a, b])
        remapped.group = group(anchor: b, at: 2)
        #expect(remapped.digest() != capture([a, b]).digest())

        let found = try savedGroup(#require(try remapped.merged(into: copy([a, c]))))

        #expect(found.anchorMemberIndex == 1)
        #expect(found.anchorWorkspaceId == b.workspaceId)
        #expect(found.anchorWorkspaceProvenance == WorkspaceGroupAnchorProvenance.generated.rawValue)

        // The header workspace itself cannot be saved, but the copy still has it.
        var kept = capture([a, b])
        kept.group = group(anchor: c, at: 0)

        #expect(try savedGroup(#require(try kept.merged(into: copy([a, c])))).anchorMemberIndex == 2)

        var missing = capture([a, b])
        missing.group = group(anchor: workspace("SSH"), at: 0)

        let lost = try savedGroup(#require(try missing.merged(into: copy([a, c]))))

        #expect(lost.anchorMemberIndex == nil)
        #expect(lost.anchorWorkspaceId == nil)
        #expect(lost.anchorIsEmpty == nil)
        #expect(lost.anchorWorkspaceProvenance == WorkspaceGroupAnchorProvenance.user.rawValue)
    }

    /// A workspace can get a new id when it opens, which is not a change to the group.
    @Test func newWorkspaceIdOfTheHeaderAloneChangesNoGroupDetail() throws {
        let a = workspace("A")
        var earlier = copy([a])
        earlier.snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceId = UUID()

        #expect(try capture([a]).merged(into: earlier) == nil)
    }

    // MARK: Fixtures

    private func workspace(
        _ name: String,
        stableId: UUID = UUID(),
        terminals: [SessionTerminalPanelSnapshot] = [SessionTerminalPanelSnapshot()]
    ) -> SessionWorkspaceSnapshot {
        let panels = terminals.map { panel($0) }
        return SessionWorkspaceSnapshot(
            workspaceId: UUID(),
            stableId: stableId,
            processTitle: "zsh",
            customTitle: name,
            isPinned: false,
            groupId: groupId,
            currentDirectory: "/tmp",
            focusedPanelId: panels.first?.id,
            layout: layout(panels),
            panels: panels,
            statusEntries: [],
            logEntries: []
        )
    }

    private func panel(_ terminal: SessionTerminalPanelSnapshot) -> SessionPanelSnapshot {
        SessionPanelSnapshot(
            id: UUID(),
            stableSurfaceId: UUID(),
            type: .terminal,
            isPinned: false,
            isManuallyUnread: false,
            listeningPorts: [],
            terminal: terminal
        )
    }

    /// The workspace as an automatic save captures it.
    private func withoutText(_ workspace: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot {
        var captured = workspace
        for index in captured.panels.indices { captured.panels[index].terminal?.scrollback = nil }
        for index in captured.dock?.panels.indices ?? 0..<0 { captured.dock?.panels[index].terminal?.scrollback = nil }
        return captured
    }

    /// The scrollback of each tab, first those in panes, then those in the Dock.
    private func texts(_ workspace: SessionWorkspaceSnapshot) -> [String?] {
        (workspace.panels + (workspace.dock?.panels ?? [])).map { $0.terminal?.scrollback }
    }

    private func browserPanel() -> SessionPanelSnapshot {
        SessionPanelSnapshot(
            id: UUID(),
            stableSurfaceId: UUID(),
            type: .browser,
            isPinned: true,
            isManuallyUnread: false,
            listeningPorts: [],
            browser: SessionBrowserPanelSnapshot(
                urlString: "http://127.0.0.1:9/a?b=c/d",
                profileID: UUID(),
                shouldRenderWebView: true,
                pageZoom: 1.1,
                developerToolsVisible: false,
                backHistoryURLStrings: ["http://127.0.0.1:9/"],
                forwardHistoryURLStrings: []
            )
        )
    }

    private func dock(_ panels: [SessionPanelSnapshot]) -> SessionSplitContainerSnapshot {
        SessionSplitContainerSnapshot(focusedPanelId: panels.first?.id, layout: layout(panels), panels: panels)
    }

    private func layout(_ panels: [SessionPanelSnapshot]) -> SessionWorkspaceLayoutSnapshot {
        .pane(SessionPaneLayoutSnapshot(panelIds: panels.map(\.id), selectedPanelId: panels.first?.id))
    }

    private func agent(_ sessionId: String = "saved-session") -> SessionRestorableAgentSnapshot {
        SessionRestorableAgentSnapshot(kind: .claude, sessionId: sessionId)
    }

    private func launchCommand() -> AgentLaunchCommandSnapshot {
        AgentLaunchCommandSnapshot(
            launcher: "claude",
            executablePath: "/usr/local/bin/claude",
            arguments: ["/usr/local/bin/claude", "--model", "a b"],
            workingDirectory: "/tmp/a",
            environment: ["CLAUDE_CONFIG_DIR": "/tmp/config", "A": "1"],
            capturedAt: 1_798_000_000.25,
            source: "process"
        )
    }

    private func detectedBinding(_ kind: String) -> SurfaceResumeBindingSnapshot {
        SurfaceResumeBindingSnapshot(
            kind: kind, command: "true", source: "process-detected", autoResume: true, updatedAt: 1
        )
    }

    /// The first tab of a workspace, or of its Dock.
    private func tab(in workspace: SessionWorkspaceSnapshot, isInDock: Bool) throws -> SavedWorkspaceGroupTab {
        let panels = isInDock ? workspace.dock?.panels : workspace.panels
        return try SavedWorkspaceGroupTab(
            workspaceStableId: #require(workspace.stableId), isInDock: isInDock, panelId: #require(panels?.first).id
        )
    }

    private func resumeBinding(
        in copy: SavedSidebarGroup, at index: Int = 0, isInDock: Bool
    ) -> SurfaceResumeBindingSnapshot? {
        let workspace = copy.snapshot.tabManager.workspaces[index]
        return (isInDock ? workspace.dock?.panels : workspace.panels)?.first?.terminal?.resumeBinding
    }

    /// A terminal with every value that describes an agent.
    private func agentTerminal() -> SessionTerminalPanelSnapshot {
        SessionTerminalPanelSnapshot(
            agent: agent(),
            hibernation: SessionAgentHibernationSnapshot(hibernatedAt: 10, lastActivityAt: 5),
            resumeBinding: SurfaceResumeBindingSnapshot(kind: "ssh", command: "ssh example", updatedAt: 1),
            managedAgentResumeBinding: SurfaceResumeBindingSnapshot(
                kind: "claude", command: "claude --resume saved-session", source: "agent-hook", updatedAt: 2
            ),
            wasAgentRunning: true,
            claudeBackgroundViewer: ClaudeBackgroundSessionViewer(
                reference: "saved", launchArguments: ["claude"], environment: nil
            )
        )
    }

    private func group(anchor: SessionWorkspaceSnapshot?, at index: Int?) -> SessionWorkspaceGroupSnapshot {
        SessionWorkspaceGroupSnapshot(
            id: groupId,
            name: "Tribe",
            isCollapsed: false,
            anchorWorkspaceId: anchor?.workspaceId ?? groupId,
            anchorMemberIndex: index,
            anchorIsEmpty: anchor == nil ? true : nil,
            isPinned: false,
            anchorWorkspaceProvenance: anchor == nil
                ? WorkspaceGroupAnchorProvenance.unknown.rawValue
                : WorkspaceGroupAnchorProvenance.generated.rawValue
        )
    }

    /// A saved copy whose first workspace is the header and is selected.
    private func copy(_ workspaces: [SessionWorkspaceSnapshot]) -> SavedSidebarGroup {
        var snapshot = shell()
        snapshot.tabManager = SessionTabManagerSnapshot(
            selectedWorkspaceIndex: workspaces.isEmpty ? nil : 0,
            workspaces: workspaces,
            workspaceGroups: [group(anchor: workspaces.first, at: workspaces.isEmpty ? nil : 0)]
        )
        return SavedSidebarGroup(
            id: groupId,
            name: "Tribe",
            workspaceCount: workspaces.count,
            savedAt: savedAt,
            closedItsWindow: true,
            snapshot: snapshot
        )
    }

    /// An open group whose first workspace is the header and is selected.
    private func capture(
        _ workspaces: [SessionWorkspaceSnapshot],
        departed: [SessionWorkspaceSnapshot] = [],
        hasScrollback: Bool = false,
        hasFreshAgents: Bool = true,
        notRunning: Set<SavedWorkspaceGroupTab> = []
    ) -> SavedWorkspaceGroupCapture {
        SavedWorkspaceGroupCapture(
            group: group(anchor: workspaces.first, at: workspaces.isEmpty ? nil : 0),
            workspaces: workspaces,
            departedStableIds: Set(departed.compactMap(\.stableId)),
            shell: shell(),
            selectedStableId: workspaces.first?.stableId,
            closesWindow: false,
            hasScrollback: hasScrollback,
            hasFreshAgents: hasFreshAgents,
            tabsNotRunning: notRunning,
            replacesCopy: false,
            exceedsTabLimit: false,
            capturedAt: capturedAt
        )
    }

    private func shell() -> SessionWindowSnapshot {
        let frame = SessionRectSnapshot(x: 10, y: 20, width: 900, height: 600)
        let display = SessionDisplaySnapshot(displayID: 1, stableID: "display", frame: frame, visibleFrame: frame)
        return SessionWindowSnapshot(
            frame: frame,
            display: display,
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: 240),
            configFrames: [
                SessionConfigFrameEntry(signature: "one", frame: frame, display: display, lastUsedAt: 1),
            ]
        )
    }

    private func names(_ copy: SavedSidebarGroup) -> [String?] {
        copy.snapshot.tabManager.workspaces.map(\.customTitle)
    }

    private func savedGroup(_ copy: SavedSidebarGroup) throws -> SessionWorkspaceGroupSnapshot {
        try #require(copy.snapshot.tabManager.workspaceGroups?.first)
    }

    private func encoded(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private func errorDescription(_ body: () throws -> SavedSidebarGroup?) -> String? {
        do {
            _ = try body()
            return nil
        } catch {
            return String(describing: error)
        }
    }
}
