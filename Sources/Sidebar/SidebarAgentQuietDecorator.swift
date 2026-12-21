import CmuxSidebar
import Foundation

// Fork: DMX-5 stalled-agent badge.
/// Rewrites a running agent's status entry as "Quiet Nm" once the agent has
/// produced no events for the configured threshold.
///
/// Runs before ``SidebarAgentUsageFormatter/decorate(_:usageByStatusKey:)``,
/// so the usage text follows the quiet text and the context-fill colors still
/// win at 70 and 90 percent.
enum SidebarAgentQuietDecorator {
    static let quietColorHex = "#FF9500"

    /// - Parameter quietMinutesByStatusKey: Whole quiet minutes per status
    ///   key, already filtered to the threshold by ``AgentQuietMonitor``.
    static func decorate(
        _ entries: [SidebarStatusEntry],
        quietMinutesByStatusKey: [String: Int]
    ) -> [SidebarStatusEntry] {
        guard !quietMinutesByStatusKey.isEmpty else { return entries }
        return entries.map { entry in
            guard let minutes = quietMinutesByStatusKey[entry.key], isRunningEntry(entry) else { return entry }
            let keepsErrorColor = entry.color?.uppercased() == SidebarAgentUsageFormatter.errorColorHex
            return SidebarStatusEntry(
                key: entry.key,
                value: label(minutes: minutes),
                icon: entry.icon,
                color: keepsErrorColor ? entry.color : quietColorHex,
                url: entry.url,
                priority: entry.priority,
                format: entry.format,
                timestamp: entry.timestamp,
                helpText: entry.helpText,
                workState: entry.workState
            )
        }
    }

    /// Claude Code marks its running entry with a work state. Codex and other
    /// agents set "Running" with the bolt icon and no work state; their
    /// "Needs input" and idle entries use other icons.
    private static func isRunningEntry(_ entry: SidebarStatusEntry) -> Bool {
        switch entry.workState {
        case .running?: return true
        case nil: return entry.icon == "bolt.fill"
        default: return false
        }
    }

    static func label(minutes: Int) -> String {
        String(
            localized: "sidebar.agentQuiet.badge",
            defaultValue: "Quiet \(minutes)m"
        )
    }
}
