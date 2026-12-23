import CmuxFoundation
import Foundation

/// An agent session that was running in a group when it closed.
struct SavedWorkspaceGroupStoppedAgent: Equatable, Sendable {
    let kind: String
    let sessionId: String
    /// The agent's processes. They can outlive its terminal for a moment.
    let processes: Set<AgentPIDProcessIdentity>
}

extension SavedWorkspaceGroupStoppedAgent {
    /// The agents that were running in the panes and Docks of these workspaces.
    ///
    /// An agent that was asleep is left out: if its session runs, it runs somewhere else.
    ///
    /// - Parameters:
    ///   - workspaces: Workspaces as captured right before they closed.
    ///   - agentIndex: The index that they were captured with.
    static func agents(
        in workspaces: [SessionWorkspaceSnapshot], agentIndex: RestorableAgentSessionIndex
    ) -> [SavedWorkspaceGroupStoppedAgent] {
        workspaces.flatMap { workspace in
            (workspace.panels + (workspace.dock?.panels ?? [])).compactMap { panel in
                // An agent inside tmux keeps running when its tab closes.
                guard let terminal = panel.terminal, terminal.tmuxStartCommand == nil,
                      terminal.hibernation == nil, terminal.wasAgentRunning != false else { return nil }
                let binding = terminal.resumeBinding.flatMap { $0.isAgentHookBinding ? $0 : nil }
                guard let kind = terminal.agent?.kind.rawValue ?? binding?.kind,
                      let sessionId = terminal.agent?.sessionId ?? binding?.checkpointId else { return nil }
                let processes = workspace.workspaceId.map {
                    agentIndex.agentProcessIdentities(workspaceId: $0, panelId: panel.id)
                } ?? [:]
                return SavedWorkspaceGroupStoppedAgent(
                    kind: kind, sessionId: sessionId, processes: Set(processes.values)
                )
            }
        }
    }
}
