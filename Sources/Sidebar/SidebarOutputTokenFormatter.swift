import CmuxAgentChat
import Foundation

// Fork: DMX-17 output tokens at the bottom of the sidebar.
/// Formats a window's token totals for its sidebar line and tooltip.
struct SidebarOutputTokenFormatter {
    let locale: Locale

    init(locale: Locale = .current) {
        self.locale = locale
    }

    /// `1.2M output`
    func total(output: Int) -> String {
        let count = compact(output)
        return String(localized: "sidebar.outputTokens.total", defaultValue: "\(count) output")
    }

    /// `1.2M output · 14K/min`, without the rate when it is zero.
    func summary(output: Int, perMinute: Int) -> String {
        let total = total(output: output)
        guard perMinute > 0 else { return total }
        let count = compact(perMinute)
        let rate = String(localized: "sidebar.outputTokens.rate", defaultValue: "\(count)/min")
        return total + SidebarAgentUsageFormatter.separator + rate
    }

    /// Exact counts of every token class, one per line.
    func helpText(for counts: AgentUsageTokenCounts) -> String {
        let input = exact(counts.uncachedInput)
        let cacheWrite = exact(counts.cacheWrite5m + counts.cacheWrite1h)
        let cacheRead = exact(counts.cacheRead)
        let output = exact(counts.output)
        return String(
            localized: "sidebar.outputTokens.help",
            defaultValue: "Claude tokens since this window opened\nInput: \(input)\nCache write: \(cacheWrite)\nCache read: \(cacheRead)\nOutput: \(output)"
        )
    }

    private func compact(_ tokens: Int) -> String {
        tokens.formatted(.number.notation(.compactName).locale(locale))
    }

    private func exact(_ tokens: Int) -> String {
        tokens.formatted(.number.locale(locale))
    }
}
