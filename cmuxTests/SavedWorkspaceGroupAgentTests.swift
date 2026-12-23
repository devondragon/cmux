import AppKit
import CMUXAgentLaunch
import CmuxControlSocket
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
        case detectedTmux
        case detectedTmuxWithAutoResumeOff
        case detectedTmuxWhileAsleep
        case detectedTmuxWithoutAutoResume
        case detectedSSH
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
            case .tmuxStartCommand, .detectedTmux, .detectedTmuxWithAutoResumeOff, .noAgent: .unchanged
            case .claudeBackgroundViewer, .autoResumeOff, .autoResumeOffWhileAsleep, .noResumeCommand, .launchCannotBeReproduced,
                 .bindingOnly, .managedBindingOnly, .bindingForAnotherSession, .exited: .shell
            case .detectedTmuxWhileAsleep, .detectedTmuxWithoutAutoResume, .detectedSSH,
                 .alreadyAsleep, .running, .unknownRunningState: .asleep
            }
        }

        var autoResumesAgents: Bool {
            switch self {
            case .autoResumeOff, .autoResumeOffWhileAsleep, .detectedTmuxWithAutoResumeOff: false
            default: true
            }
        }
    }

    private static let now = Date(timeIntervalSince1970: 5_000)
    private static let noBackgroundSessions = ClaudeBackgroundSessionAttach(lookup: { _, _ in nil })
    private static let earlier = SessionAgentHibernationSnapshot(hibernatedAt: 20, lastActivityAt: 10)

    // MARK: Preparation

    @Test(arguments: TableRow.allCases, Agent.allCases)
    func preparationFollowsTheTable(row: TableRow, agent: Agent) throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        let original = try terminal(for: row, agent: agent)
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        snapshot.panels[0].terminal = original

        let prepared = SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: row.autoResumesAgents,
            now: Self.now,
            backgroundSessions: Self.noBackgroundSessions
        ).prepare(snapshot)
        let result = try #require(prepared.panels.first?.terminal)

        #expect(prepared.holdsAgentsAsleepUntilShown == true)
        #expect(result.agent?.sessionId == original.agent?.sessionId)
        #expect(result.claudeBackgroundViewer == original.claudeBackgroundViewer)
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

    enum ViewerReference: String, CaseIterable, Sendable {
        case sessionId, shortId, name

        var value: String {
            switch self {
            case .sessionId: Agent.claude.sessionId.uppercased()
            case .shortId: String(Agent.claude.sessionId.prefix(8))
            case .name: "Release notes"
            }
        }
    }

    /// Waking the second terminal would resume a session that Claude still runs in the background.
    @Test(arguments: ViewerReference.allCases, [false, true])
    func agentViewedByAnotherTerminalBecomesAShell(reference: ViewerReference, viewerInDock: Bool) throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let base = snapshot.panels[0]
        // Only the viewer's own agent links a name to a session.
        let viewer = SessionTerminalPanelSnapshot(
            agent: reference == .name ? agentSnapshot(.claude) : nil,
            wasAgentRunning: false,
            claudeBackgroundViewer: ClaudeBackgroundSessionViewer(
                reference: reference.value, launchArguments: ["claude"], environment: nil
            )
        )
        let second = SessionTerminalPanelSnapshot(
            agent: agentSnapshot(.claude), resumeBinding: hookBinding(.claude), wasAgentRunning: true
        )
        let codex = SessionTerminalPanelSnapshot(agent: agentSnapshot(.codex), wasAgentRunning: true)
        var otherClaude = second
        otherClaude.agent?.sessionId = "another-session"
        otherClaude.resumeBinding = nil
        let panes = viewerInDock ? [second, codex, otherClaude] : [viewer]
        let docked = viewerInDock ? [viewer] : [second, codex, otherClaude]
        snapshot.panels = panes.map { panel($0, basedOn: base) }
        let dockIds = docked.map { _ in UUID() }
        snapshot.dock = dock(Array(zip(dockIds, docked)), selected: dockIds[0], basedOn: base)

        let prepared = prepare(snapshot)
        let agents = try #require(viewerInDock ? prepared.panels : prepared.dock?.panels).compactMap(\.terminal)

        #expect(agents.count == 3)
        #expect(agents[0].hibernation == nil)
        #expect(agents[0].wasAgentRunning == false)
        #expect(agents[0].resumeBinding?.autoResume == false)
        #expect(agents[1].hibernation != nil)
        #expect(agents[2].hibernation != nil)
    }

    /// One preparation value prepares every workspace of a group.
    @Test
    func preparationScansTheClaudeRegistryOnce() async throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let base = snapshot.panels[0]
        let running = SessionTerminalPanelSnapshot(agent: agentSnapshot(.claude), wasAgentRunning: true)
        var other = running
        other.agent?.sessionId = "another-session"
        snapshot.panels = [running, other].map { panel($0, basedOn: base) }
        let docked = UUID()
        snapshot.dock = dock([(docked, other)], selected: docked, basedOn: base)
        let (scans, continuation) = AsyncStream<String>.makeStream()
        let preparation = SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: true,
            now: Self.now,
            backgroundSessions: backgroundSessions([.claude]) { continuation.yield($0) }
        )

        let prepared = [preparation.prepare(snapshot), preparation.prepare(snapshot)]
        continuation.finish()

        #expect(await scans.reduce(0) { count, _ in count + 1 } == 1)
        for workspace in prepared {
            let terminals = (workspace.panels + (workspace.dock?.panels ?? [])).compactMap(\.terminal)
            #expect(terminals.map { $0.claudeBackgroundViewer?.reference } == [Agent.claude.sessionId, nil, nil])
            #expect(terminals.map { $0.hibernation != nil } == [false, true, true])
        }
    }

    @Test
    func backgroundSessionIsNotReattachedWithAutoResumeOff() async throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        snapshot.panels[0].terminal = SessionTerminalPanelSnapshot(agent: agentSnapshot(.claude), wasAgentRunning: true)
        let (scans, continuation) = AsyncStream<String>.makeStream()

        let prepared = SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: false,
            now: Self.now,
            backgroundSessions: backgroundSessions([.claude]) { continuation.yield($0) }
        ).prepare(snapshot)
        continuation.finish()

        let terminal = try #require(prepared.panels[0].terminal)
        #expect(terminal.claudeBackgroundViewer == nil)
        #expect(terminal.hibernation == nil)
        #expect(terminal.wasAgentRunning == false)
        #expect(await scans.reduce(0) { count, _ in count + 1 } == 0)
    }

    @Test
    func sleepingAgentBecomesAShellWhenAnotherTerminalReattachesItsSession() throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let base = snapshot.panels[0]
        let running = SessionTerminalPanelSnapshot(agent: agentSnapshot(.claude), wasAgentRunning: true)
        var sleeping = running
        sleeping.hibernation = Self.earlier
        snapshot.panels = [sleeping, running].map { panel($0, basedOn: base) }

        let terminals = SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: true,
            now: Self.now,
            backgroundSessions: backgroundSessions([.claude])
        ).prepare(snapshot).panels.compactMap(\.terminal)

        #expect(terminals.map { $0.hibernation == nil } == [true, true])
        #expect(terminals.map { $0.claudeBackgroundViewer != nil } == [false, true])
    }

    // MARK: Detected tmux

    /// The agent ran in the terminal that later attached to tmux.
    @Test(arguments: Agent.allCases, [false, true])
    func detectedTmuxReattachesAndTheAgentStaysAvailable(agent: Agent, inDock: Bool) async throws {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        var snapshot = source.sessionSnapshot(includeScrollback: false)
        let base = snapshot.panels[0]
        let terminal = SessionTerminalPanelSnapshot(
            agent: agentSnapshot(agent),
            resumeBinding: try detectedTmuxBinding(),
            managedAgentResumeBinding: hookBinding(agent),
            wasAgentRunning: true
        )
        let dockId = UUID()
        if inDock {
            snapshot.dock = dock([(dockId, terminal)], selected: dockId, basedOn: base)
        } else {
            snapshot.panels[0].terminal = terminal
        }
        let prepared = prepare(snapshot)
        let restored = Workspace()
        defer { restored.teardownAllPanels() }

        let manager = TabManager(autoWelcomeIfNeeded: false)
        defer { manager.tabs.forEach { $0.teardownAllPanels() } }
        let panel: TerminalPanel
        let target: ControlSurfaceResumeTarget
        let resumeState: () -> Workspace.RestoredAgentResumeState?
        if inDock {
            restored.restoreSessionSnapshot(prepared)
            let store = try #require(restored.dockSplit)
            let ids = store.restoreSessionSnapshot(try #require(prepared.dock))
            panel = try #require(ids[dockId].flatMap { store.panels[$0] as? TerminalPanel })
            target = .dock(tabManager: manager, dock: store, surfaceID: panel.id)
            store.setVisibleInUI(true)
            resumeState = { store.restoredAgentLifecycle.resumeStatesByPanelId[panel.id] }
        } else {
            panel = try restore(prepared, into: restored, oldIds: [base.id])[0]
            target = .workspace(tabManager: manager, workspace: restored, surfaceID: panel.id)
            restored.setAgentHibernationAutoResumePresentationVisible(true)
            resumeState = { restored.restoredAgentResumeStatesByPanelId[panel.id] }
        }
        await drainMainQueue()

        let input = try #require(panel.surface.debugInitialInputForTesting())
        #expect(input.contains(" restore tmux work"), Comment(rawValue: input))
        #expect(!input.contains(agent.sessionId), Comment(rawValue: input))
        // That command runs what this record describes.
        let record = try #require(
            TerminalController.shared.controlSurfaceRestoreRecord(target: target, binding: target.binding)
        )
        #expect(record.modeRawValue == AgentRestoreRequestMode.direct.rawValue)
        #expect(record.kind == "tmux")
        #expect(record.preparedArguments == ["tmux", "attach", "-t", "work"])
        #expect(target.restorableAgent?.sessionId == agent.sessionId)
        #expect(!panel.isAgentHibernated)
        #expect(panel.surface.nextRuntimeInitialInput == nil)
        #expect(resumeState() == .manualResumeAvailable)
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
    func canvasAgentsStayAsleepUntilTheWorkspaceIsShown() async throws {
        var (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex, .claude], split: true)
        snapshot.layoutMode = WorkspaceLayoutMode.canvas.rawValue
        // The third agent is a background tab of the first canvas pane.
        snapshot.canvasPanes = [
            SessionCanvasPaneSnapshot(
                panelId: oldIds[0], x: 0, y: 0, width: 400, height: 300,
                panelIds: [oldIds[0], oldIds[2]], selectedPanelId: oldIds[0]
            ),
            SessionCanvasPaneSnapshot(panelId: oldIds[1], x: 500, y: 0, width: 400, height: 300),
        ]
        let restored = Workspace()
        defer { restored.teardownAllPanels() }

        let panels = try restore(prepare(snapshot), into: restored, oldIds: oldIds)
        await drainMainQueue()
        #expect(restored.layoutMode == .canvas)
        panels.forEach { expectAsleep($0) }

        restored.setAgentHibernationAutoResumePresentationVisible(true)
        await drainMainQueue()

        #expect(!panels[0].isAgentHibernated)
        #expect(!panels[1].isAgentHibernated)
        expectAsleep(panels[2])
        restored.focusPanel(panels[2].id)
        #expect(!panels[2].isAgentHibernated)
    }

    @Test(.exclusiveAppContext, arguments: [WorkspaceLayoutMode.splits, .canvas])
    func showingTheWorkspaceInAWindowEndsTheHold(layout: WorkspaceLayoutMode) async throws {
        try await withWorkspaceInWindow { manager, workspace in
            workspace.setLayoutMode(layout)
            workspace.holdAgentsAsleepUntilShown()
            await drainMainQueue()
            #expect(workspace.holdsAgentsAsleep)

            manager.selectWorkspace(workspace)

            #expect(await AppKitTestEventPump().waitUntil(timeout: .seconds(10)) { !workspace.holdsAgentsAsleep })
            #expect(!workspace.agentHibernationVisiblePanelIdsForCurrentLayout().isEmpty)
        }
    }

    @Test(.exclusiveAppContext)
    func switchingLayoutsKeepsAShownWorkspaceVisible() async throws {
        try await withWorkspaceInWindow { manager, workspace in
            let pump = AppKitTestEventPump()
            let isVisible = { !workspace.agentHibernationVisiblePanelIdsForCurrentLayout().isEmpty }
            let other = try #require(manager.selectedWorkspace)
            manager.selectWorkspace(workspace)
            #expect(await pump.waitUntil(timeout: .seconds(10), isVisible))

            for layout in [WorkspaceLayoutMode.canvas, .splits, .canvas] {
                workspace.setLayoutMode(layout)
                // The canvas view is in the window only while the canvas is the mounted layout.
                #expect(await pump.waitUntil(timeout: .seconds(10)) {
                    let canvas = workspace.canvasModel.viewport as? NSView
                    return (canvas?.window != nil) == (layout == .canvas)
                })
                // The old layout's disappearance is reported by the end of that main-queue turn or the next.
                await drainMainQueue()
                #expect(isVisible(), "\(layout.rawValue)")
            }

            manager.selectWorkspace(other)
            #expect(await pump.waitUntil(timeout: .seconds(10)) { !isVisible() })
        }
    }

    @Test(arguments: [false, true])
    func endingTheHoldRefocusesASleepingTerminalButNotABrowser(focusesBrowser: Bool) async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let agent = try restore(prepare(snapshot), into: restored, oldIds: oldIds)[0]
        if focusesBrowser {
            let pane = try #require(restored.paneId(forPanelId: agent.id))
            _ = try #require(restored.newBrowserSurface(inPane: pane, focus: true))
        }
        await drainMainQueue()
        // The focus reconcile copies the focused tab's directory to the workspace.
        restored.panelDirectories[try #require(restored.focusedPanelId)] = "/focused-tab"
        restored.currentDirectory = "/before"

        restored.setAgentHibernationAutoResumePresentationVisible(true)
        await drainMainQueue()

        #expect(restored.currentDirectory == (focusesBrowser ? "/before" : "/focused-tab"))
    }

    @Test
    func onlyAFocusedSleepingTerminalNeedsFocusWhenTheHoldEnds() throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude])
        let restored = Workspace()
        defer { restored.teardownAllPanels() }
        let agent = try restore(prepare(snapshot), into: restored, oldIds: oldIds)[0]
        let pane = try #require(restored.paneId(forPanelId: agent.id))
        #expect(restored.focusedTerminalIsAsleep)

        let browser = try #require(restored.newBrowserSurface(inPane: pane, focus: true))
        #expect(restored.focusedPanelId == browser.id)
        #expect(agent.isAgentHibernated)
        #expect(!restored.focusedTerminalIsAsleep)

        let shell = try #require(restored.newTerminalSurface(inPane: pane, focus: true))
        #expect(restored.focusedPanelId == shell.id)
        #expect(!restored.focusedTerminalIsAsleep)

        restored.focusPanel(agent.id)
        #expect(restored.focusedTerminalIsAsleep)
        restored.setAgentHibernationAutoResumePresentationVisible(true)
        #expect(!restored.focusedTerminalIsAsleep)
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
        #expect(saved.holdsAgentsAsleepUntilShown == true)
    }

    /// Someone reopens a group, looks at some of it and quits.
    @Test
    func unviewedAgentsStayAsleepAfterARelaunch() async throws {
        let (snapshot, oldIds) = try workspaceSnapshot(agents: [.claude, .codex])
        let reopened = Workspace()
        defer { reopened.teardownAllPanels() }
        let reopenedPanels = try restore(prepare(snapshot), into: reopened, oldIds: oldIds)
        await drainMainQueue()
        let session = try JSONEncoder().encode(reopened.sessionSnapshot(includeScrollback: false))

        let relaunched = Workspace()
        defer { relaunched.teardownAllPanels() }
        let panels = try restore(
            JSONDecoder().decode(SessionWorkspaceSnapshot.self, from: session),
            into: relaunched, oldIds: reopenedPanels.map(\.id)
        )
        await drainMainQueue()
        panels.forEach { expectAsleep($0) }

        relaunched.setAgentHibernationAutoResumePresentationVisible(true)
        await drainMainQueue()

        #expect(!panels[0].isAgentHibernated)
        expectAsleep(panels[1])
        #expect(relaunched.sessionSnapshot(includeScrollback: false).holdsAgentsAsleepUntilShown == nil)
    }

    /// Recently Closed gives the workspace its old id back and selects it.
    @Test(.exclusiveAppContext)
    func reopeningAClosedWorkspaceEndsItsHold() async throws {
        try await withWorkspaceInWindow { manager, workspace in
            workspace.holdAgentsAsleepUntilShown()
            let entry = ClosedWorkspaceHistoryEntry(
                workspaceId: workspace.id,
                windowId: nil,
                workspaceIndex: 1,
                snapshot: workspace.sessionSnapshot(includeScrollback: false)
            )
            #expect(entry.snapshot.holdsAgentsAsleepUntilShown == true)
            manager.closeWorkspace(workspace, recordHistory: false)

            #expect(manager.restoreClosedWorkspace(entry))

            let reopened = try #require(manager.selectedWorkspace)
            #expect(reopened !== workspace)
            #expect(reopened.id == workspace.id)
            #expect(await AppKitTestEventPump().waitUntil(timeout: .seconds(10)) { !reopened.holdsAgentsAsleep })
        }
    }

    @Test(.exclusiveAppContext)
    func theHoldMovesWithTheWorkspaceToAnotherWindow() async throws {
        try await withWorkspaceInWindow { source, workspace in
            workspace.holdAgentsAsleepUntilShown()
            try await withWorkspaceInWindow { destination, _ in
                let moved = try #require(source.detachWorkspace(tabId: workspace.id))
                destination.attachWorkspace(moved, select: false)
                await drainMainQueue()
                #expect(moved.holdsAgentsAsleep)

                destination.selectWorkspace(moved)

                #expect(await AppKitTestEventPump().waitUntil(timeout: .seconds(10)) { !moved.holdsAgentsAsleep })
            }
        }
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

    private func terminal(for row: TableRow, agent: Agent) throws -> SessionTerminalPanelSnapshot {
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
        case .detectedTmux, .detectedTmuxWithAutoResumeOff:
            terminal.resumeBinding = try detectedTmuxBinding()
        case .detectedTmuxWhileAsleep:
            terminal.resumeBinding = try detectedTmuxBinding()
            terminal.hibernation = Self.earlier
        case .detectedTmuxWithoutAutoResume:
            terminal.resumeBinding = try detectedTmuxBinding()
            terminal.resumeBinding?.autoResume = false
        case .detectedSSH:
            terminal.resumeBinding = SurfaceResumeBindingSnapshot(
                kind: "ssh", command: "ssh example.com", source: "process-detected", autoResume: true
            )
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

    /// Claude's registry as if its daemon ran the sessions of `agents`.
    private func backgroundSessions(
        _ agents: [Agent],
        onScan: @escaping @Sendable (String) -> Void = { _ in }
    ) -> ClaudeBackgroundSessionAttach {
        let registrations = agents.map {
            ClaudeBackgroundSessionRegistration(processID: 1, sessionID: $0.sessionId, jobID: "job", name: nil)
        }
        return ClaudeBackgroundSessionAttach(lookup: ClaudeBackgroundSessionAttach.memoizedRegistryLookup { directory in
            onScan(directory)
            return registrations
        })
    }

    private func prepare(_ snapshot: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot {
        SavedWorkspaceGroupOpenPreparation(
            autoResumesAgents: true,
            now: Self.now,
            backgroundSessions: Self.noBackgroundSessions
        ).prepare(snapshot)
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

    /// Runs `body` with a workspace that is in a real window but not selected.
    private func withWorkspaceInWindow(
        _ body: (TabManager, Workspace) async throws -> Void
    ) async throws {
        let appDelegate = try #require(AppDelegate.shared)
        let windowId = appDelegate.createMainWindow()
        defer { appDelegate.discardMainWindowWithoutClosedHistory(windowId: windowId) }
        let manager = try #require(appDelegate.tabManagerFor(windowId: windowId))
        appDelegate.windowForMainWindowId(windowId)?.displayIfNeeded()
        let workspace = try #require(manager.addWorkspaceIfActive(select: false, autoWelcomeIfNeeded: false))
        try await body(manager, workspace)
    }

    private func panel(
        _ terminal: SessionTerminalPanelSnapshot,
        basedOn panel: SessionPanelSnapshot
    ) -> SessionPanelSnapshot {
        var panel = panel
        panel.id = UUID()
        panel.stableSurfaceId = nil
        panel.terminal = terminal
        return panel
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
                var docked = self.panel(entry.terminal, basedOn: panel)
                docked.id = entry.id
                return docked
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

    /// The binding that process detection makes for `tmux attach -t work`.
    private func detectedTmuxBinding() throws -> SurfaceResumeBindingSnapshot {
        try #require(TmuxResumeParser.binding(
            processName: "tmux",
            processPath: "/opt/homebrew/bin/tmux",
            arguments: ["tmux", "attach", "-t", "work"],
            environment: ["PWD": "/tmp"],
            capturedAt: 10
        ))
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
