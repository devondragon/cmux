import Foundation

/// When a Mac was paired, as its row and the removal dialog say it.
///
/// Two Macs can have the same name, and then this tells them apart.
struct RemoteMacsPairingDate {
    private let date: Date

    init(_ date: Date) {
        self.date = date
    }

    /// Such as "Paired December 27, 2026".
    func text(locale: Locale = .autoupdatingCurrent) -> String {
        let day = date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale))
        return String(localized: "settings.remoteMacs.pairedAt", defaultValue: "Paired \(day)", bundle: .module)
    }
}
