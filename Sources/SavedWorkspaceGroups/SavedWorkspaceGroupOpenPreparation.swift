import CMUXAgentLaunch
import Foundation

/// Rewrites a saved workspace so that opening it starts no agent.
///
/// Saved groups store their snapshot unchanged. This runs on the copy being
/// opened, so the current auto-resume setting decides what happens to agents,
/// not the one that was active when the group was closed.
struct SavedWorkspaceGroupOpenPreparation: Sendable {
    /// Whether `terminal.autoResumeAgentSessions` is on.
    let autoResumesAgents: Bool
    /// The time recorded on agents that were running when the group was closed.
    let now: Date
    /// Finds the sessions that Claude's daemon runs now. The default scans each
    /// Claude config directory once per value, so create one value per open and
    /// use it for every workspace.
    let backgroundSessions: ClaudeBackgroundSessionAttach

    init(
        autoResumesAgents: Bool,
        now: Date,
        backgroundSessions: ClaudeBackgroundSessionAttach = ClaudeBackgroundSessionAttach(
            lookup: ClaudeBackgroundSessionAttach.memoizedRegistryLookup()
        )
    ) {
        self.autoResumesAgents = autoResumesAgents
        self.now = now
        self.backgroundSessions = backgroundSessions
    }

    /// Returns `workspace` with every agent, in its panes and in its Dock,
    /// asleep, left as a shell to resume by hand, or, when Claude's daemon
    /// still runs its session, ready to reattach.
    func prepare(_ workspace: SessionWorkspaceSnapshot) -> SessionWorkspaceSnapshot {
        let panels = workspace.panels + (workspace.dock?.panels ?? [])
        let outcomes = Dictionary(
            panels.compactMap { panel in panel.terminal.map { (panel.id, outcome(for: $0)) } },
            uniquingKeysWith: { first, _ in first }
        )
        // The restore code's own plan, so one terminal reattaches per session:
        // a recorded viewer first, then an agent that was running, then one
        // that was already asleep.
        let viewers = panels.filter { $0.terminal?.claudeBackgroundViewer != nil }
        let agents = panels.filter { outcomes[$0.id] == .asleep }
        let running = agents.filter { $0.terminal?.hibernation == nil }
        let sleeping = agents.filter { $0.terminal?.hibernation != nil }.map { panel in
            // The plan skips sleeping agents, so describe this one as running.
            var panel = panel
            panel.terminal?.hibernation = nil
            panel.terminal?.wasAgentRunning = true
            return panel
        }
        let reattachments = autoResumesAgents ? Workspace.claudeBackgroundAttachRestores(
            panels: viewers + running + sleeping,
            skipsRemoteTerminals: false,
            attach: backgroundSessions
        ) : [:]
        let viewed = SavedWorkspaceGroupViewedClaudeSessions(
            terminals: panels.compactMap(\.terminal),
            reattached: reattachments.values.map(\.registration)
        )
        let prepare = { (panel: SessionPanelSnapshot) -> SessionPanelSnapshot in
            guard let terminal = panel.terminal, let outcome = outcomes[panel.id] else { return panel }
            var prepared = panel
            switch outcome {
            case .unchanged:
                break
            case .shell:
                prepared.terminal = shell(terminal)
            case .asleep:
                if let plan = reattachments[panel.id]?.attach?.plan {
                    prepared.terminal = viewer(terminal, plan: plan)
                } else if let agent = terminal.agent, viewed.contains(agent) {
                    prepared.terminal = shell(terminal)
                } else {
                    prepared.terminal = asleep(terminal)
                }
            }
            return prepared
        }
        var prepared = workspace
        prepared.holdsAgentsAsleepUntilShown = true
        prepared.panels = workspace.panels.map(prepare)
        if let dockPanels = workspace.dock?.panels {
            prepared.dock?.panels = dockPanels.map(prepare)
        }
        return prepared
    }

    private enum Outcome {
        case unchanged, shell, asleep
    }

    /// The outcome for one terminal on its own, before looking at which
    /// sessions Claude's daemon runs.
    private func outcome(for terminal: SessionTerminalPanelSnapshot) -> Outcome {
        // This reattaches to a session that is still alive somewhere else.
        // Marking it asleep would resume it as a second writer.
        guard terminal.tmuxStartCommand == nil else { return .unchanged }
        // Restore reattaches a viewer while Claude still runs the session. If
        // it does not, the shell values stop restore from resuming the session.
        guard terminal.claudeBackgroundViewer == nil else { return .shell }
        // Restore runs a detected `tmux attach` instead of resuming the agent,
        // which stays available to resume by hand. If Claude's daemon still runs
        // the agent's session, attaching to that session wins over tmux. An agent
        // that was already asleep stays asleep. Other detected commands, such as
        // ssh, start something new, so they do not take this path.
        if let binding = terminal.resumeBinding,
           binding.isProcessDetected, binding.kind == "tmux", binding.allowsAutomaticResume,
           terminal.hibernation == nil {
            return .unchanged
        }
        guard let agent = Workspace.restorableAgentForSessionRestore(
            terminal.agent,
            resumeBinding: terminal.resumeBinding
        ) else {
            let hasAgentBinding = terminal.resumeBinding?.isAgentHookBinding == true ||
                terminal.managedAgentResumeBinding?.isAgentHookBinding == true
            // The sleeping state needs an agent snapshot, so a binding alone
            // becomes a shell.
            return hasAgentBinding ? .shell : .unchanged
        }
        guard autoResumesAgents,
              agent.resumeCommand != nil,
              agent.hibernationLaunchFidelityProblem == nil,
              terminal.hibernation != nil || terminal.wasAgentRunning != false else {
            return .shell
        }
        return .asleep
    }

    /// Records the viewer that `plan` describes on a shell. Restore attaches it
    /// if Claude still runs the session by then, and otherwise starts nothing.
    private func viewer(
        _ terminal: SessionTerminalPanelSnapshot,
        plan: ClaudeBackgroundAttachPlan
    ) -> SessionTerminalPanelSnapshot {
        var viewer = shell(terminal)
        viewer.claudeBackgroundViewer = ClaudeBackgroundSessionViewer(
            reference: plan.registration.sessionID,
            launchArguments: Array(plan.arguments.dropLast(2)), // `attach <target>`
            environment: plan.environment
        )
        return viewer
    }

    private func asleep(_ terminal: SessionTerminalPanelSnapshot) -> SessionTerminalPanelSnapshot {
        var asleep = terminal
        asleep.hibernation = terminal.hibernation ?? SessionAgentHibernationSnapshot(
            hibernatedAt: now.timeIntervalSince1970,
            lastActivityAt: now.timeIntervalSince1970
        )
        return asleep
    }

    /// Keeps the agent available to resume by hand, but stops restore from
    /// starting it. Clearing `autoResume` matters for a Claude session that
    /// ended normally, which restore can otherwise resume even though it was
    /// not running.
    private func shell(_ terminal: SessionTerminalPanelSnapshot) -> SessionTerminalPanelSnapshot {
        var shell = terminal
        shell.hibernation = nil
        shell.wasAgentRunning = false
        if shell.resumeBinding?.isAgentHookBinding == true {
            shell.resumeBinding?.autoResume = false
        }
        if shell.managedAgentResumeBinding?.isAgentHookBinding == true {
            shell.managedAgentResumeBinding?.autoResume = false
        }
        return shell
    }
}
