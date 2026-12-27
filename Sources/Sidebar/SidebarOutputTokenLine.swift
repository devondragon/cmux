import CmuxFoundation
import CmuxSettings
import CmuxSettingsUI
import SwiftUI

// Fork: DMX-17 output tokens at the bottom of the sidebar.
/// The last line of the sidebar footer: `↑ 1.2M output · 14K/min`.
///
/// Reads only its own window's totals, so token updates redraw this line and
/// nothing else in the sidebar. A narrow sidebar drops the rate first.
struct SidebarOutputTokenLine: View {
    let windowId: UUID
    @Environment(SidebarOutputTokenStore.self) private var store: SidebarOutputTokenStore?
    @LiveSetting(\.sidebar.showOutputTokens) private var showsOutputTokens
    @AppStorage(WorkspacePresentationModeSettings.modeKey)
    private var workspacePresentationMode = WorkspacePresentationModeSettings.defaultMode.rawValue

    var body: some View {
        if let totals = store?.totalsByWindowID[windowId],
           Self.isVisible(
               setting: showsOutputTokens,
               presentationMode: WorkspacePresentationModeSettings.mode(for: workspacePresentationMode),
               output: totals.counts.output
           ) {
            line(for: totals)
        }
    }

    /// Hidden when the setting is off, in minimal mode, and before the first tokens.
    static func isVisible(
        setting: Bool,
        presentationMode: WorkspacePresentationModeSettings.Mode,
        output: Int
    ) -> Bool {
        setting && output > 0
            && SidebarFooterPresentationPolicy.isVisible(.outputTokens, presentationMode: presentationMode)
    }

    private func line(for totals: SidebarOutputTokenTotals) -> some View {
        let formatter = SidebarOutputTokenFormatter()
        let summary = formatter.summary(output: totals.counts.output, perMinute: totals.outputPerMinute)
        return ViewThatFits(in: .horizontal) {
            Text(verbatim: "↑ " + summary)
            Text(verbatim: "↑ " + formatter.total(output: totals.counts.output))
        }
        .lineLimit(1)
        .cmuxFont(size: 11)
        .monospacedDigit()
        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        .padding(.leading, 5)
        .contentShape(Rectangle())
        .safeHelp(formatter.helpText(for: totals.counts))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityIdentifier("SidebarOutputTokens")
    }
}
