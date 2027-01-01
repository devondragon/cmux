import Foundation

extension Array where Element == CuratedSettingEntry {
    /// Search entries for the rows of ``RemoteMacsSection``.
    ///
    /// None of them is a cmux.json setting, so they declare no paths and the synonyms have no dots.
    static var remoteMacsEntries: [CuratedSettingEntry] {
        let control = RemoteMacsAccessControl(RemoteMacsSettingsSnapshot())
        return [
            .init(
                section: .remoteMacs,
                id: "allow-connections",
                title: control.title,
                detailText: control.help,
                synonyms: "allow connections host share terminals remote control access"
            ),
            .init(
                section: .remoteMacs,
                id: "keep-awake",
                title: control.keepAwakeTitle,
                detailText: control.keepAwakeHelp,
                synonyms: "keep awake sleep caffeine idle power battery lid"
            ),
            .init(
                section: .remoteMacs,
                id: "port",
                title: String(localized: "settings.remoteMacs.port", defaultValue: "Port for paired Macs", bundle: .module),
                synonyms: "port listen address network"
            ),
            .init(
                section: .remoteMacs,
                id: "pair",
                title: String(localized: "settings.remoteMacs.pair", defaultValue: "Pair a Mac…", bundle: .module),
                synonyms: "pair a mac pairing code add another mac"
            )
        ]
    }
}
