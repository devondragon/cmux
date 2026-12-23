import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupPickerRow {
    /// Describes a saved group for the picker.
    ///
    /// The date is a weekday for the last 7 calendar days, today included, and
    /// a month and day otherwise. A group closed a year ago or more also shows
    /// the year, with a short month name so that the date fits its column.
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
        let closedDay = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: closedDay, to: today).day ?? 0
        let years = calendar.dateComponents([.year], from: closedDay, to: today).year ?? 0
        if (0..<7).contains(days) {
            let weekday = date.formatted(style.weekday(.wide))
            return String(localized: "savedWorkspaceGroups.picker.closedWeekday", defaultValue: "Closed \(weekday)")
        }
        let day = date.formatted(
            years > 0 ? style.month(.abbreviated).day().year() : style.month(.wide).day()
        )
        return String(localized: "savedWorkspaceGroups.picker.closedDate", defaultValue: "Closed \(day)")
    }
}
