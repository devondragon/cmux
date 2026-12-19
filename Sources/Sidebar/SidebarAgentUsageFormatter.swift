import CmuxSidebar
import Foundation

/// Formats coding-agent usage for the sidebar and appends it to the matching
/// agent status entry, e.g. `Running · Opus 4.8 · 420K/1M · 42%`.
///
/// The token pair and percentage show how full the model's context window
/// is; the line turns amber at 70% and red at 90%. When `showsCost` is on,
/// a dollar figure follows: an estimate at published API list prices,
/// prefixed with the localized "estimated" marker, suffixed with `+` when
/// some usage could not be priced, and explained in the entry's tooltip.
struct SidebarAgentUsageFormatter {
    /// Separator between the status text and each usage component.
    static let separator = " · "

    // Fork: DMX-4 fill warning colors and optional cost.
    /// Entry color once the context window is at least 70% full.
    static let warningColorHex = "#FF9500"
    /// Entry color once the context window is at least 90% full.
    static let criticalColorHex = "#FF3B30"
    /// The color agent reporters give a failed agent; the fill warning never
    /// replaces it.
    static let errorColorHex = "#FF453A"

    let locale: Locale
    /// Whether the summary includes the estimated API cost
    /// (`sidebar.showAgentUsageCost`).
    let showsCost: Bool

    /// Creates a formatter.
    /// - Parameters:
    ///   - locale: Locale for the token, percent and currency formats.
    ///   - showsCost: Whether to append the estimated API cost.
    init(locale: Locale = .current, showsCost: Bool = false) {
        self.locale = locale
        self.showsCost = showsCost
    }

    /// The warning color for a context fill, or `nil` below 70% or when the
    /// fill is unknown. Compares the whole percent the summary shows, so the
    /// color starts exactly when the text reads 70% or 90%.
    static func colorHex(forContextFraction fraction: Double?) -> String? {
        guard let fraction else { return nil }
        let percent = (fraction * 100).rounded(.toNearestOrEven)
        if percent >= 90 { return criticalColorHex }
        if percent >= 70 { return warningColorHex }
        return nil
    }

    /// Tooltip for an entry that shows an estimated cost (resolved once;
    /// the app language only changes across launches).
    static let costHelpText = String(
        localized: "sidebar.agentUsage.costHelp",
        defaultValue: "Cost is an API list-price estimate, not your subscription bill."
    )

    /// The compact usage summary, e.g. `Opus 4.8 · 420K/1M · 42%`.
    ///
    /// Components that are unknown (tokens, context window, price) are
    /// omitted; the price is also omitted unless `showsCost` is on.
    func summary(for usage: SidebarAgentUsage) -> String {
        var parts = [usage.modelName]
        // Fork: DMX-4 token pair before the percent.
        if let tokens = usage.contextTokens {
            let tokenText = compact(tokens)
            parts.append(usage.contextWindow.map { "\(tokenText)/\(compact($0))" } ?? tokenText)
        }
        if let fraction = usage.contextFraction {
            parts.append(fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale)))
        }
        if showsCost, let cost = usage.estimatedCostUSD { // Fork: DMX-4 optional cost
            let costText = cost.formatted(.currency(code: "USD").precision(.fractionLength(2)).locale(locale))
            // The tilde marks the figure as an estimate, the plus a lower bound.
            parts.append(usage.costIsLowerBound
                ? String(localized: "sidebar.agentUsage.estimatedCostAtLeast", defaultValue: "~\(costText)+")
                : String(localized: "sidebar.agentUsage.estimatedCost", defaultValue: "~\(costText)"))
        }
        return parts.joined(separator: Self.separator)
    }

    private func compact(_ tokens: Int) -> String {
        tokens.formatted(.number.notation(.compactName).locale(locale))
    }

    /// Appends usage to each status entry whose key has usage.
    ///
    /// - Parameters:
    ///   - entries: Status entries in display order.
    ///   - usageByStatusKey: Usage keyed by agent status key; pass an empty
    ///     dictionary when `sidebar.showAgentUsage` is off.
    /// - Returns: The entries, with matching values extended in place.
    func decorate(
        _ entries: [SidebarStatusEntry],
        usageByStatusKey: [String: SidebarAgentUsage]
    ) -> [SidebarStatusEntry] {
        guard !usageByStatusKey.isEmpty else { return entries }
        return entries.map { entry in
            guard let usage = usageByStatusKey[entry.key] else { return entry }
            return SidebarStatusEntry(
                key: entry.key,
                value: entry.value + Self.separator + summary(for: usage),
                icon: entry.icon,
                // Fork: DMX-4 fill warning color, except over a failed agent's color.
                color: entry.color?.uppercased() == Self.errorColorHex
                    ? entry.color
                    : Self.colorHex(forContextFraction: usage.contextFraction) ?? entry.color,
                url: entry.url,
                priority: entry.priority,
                format: entry.format,
                timestamp: entry.timestamp,
                helpText: showsCost && usage.estimatedCostUSD != nil ? Self.costHelpText : entry.helpText,
                workState: entry.workState
            )
        }
    }
}
