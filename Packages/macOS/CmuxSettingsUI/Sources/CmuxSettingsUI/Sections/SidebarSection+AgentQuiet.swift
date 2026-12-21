import CmuxSettings
import SwiftUI

// Fork: DMX-5 strings for the quiet-agent rows. They live in this package's
// catalog, so every lookup passes `bundle: .module`.
enum SidebarAgentQuietText {
    static var minutesTitle: String {
        String(localized: "settings.app.agentQuietMinutes", defaultValue: "Mark Quiet Agents After", bundle: .module)
    }

    static var minutesSubtitle: String {
        String(
            localized: "settings.app.agentQuietMinutes.subtitle",
            defaultValue: "Minutes a running Claude Code or Codex agent can go without any activity before its status turns to an amber Quiet. A tool call that is still running counts as activity. 0 turns this off.",
            bundle: .module
        )
    }

    static var notificationTitle: String {
        String(localized: "settings.app.agentQuietNotification", defaultValue: "Notify When an Agent Goes Quiet", bundle: .module)
    }

    static var notificationSubtitle: String {
        String(
            localized: "settings.app.agentQuietNotification.subtitle",
            defaultValue: "Send a notification once each time an agent turns quiet.",
            bundle: .module
        )
    }
}

extension SidebarSection {
    /// Fork: DMX-5. The `sidebar.agentQuietMinutes` stepper and the
    /// `sidebar.agentQuietNotification` toggle. The badge rewrites the agent
    /// status entry, so the threshold follows the same "Hide All Details" and
    /// custom metadata gates as agent usage; the notification only needs a
    /// threshold above 0.
    @ViewBuilder
    var agentQuietRows: some View {
        SettingsCardRow(
            configurationReview: .json("sidebar.agentQuietMinutes"),
            SidebarAgentQuietText.minutesTitle,
            subtitle: SidebarAgentQuietText.minutesSubtitle,
            controlWidth: 100
        ) {
            Stepper(
                "\(agentQuietMinutes.current)",
                value: Binding(get: { agentQuietMinutes.current }, set: { agentQuietMinutes.set($0) }),
                in: SidebarCatalogSection.agentQuietMinutesRange
            )
            .accessibilityIdentifier("SettingsSidebarAgentQuietMinutesStepper")
            .accessibilityLabel(SidebarAgentQuietText.minutesTitle)
        }
        .disabled(hideAll.current || !showMetadata.current)
        SettingsCardDivider()
        SettingsCardRow(
            configurationReview: .json("sidebar.agentQuietNotification"),
            SidebarAgentQuietText.notificationTitle,
            subtitle: SidebarAgentQuietText.notificationSubtitle
        ) {
            Toggle("", isOn: Binding(get: { agentQuietNotification.current }, set: { agentQuietNotification.set($0) }))
                .labelsHidden()
                .controlSize(.small)
        }
        .disabled(agentQuietMinutes.current == 0)
        SettingsCardDivider()
    }
}
