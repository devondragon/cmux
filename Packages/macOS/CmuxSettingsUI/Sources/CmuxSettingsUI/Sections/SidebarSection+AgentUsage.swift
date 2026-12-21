import CmuxSettings
import SwiftUI

// Fork: DMX-4 strings for the agent usage rows. They live in this package's
// catalog, so every lookup passes `bundle: .module`.
enum SidebarAgentUsageText {
    static var usageSubtitle: String {
        String(
            localized: "settings.app.showAgentUsage.contextSubtitle",
            defaultValue: "Append the model and how full the context window is to Claude Code and Codex status entries. The line turns amber at 70 percent full and red at 90 percent.",
            bundle: .module
        )
    }

    static var costTitle: String {
        String(localized: "settings.app.showAgentUsageCost", defaultValue: "Show Estimated Cost", bundle: .module)
    }

    static var costSubtitle: String {
        String(
            localized: "settings.app.showAgentUsageCost.subtitle",
            defaultValue: "Add an API list-price cost estimate for Claude Code. It is not your subscription bill.",
            bundle: .module
        )
    }
}

extension SidebarSection {
    /// The `sidebar.showAgentUsage` toggle row, followed by the
    /// `sidebar.showAgentUsageCost` row. Usage renders inside the custom
    /// metadata rows, so both are disabled while "Hide All Details" is on or
    /// custom metadata is off; the cost row is also disabled while usage is
    /// off.
    @ViewBuilder
    var agentUsageRow: some View {
        SettingsCardRow(
            configurationReview: .json("sidebar.showAgentUsage"),
            String(localized: "settings.app.showAgentUsage", defaultValue: "Show Agent Usage in Sidebar"),
            subtitle: SidebarAgentUsageText.usageSubtitle
        ) {
            Toggle("", isOn: Binding(get: { showAgentUsage.current }, set: { showAgentUsage.set($0) }))
                .labelsHidden()
                .controlSize(.small)
        }
        .disabled(hideAll.current || !showMetadata.current)
        SettingsCardDivider()
        // Fork: DMX-4 cost toggle.
        SettingsCardRow(
            configurationReview: .json("sidebar.showAgentUsageCost"),
            SidebarAgentUsageText.costTitle,
            subtitle: SidebarAgentUsageText.costSubtitle
        ) {
            Toggle("", isOn: Binding(get: { showAgentUsageCost.current }, set: { showAgentUsageCost.set($0) }))
                .labelsHidden()
                .controlSize(.small)
        }
        .disabled(hideAll.current || !showMetadata.current || !showAgentUsage.current)
        SettingsCardDivider()
    }
}
