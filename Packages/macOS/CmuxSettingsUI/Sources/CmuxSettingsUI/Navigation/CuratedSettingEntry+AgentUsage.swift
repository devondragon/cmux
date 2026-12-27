import CmuxSettings
import Foundation

extension Array where Element == CuratedSettingEntry {
    /// Search entries for the sidebar agent-usage rows
    /// (`sidebar.showAgentUsage`, `sidebar.showAgentUsageCost`), appended to
    /// ``cmuxDefault(catalog:)``.
    static var sidebarAgentUsageEntries: [CuratedSettingEntry] {
        [
            .init(
                section: .sidebarAppearance,
                id: "show-agent-usage",
                title: String(localized: "settings.app.showAgentUsage", defaultValue: "Show Agent Usage in Sidebar"),
                // Fork: DMX-4 subtitle describes context fill, not cost.
                detailText: SidebarAgentUsageText.usageSubtitle,
                paths: ["sidebar.showAgentUsage"],
                synonyms: "sidebar.showAgentUsage agent usage model context window tokens percent claude codex"
            ),
            // Fork: DMX-4 cost toggle.
            .init(
                section: .sidebarAppearance,
                id: "show-agent-usage-cost",
                title: SidebarAgentUsageText.costTitle,
                detailText: SidebarAgentUsageText.costSubtitle,
                paths: ["sidebar.showAgentUsageCost"],
                synonyms: "sidebar.showAgentUsageCost agent usage cost price estimate spend dollars claude"
            ),
            // Fork: DMX-17 output tokens.
            .init(
                section: .sidebarAppearance,
                id: "show-output-tokens",
                title: SidebarOutputTokensText.title,
                detailText: SidebarOutputTokensText.subtitle,
                paths: ["sidebar.showOutputTokens"],
                synonyms: "sidebar.showOutputTokens output tokens produced rate per minute total bottom footer claude agent"
            ),
            // Fork: DMX-5 quiet-agent badge.
            .init(
                section: .sidebarAppearance,
                id: "agent-quiet-minutes",
                title: SidebarAgentQuietText.minutesTitle,
                detailText: SidebarAgentQuietText.minutesSubtitle,
                paths: ["sidebar.agentQuietMinutes"],
                synonyms: "sidebar.agentQuietMinutes agent quiet stalled stuck idle silent minutes threshold badge claude codex"
            ),
            .init(
                section: .sidebarAppearance,
                id: "agent-quiet-notification",
                title: SidebarAgentQuietText.notificationTitle,
                detailText: SidebarAgentQuietText.notificationSubtitle,
                paths: ["sidebar.agentQuietNotification"],
                synonyms: "sidebar.agentQuietNotification agent quiet stalled stuck notification notify alert claude codex"
            ),
        ]
    }
}
