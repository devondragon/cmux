import CmuxAgentChat
import Observation

// Fork: DMX-17 output tokens at the bottom of the sidebar.
/// The tokens one window's agents have produced, as its sidebar shows them.
@MainActor
@Observable
final class SidebarOutputTokenTotals {
    private(set) var counts = AgentUsageTokenCounts.zero
    /// Output tokens per minute over the last five minutes; `0` when idle.
    private(set) var outputPerMinute = 0

    /// Writes only what changed, so an unchanged total redraws nothing.
    func update(counts: AgentUsageTokenCounts, outputPerMinute: Int) {
        if self.counts != counts { self.counts = counts }
        if self.outputPerMinute != outputPerMinute { self.outputPerMinute = outputPerMinute }
    }
}
