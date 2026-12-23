import CMUXAgentLaunch
import CmuxPanes
@testable import CmuxTerminal
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor
@Suite(.serialized)
struct SavedWorkspaceGroupAgentTests {
    enum Agent: String, CaseIterable, Sendable {
        case claude, codex

        var kind: RestorableAgentKind { self == .claude ? .claude : .codex }
        var sessionId: String { "saved-group-\(rawValue)" }
    }

    enum Outcome: Sendable {
        case unchanged, shell, asleep
    }

    enum TableRow: String, CaseIterable, Sendable {
        case tmuxStartCommand
        case claudeBackgroundViewer
        case noAgent
        case autoResumeOff
        case autoResumeOffWhileAsleep
        case noResumeCommand
        case launchCannotBeReproduced
        case bindingOnly
        case managedBindingOnly
        case bindingForAnotherSession
        case alreadyAsleep
        case running
        case unknownRunningState
        case exited

        var outcome: Outcome {
            switch self {
            case .tmuxStartCommand, .claudeBackgroundViewer, .noAgent: .unchanged
            case .autoResumeOff, .autoResumeOffWhileAsleep, .noResumeCommand, .launchCannotBeReproduced,
                 .bindingOnly, .managedBindingOnly, .bindingForAnotherSession, .exited: .shell
            case .alreadyAsleep, .running, .unknownRunningState: .asleep
            }
        }

        var autoResumesAgents: Bool {
            self != .autoResumeOff && self != .autoResumeOffWhileAsleep
        }
    }

    private static let now = Date(timeIntervalSince1970: 5_000)
    private static let earlier = SessionAgentHibernationSnapshot(hibernatedAt: 20, lastActivityAt: 10)

    // MARK: Preparation

    @Test(arguments: TableRow.allCases, Agent.allCases)
    func preparationFollowsTheTable(row: TableRow, agent: Agent) throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        let original = terminal(for: row, agent: agent)
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        snapshot.panels[0].terminal = original

        let prepared = SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: row.autoResumesAgents,
            now: Self.now
        ).prepare(snapshot)
        let result = try #require(prepared.panels.first?.terminal)

        #expect(prepared.holdsAgentsAsleepUntilShown == true)
        #expect(result.agent?.sessionId == original.agent?.sessionId)
        switch row.outcome {
        case .unchanged:
            #expect(result.hibernation?.hibernatedAt == original.hibernation?.hibernatedAt)
            #expect(result.wasAgentRunning == original.wasAgentRunning)
            #expect(result.resumeBinding?.autoResume == original.resumeBinding?.autoResume)
            #expect(result.managedAgentResumeBinding?.autoResume == original.managedAgentResumeBinding?.autoResume)
        case .shell:
            #expect(result.hibernation == nil)
            #expect(result.wasAgentRunning == false)
            #expect(result.resumeBinding?.autoResume == original.resumeBinding.map { _ in false })
            #expect(result.managedAgentResumeBinding?.autoResume == original.managedAgentResumeBinding.map { _ in false })
        case .asleep:
            let expected = original.hibernation ?? SessionAgentHibernationSnapshot(
                hibernatedAt: Self.now.timeIntervalSince1970,
                lastActivityAt: Self.now.timeIntervalSince1970
            )
            #expect(result.hibernation?.hibernatedAt == expected.hibernatedAt)
            #expect(result.hibernation?.lastActivityAt == expected.lastActivityAt)
            #expect(result.wasAgentRunning == original.wasAgentRunning)
            #expect(result.resumeBinding?.autoResume == original.resumeBinding?.autoResume)
        }
    }

    @Test
    func preparationLeavesOtherBindingsOnAShellAlone() throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        snapshot.panels[0].terminal = SessionTerminalPanelSnapshot(
            agent: agentSnapshot(.codex),
            resumeBinding: SurfaceResumeBindingSnapshot(
                kind: "custom", command: "./resume.sh", source: "process-detected", autoResume: true
            ),
            managedAgentResumeBinding: hookBinding(.codex),
            wasAgentRunning: false
        )

        let result = try #require(prepare(snapshot).panels.first?.terminal)

        #expect(result.resumeBinding?.autoResume == true)
        #expect(result.managedAgentResumeBinding?.autoResume == false)
    }

    @Test
    func preparationCoversDockPanels() throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let running = UUID()
        let exited = UUID()
        snapshot.dock = dock(
            [
                (running, SessionTerminalPanelSnapshot(agent: agentSnapshot(.claude), wasAgentRunning: true)),
                (exited, SessionTerminalPanelSnapshot(
                    agent: agentSnapshot(.codex), resumeBinding: hookBinding(.codex), wasAgentRunning: false
                )),
            ],
            selected: running,
            basedOn: snapshot.panels[0]
        )

        let panels = try #require(prepare(snapshot).dock?.panels)

        #expect(panels.map(\.id) == [running, exited])
        #expect(panels.first?.terminal?.hibernation?.hibernatedAt == Self.now.timeIntervalSince1970)
        #expect(panels.last?.terminal?.hibernation == nil)
        #expect(panels.last?.terminal?.resumeBinding?.autoResume == false)
    }

    // MARK: Hold on waking

    @Test
    func selectedAgentStaysAsleepInAWorkspaceThatIsNotShown() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }

        let panel = try restore(prepare(snapshot), into: restored, oldIds: oldIds)[0]

        #expect(restored.focusedPanelId == panel.id)
        expectAsleep(panel)
        await drainMainQueue()
        expectAsleep(panel)

        // Selecting the workspace focuses its tab before the view appears.
        restored.focusPanel(panel.id)
        await drainMainQueue()
        expectAsleep(panel)
    }

    @Test
    func everyPaneStaysAsleepInASplit() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex], split: true)
        let restored = Workspace()
        defer { restored.teardownAllPanels() }

        let panels = try restore(prepare(snapshot), into: restored, oldIds: oldIds)
        await drainMainQueue()

        #expect(restored.bonsplitController.allPaneIds.count == 2)
        panels.forEach { expectAsleep($0) }

        restored.setAgentHibernationAutoResumePresentationVisible(true)
        #expect(panels.allSatisfy { !$0.isAgentHibernated })
    }

    @Test
    func showingTheWorkspaceWakesOnlyVisibleAgents() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let panels = try restore(prepare(snapshot), into: restored, oldIds: oldIds)
        await drainMainQueue()

        restored.setAgentHibernationAutoResumePresentationVisible(false)
        panels.forEach { expectAsleep($0) }
        restored.setAgentHibernationAutoResumePresentationVisible(true)
        await drainMainQueue()

        #expect(!panels[0].isAgentHibernated)
        expectAsleep(panels[1])
    }

    @Test
    func selectingATabAfterShowingWakesIt() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let panels = try restore(prepare(snapshot), into: restored, oldIds: oldIds)
        restored.setAgentHibernationAutoResumePresentationVisible(true)
        expectAsleep(panels[1])

        restored.focusPanel(panels[1].id)

        #expect(!panels[1].isAgentHibernated)
    }

    @Test
    func explicitResumeWorksWhileTheWorkspaceIsNotShown() throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let panels = try restore(prepare(snapshot), into: restored, oldIds: oldIds)

        #expect(restored.resumeAgentHibernation(panelId: panels[1].id, focus: false))

        #expect(!panels[1].isAgentHibernated)
        expectAsleep(panels[0])
    }

    @Test
    func wakingUsesTheRestoreCommand() throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let panel = try restore(prepare(snapshot), into: restored, oldIds: oldIds)[0]

        restored.setAgentHibernationAutoResumePresentationVisible(true)

        let input = try #require(panel.surface.nextRuntimeInitialInput)
        #expect(input.contains(" restore claude \(Agent.claude.sessionId)"))
    }

    @Test
    func exitedClaudeComesBackAsAShell() async throws {
        let (original, oldIds) = try workspaceSnapshot(agents: [.claude])
        var snapshot = original
        snapshot.panels[0].terminal?.agent?.hadActivePromptTurn = false
        snapshot.panels[0].terminal?.wasAgentRunning = false
        snapshot.panels[0].terminal?.resumeBinding = hookBinding(.claude)

        // Without the preparation, restore resumes this session.
        let relaunched = Workspace()
        defer { relaunched.teardownAllPanels() }
        let relaunchedPanel = try restore(snapshot, into: relaunched, oldIds: oldIds)[0]
        #expect(relaunchedPanel.surface.debugInitialInputMetadata().hasInitialInput)

        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let panel = try restore(prepare(snapshot), into: restored, oldIds: oldIds)[0]
        await drainMainQueue()
        restored.setAgentHibernationAutoResumePresentationVisible(true)

        #expect(!panel.isAgentHibernated)
        #expect(!panel.surface.debugInitialInputMetadata().hasInitialInput)
        #expect(panel.surface.nextRuntimeInitialInput == nil)
        #expect(restored.restoredAgentSnapshotForTesting(panelId: panel.id)?.sessionId == Agent.claude.sessionId)
        #expect(restored.restoredAgentResumeStatesByPanelId[panel.id] == .manualResumeAvailable)
    }

    @Test
    func unviewedAgentsAreSavedAsleepAgain() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        _ = try restore(prepare(snapshot), into: restored, oldIds: oldIds)
        await drainMainQueue()

        let saved = restored.sessionSnapshot(includeScrollback: false)

        let terminal = try #require(saved.panels.first?.terminal)
        #expect(terminal.hibernation?.hibernatedAt == Self.now.timeIntervalSince1970)
        #expect(terminal.agent?.sessionId == Agent.claude.sessionId)
        #expect(saved.holdsAgentsAsleepUntilShown == nil)
    }

    @Test
    func ordinaryRestoreStillWakesTheSelectedAgent() throws {
        let (original, oldIds) = try workspaceSnapshot(agents: [.claude])
        var snapshot = original
        snapshot.panels[0].terminal?.hibernation = Self.earlier
        let restored = Workspace()
        defer { restored.teardownAllPanels() }

        let panel = try restore(snapshot, into: restored, oldIds: oldIds)[0]

        #expect(!panel.isAgentHibernated)
        #expect(panel.surface.nextRuntimeInitialInput?.contains(" restore claude ") == true)
    }

    @Test
    func dockAgentStaysAsleepUntilTheDockIsShown() async throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let oldId = UUID()
        snapshot.dock = dock(
            [(oldId, SessionTerminalPanelSnapshot(agent: agentSnapshot(.claude), wasAgentRunning: true))],
            selected: oldId,
            basedOn: snapshot.panels[0]
        )
        let prepared = prepare(snapshot)
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        restored.restoreSessionSnapshot(prepared)
        let store = try #require(restored.dockSplit)

        let ids = store.restoreSessionSnapshot(try #require(prepared.dock))
        let panel = try #require(ids[oldId].flatMap { store.panels[$0] as? TerminalPanel })
        await drainMainQueue()
        expectAsleep(panel)

        // Showing the workspace does not show its Dock.
        restored.setAgentHibernationAutoResumePresentationVisible(true)
        await drainMainQueue()
        expectAsleep(panel)

        store.setVisibleInUI(true)
        #expect(!panel.isAgentHibernated)
    }

    // MARK: Helpers

    private func terminal(for row: TableRow, agent: Agent) -> SessionTerminalPanelSnapshot {
        var terminal = SessionTerminalPanelSnapshot(
            agent: agentSnapshot(agent),
            resumeBinding: hookBinding(agent),
            managedAgentResumeBinding: hookBinding(agent),
            wasAgentRunning: true
        )
        switch row {
        case .running, .autoResumeOff:
            break
        case .tmuxStartCommand:
            terminal.tmuxStartCommand = "tmux attach -t work"
        case .claudeBackgroundViewer:
            terminal.claudeBackgroundViewer = ClaudeBackgroundSessionViewer(
                reference: agent.sessionId,
                launchArguments: ["claude"],
                environment: nil
            )
        case .noAgent:
            terminal = SessionTerminalPanelSnapshot(
                resumeBinding: SurfaceResumeBindingSnapshot(
                    kind: "custom", command: "./resume.sh", source: "process-detected", autoResume: true
                )
            )
        case .autoResumeOffWhileAsleep, .alreadyAsleep:
            terminal.hibernation = Self.earlier
            terminal.wasAgentRunning = false
        case .noResumeCommand:
            terminal.agent?.sessionId = " "
            terminal.resumeBinding = nil
            terminal.hibernation = Self.earlier
        case .launchCannotBeReproduced:
            terminal.agent?.launchCommand?.externalLauncher = "cmux-test-launcher-that-does-not-exist"
            terminal.hibernation = Self.earlier
        case .bindingOnly:
            terminal.agent = nil
        case .managedBindingOnly:
            terminal.agent = nil
            terminal.resumeBinding = nil
        case .bindingForAnotherSession:
            terminal.resumeBinding?.checkpointId = "another-session"
        case .unknownRunningState:
            terminal.wasAgentRunning = nil
        case .exited:
            terminal.wasAgentRunning = false
        }
        return terminal
    }

    private func prepare(_ snapshot: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot {
        SavedWorkspaceGroupOpenPreparation(autoResumesAgents: true, now: Self.now).prepare(snapshot)
    }

    /// A workspace whose terminals each ran one agent. The first is selected and focused.
    private func workspaceSnapshot(
        agents: [Agent],
        split: Bool = false
    ) throws -> (snapshot: SessionWorkspaceSnapshot, panelIds: [UUID]) {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        let first = try #require(source.focusedPanelId)
        let pane = try #require(source.paneId(forPanelId: first))
        var panelIds = [first]
        for _ in agents.dropFirst() {
            let added = split
                ? source.newTerminalSplit(from: first, orientation: .horizontal, focus: false)
                : source.newTerminalSurface(inPane: pane, focus: false)
            panelIds.append(try #require(added).id)
        }
        source.focusPanel(first)
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        #expect(snapshot.focusedPanelId == first)
        for (panelId, agent) in zip(panelIds, agents) {
            let index = try #require(snapshot.panels.firstIndex { $0.id == panelId })
            snapshot.panels[index].terminal?.agent = agentSnapshot(agent)
            snapshot.panels[index].terminal?.wasAgentRunning = true
        }
        return (snapshot, panelIds)
    }

    private func restore(
        _ snapshot: SessionWorkspaceSnapshot,
        into workspace: Workspace,
        oldIds: [UUID]
    ) throws -> [TerminalPanel] {
        let newIds = workspace.restoreSessionSnapshot(snapshot)
        return try oldIds.map { oldId in
            let newId = try #require(newIds[oldId])
            return try #require(workspace.terminalPanel(for: newId))
        }
    }

    private func dock(
        _ terminals: [(id: UUID, terminal: SessionTerminalPanelSnapshot)],
        selected: UUID,
        basedOn panel: SessionPanelSnapshot
    ) -> SessionSplitContainerSnapshot {
        SessionSplitContainerSnapshot(
            focusedPanelId: selected,
            layout: .pane(SessionPaneLayoutSnapshot(panelIds: terminals.map(\.id), selectedPanelId: selected)),
            panels: terminals.map { entry in
                var panel = panel
                panel.id = entry.id
                panel.stableSurfaceId = nil
                panel.terminal = entry.terminal
                return panel
            }
        )
    }

    private func agentSnapshot(_ agent: Agent) -> SessionRestorableAgentSnapshot {
        SessionRestorableAgentSnapshot(
            kind: agent.kind,
            sessionId: agent.sessionId,
            workingDirectory: "/tmp",
            launchCommand: AgentLaunchCommandSnapshot(
                launcher: agent.rawValue,
                executablePath: "/usr/local/bin/\(agent.rawValue)",
                arguments: ["/usr/local/bin/\(agent.rawValue)"],
                workingDirectory: "/tmp",
                environment: nil,
                capturedAt: nil,
                source: nil
            )
        )
    }

    private func hookBinding(_ agent: Agent) -> SurfaceResumeBindingSnapshot {
        SurfaceResumeBindingSnapshot(
            kind: agent.rawValue,
            command: "\(agent.rawValue) resume \(agent.sessionId)",
            cwd: "/tmp",
            checkpointId: agent.sessionId,
            source: "agent-hook",
            autoResume: true,
            updatedAt: 10
        )
    }

    private func expectAsleep(_ panel: TerminalPanel, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(panel.isAgentHibernated == true, sourceLocation: sourceLocation)
        #expect(panel.surface.debugInitialInputMetadata().hasInitialInput == false, sourceLocation: sourceLocation)
        #expect(panel.surface.nextRuntimeInitialInput == nil, sourceLocation: sourceLocation)
    }

    /// Focus work after a restore runs on a later main-queue turn and can schedule more.
    private func drainMainQueue() async {
        for _ in 0..<5 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}
