import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupPickerRow {
    /// Describes a saved group for the picker.
    init(listing: SavedWorkspaceGroupListing, isOpen: Bool, now: Date, calendar: Calendar, locale: Locale) {
        self.init(
            id: listing.id,
            name: listing.isReadable ? listing.name ?? "" : nil,
            workspaces: listing.isReadable ? listing.workspaces.enumerated().map { index, workspace in
                WorkspaceLine(
                    id: index,
                    name: workspace.name
                        ?? String(localized: "workspace.displayName.fallback", defaultValue: "Workspace"),
                    tabCount: workspace.tabCount
                )
            } : nil,
            closedText: Self.closedText(listing.savedAt, now: now, calendar: calendar, locale: locale),
            isOpen: isOpen
        )
    }

    /// Says when a group was closed, with the time of day.
    ///
    /// The day is "today", "yesterday", a weekday for 2 to 6 calendar days ago,
    /// and a month and day otherwise. A year or more away, it also shows the
    /// year, with a short month name so that the date fits its column. A date
    /// in the future, after a clock change, is always a month and day.
    static func closedText(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String? {
        // The store's value for a file without a modification date.
        guard date != .distantPast else { return nil }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style.hour().minute())
        // From noon to noon, because a clock change can make a day start at 1:00.
        let closedDay = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let today = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let days = calendar.dateComponents([.day], from: closedDay, to: today).day ?? 0
        let years = calendar.dateComponents([.year], from: closedDay, to: today).year ?? 0
        if date <= now {
            switch days {
            case 0:
                return String(localized: "savedWorkspaceGroups.picker.closedToday", defaultValue: "Closed today at \(time)")
            case 1:
                return String(
                    localized: "savedWorkspaceGroups.picker.closedYesterday", defaultValue: "Closed yesterday at \(time)"
                )
            case 2...6:
                let weekday = date.formatted(style.weekday(.wide))
                return String(
                    localized: "savedWorkspaceGroups.picker.closedWeekday", defaultValue: "Closed \(weekday) at \(time)"
                )
            default:
                break
            }
        }
        let day = date.formatted(
            years == 0 ? style.month(.wide).day() : style.month(.abbreviated).day().year()
        )
        return String(localized: "savedWorkspaceGroups.picker.closedDate", defaultValue: "Closed \(day) at \(time)")
    }
}
