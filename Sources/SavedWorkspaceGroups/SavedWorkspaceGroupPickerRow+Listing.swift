import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupPickerRow {
    /// Describes a saved group for the picker.
    ///
    /// The date is a weekday for the last 7 calendar days, today included, and
    /// a month and day otherwise.
    init(listing: SavedWorkspaceGroupListing, now: Date, calendar: Calendar, locale: Locale) {
        self.init(
            id: listing.id,
            name: listing.isReadable ? listing.name ?? "" : nil,
            workspaceCount: listing.isReadable ? listing.workspaceCount : nil,
            closedText: Self.closedText(listing.savedAt, now: now, calendar: calendar, locale: locale)
        )
    }

    private static func closedText(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String? {
        // The store's value for a file without a modification date.
        guard date != .distantPast else { return nil }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        if (0..<7).contains(days) {
            let weekday = date.formatted(style.weekday(.wide))
            return String(localized: "savedWorkspaceGroups.picker.closedWeekday", defaultValue: "Closed \(weekday)")
        }
        let day = date.formatted(style.month(.wide).day())
        return String(localized: "savedWorkspaceGroups.picker.closedDate", defaultValue: "Closed \(day)")
    }
}
