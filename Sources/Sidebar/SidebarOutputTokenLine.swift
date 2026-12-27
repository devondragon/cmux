import CmuxSettings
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
        if showsOutputTokens,
           SidebarFooterPresentationPolicy.isVisible(
               .outputTokens,
               presentationMode: WorkspacePresentationModeSettings.mode(for: workspacePresentationMode)
           ),
           let totals = store?.totalsByWindowID[windowId],
           totals.counts.output > 0 {
            line(for: totals)
        }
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
