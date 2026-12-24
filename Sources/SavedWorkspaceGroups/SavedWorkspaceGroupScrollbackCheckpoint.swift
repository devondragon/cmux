import CmuxWorkspaces
import Foundation

/// Keeps the scrollback of reopened workspaces through a crash.
///
/// Until the app next quits normally, scrollback restored into a terminal exists
/// only in memory: the session file is written without it, and the periodic
/// checkpoints skip a terminal that has printed nothing new. A saved group is
/// removed once it is open, so its scrollback goes into the same checkpoint files
/// first. The next launch reads them if this one ends in a crash.
struct SavedWorkspaceGroupScrollbackCheckpoint: Sendable {
    let store: SessionScrollbackCheckpointStore
    /// The queue that every other checkpoint write uses.
    let queue: DispatchQueue

    /// Writes one checkpoint for each terminal that came back with scrollback,
    /// and removes the checkpoint of each one that came back without any. A
    /// terminal keeps its id, so a checkpoint from before the group was closed
    /// would put its old text back after a crash.
    ///
    /// Only for workspaces that just opened. Elsewhere the restored text can be
    /// older than the terminal's last checkpoint.
    ///
    /// - Returns: Whether all of them are on disk.
    @MainActor
    func write(_ workspaces: [Workspace], capturedAt: Date = Date()) async -> Bool {
        let time = capturedAt.timeIntervalSince1970
        let captures = workspaces.flatMap { workspace in
            Self.captures(workspace.restoredTerminalScrollbackByPanelId, panels: workspace.panels, at: time)
                + (workspace._dockSplit.map {
                    Self.captures($0.restoredTerminalScrollbackByPanelId, panels: $0.panels, at: time)
                } ?? [])
        }
        let terminalIds = workspaces.flatMap { workspace in
            [workspace.panels, workspace._dockSplit?.panels ?? [:]].flatMap { panels in
                panels.compactMap { $0.value is TerminalPanel ? $0.key : nil }
            }
        }
        let batch = SessionScrollbackCheckpointWriteBatch(
            captures: captures,
            removals: Set(terminalIds).subtracting(captures.map(\.panelId)),
            livePanelIds: nil
        )
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: store.apply(batch).isEmpty) }
        }
    }

    @MainActor
    private static func captures(
        _ scrollbackByPanelId: [UUID: String], panels: [UUID: any Panel], at time: TimeInterval
    ) -> [SessionScrollbackCheckpointCapture] {
        scrollbackByPanelId.compactMap { panelId, scrollback in
            (panels[panelId] as? TerminalPanel).map {
                SessionScrollbackCheckpointCapture(
                    panelId: panelId, surfaceId: $0.surface.id, capturedAt: time, finish: { scrollback }
                )
            }
        }
    }
}
