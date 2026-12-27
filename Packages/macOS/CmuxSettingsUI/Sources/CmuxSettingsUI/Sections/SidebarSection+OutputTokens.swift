import CmuxSettings
import SwiftUI

// Fork: DMX-17 strings for the output token row. They live in this package's
// catalog, so every lookup passes `bundle: .module`.
enum SidebarOutputTokensText {
    static var title: String {
        String(localized: "settings.app.showOutputTokens", defaultValue: "Show Output Tokens in Sidebar", bundle: .module)
    }

    static var subtitle: String {
        String(
            localized: "settings.app.showOutputTokens.subtitle",
            defaultValue: "Show how many tokens Claude Code agents produced since the window opened, and the recent rate per minute, at the bottom of the sidebar.",
            bundle: .module
        )
    }
}

extension SidebarSection {
    /// Fork: DMX-17. The `sidebar.showOutputTokens` toggle. The line is part
    /// of the sidebar footer, so hiding workspace details does not disable it.
    @ViewBuilder
    var outputTokensRow: some View {
        SettingsCardRow(
            configurationReview: .json("sidebar.showOutputTokens"),
            SidebarOutputTokensText.title,
            subtitle: SidebarOutputTokensText.subtitle
        ) {
            Toggle("", isOn: Binding(get: { showOutputTokens.current }, set: { showOutputTokens.set($0) }))
                .labelsHidden()
                .controlSize(.small)
        }
        SettingsCardDivider()
    }
}
