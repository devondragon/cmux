import CmuxSettings
import Foundation
import Testing
@testable import CmuxSettingsUI

@MainActor
@Suite struct RemoteMacsSettingsTests {
    private let laptop = RemoteMacsSettingsSnapshot.Laptop(id: "a1", name: "MacBook Air", pairedAt: .distantPast, isConnected: true)
    private let host = RemoteMacsSettingsSnapshot.Host(id: "b2", name: "Studio", pairedAt: .distantPast)

    @Test func pageIsListedAndSearchable() throws {
        let cases = SettingsSectionID.allCases
        #expect(SettingsSectionID(rawValue: "remoteMacs") == .remoteMacs)
        #expect(SettingsSectionID.remoteMacs.title == "Remote Macs")
        #expect(SettingsSectionID.remoteMacs.symbolName == "laptopcomputer.and.arrow.down")
        #expect(cases.firstIndex(of: .remoteMacs) == cases.firstIndex(of: .computers).map { $0 + 1 })

        let index = SettingsSearchIndex(catalog: SettingCatalog())
        #expect(index.match("pair").contains { $0.id == "section:remoteMacs" })
        #expect(index.match("pair a mac").first?.id == "setting:remoteMacs:pair")
        #expect(index.match("remote mac").first?.id == "section:remoteMacs")
        #expect(index.match("allow connections").first?.id == "setting:remoteMacs:allow-connections")
        #expect(index.match("keep this mac awake").first?.id == "setting:remoteMacs:keep-awake")
    }

    /// The pairing settings must stay out of the config file, which agents can edit.
    @Test func searchEntriesNameNoConfigPath() {
        for entry in [CuratedSettingEntry].remoteMacsEntries {
            #expect(entry.paths.isEmpty)
            #expect(!entry.synonyms.contains("."))
        }
    }

    @Test func settingFollowsTheHost() {
        let off = RemoteMacsAccessControl(RemoteMacsSettingsSnapshot(isAllowed: false))
        #expect(!off.isOn)
        #expect(off.isEnabled)
        #expect(!off.canPair)

        let on = RemoteMacsAccessControl(RemoteMacsSettingsSnapshot(isAllowed: true))
        #expect(on.isOn)
        #expect(on.isEnabled)
        #expect(on.canPair)
        #expect(on.help == "Paired Macs can use your terminals, so they can run any command on this Mac.")
    }

    @Test func managedSettingIsLockedAndSaysWhy() {
        let snapshot = RemoteMacsSettingsSnapshot(isAllowed: true, managedMessage: "Your organization turned this off.")
        let control = RemoteMacsAccessControl(snapshot)
        #expect(!control.isOn)
        #expect(!control.isEnabled)
        #expect(!control.canPair)
        #expect(control.help == "Your organization turned this off.")
    }

    @Test func unreadablePairingsBlockEveryone() {
        var snapshot = RemoteMacsSettingsSnapshot(isAllowed: true, keyMessage: "key", pairingsAreUnreadable: true)
        #expect(snapshot.pairingsMessage == "The list of paired Macs can't be read, so no Mac can connect.")
        #expect(snapshot.blockingMessage == snapshot.pairingsMessage)
        #expect(!RemoteMacsAccessControl(snapshot).canPair)
        #expect(RemoteMacsAccessControl(snapshot).isOn)

        // It is shown while the setting is off too.
        snapshot.isAllowed = false
        #expect(snapshot.pairingsMessage != nil)
        snapshot.pairingsAreUnreadable = false
        #expect(snapshot.pairingsMessage == nil)
    }

    @Test(arguments: [("key", nil, "key"), (nil, "port", "port"), ("key", "port", "key"), (nil, nil, nil)] as [(String?, String?, String?)])
    func messageThatNobodyCanConnectStopsPairing(key: String?, listener: String?, expected: String?) {
        let snapshot = RemoteMacsSettingsSnapshot(isAllowed: true, listenerMessage: listener, keyMessage: key)
        #expect(snapshot.blockingMessage == expected)
        #expect(RemoteMacsAccessControl(snapshot).canPair == (expected == nil))
    }

    @Test(arguments: [("en_US", "Paired December 27, 2026"), ("de_DE", "Paired 27. Dezember 2026")])
    func pairingDateFollowsTheLocale(locale: String, expected: String) throws {
        let noon = DateComponents(year: 2026, month: 12, day: 27, hour: 12)
        let date = try #require(Calendar(identifier: .gregorian).date(from: noon))
        #expect(RemoteMacsPairingDate(date).text(locale: Locale(identifier: locale)) == expected)
    }

    private nonisolated static let recommended = "Tailscale (recommended)"

    @Test(arguments: [
        (nil, nil, "studio.local", [("studio.local", nil)]),
        ("studio", "100.101.102.103", "studio.local", [
            ("studio", recommended), ("100.101.102.103", "Tailscale"), ("studio.local", "Same network only")
        ]),
        (nil, "100.101.102.103", "studio.local", [("100.101.102.103", recommended), ("studio.local", "Same network only")]),
        ("studio", "100.101.102.103", "", [("studio", recommended), ("100.101.102.103", "Tailscale")]),
        (nil, "100.101.102.103", "", [("100.101.102.103", recommended)]),
        (nil, nil, "", [])
    ] as [(String?, String?, String, [(String, String?)])])
    func addressesAreListedBestFirst(name: String?, tailscale: String?, hostName: String, expected: [(String, String?)]) {
        var snapshot = RemoteMacsSettingsSnapshot(hostName: hostName, tailscaleAddress: tailscale, tailscaleName: name)
        #expect(snapshot.addresses == expected.map { RemoteMacsAddress(text: $0.0, note: $0.1) })
        // Another port follows every address, and changes nothing else.
        snapshot.port = 5000
        #expect(snapshot.addresses == expected.map { RemoteMacsAddress(text: "\($0.0):5000", note: $0.1) })
    }

    @Test func voiceOverReadsAnAddressWithItsNote() {
        #expect(RemoteMacsAddress(text: "studio", note: Self.recommended).spoken == "studio, Tailscale (recommended)")
        #expect(RemoteMacsAddress(text: "studio.local", note: nil).spoken == "studio.local")
    }

    @Test(arguments: [(47611, "fd7a::1"), (5000, "[fd7a::1]:5000")])
    func ipv6AddressGetsBracketsWithAPort(port: Int, expected: String) {
        let snapshot = RemoteMacsSettingsSnapshot(tailscaleAddress: "fd7a::1", port: port)
        #expect(snapshot.addresses.map(\.text) == [expected])
    }

    @Test func portInUseMessageNamesThePort() {
        // Without a grouping separator, as the user has to type it.
        let message = RemoteMacsSettingsSnapshot(port: 47611).portInUseMessage
        #expect(message == "Port 47611 is in use by another program, so no Mac can connect. Choose another port.")
    }

    @Test(arguments: ["0", "1023", "65536", "studio", "", "-5000", "+5000", "50 00", "5000.0", "99999999999999999999", "\u{0665}\u{0660}\u{0660}\u{0660}"])
    func portFieldRefusesInvalidPorts(text: String) {
        let field = RemoteMacsPortField(text: text)
        #expect(field.port == nil)
        #expect(field.message == "Enter a port from 1024 to 65535.")
        #expect(!field.canApply(over: 47611))
    }

    @Test(arguments: [("1024", 1024), ("65535", 65535), (" 5000 ", 5000)])
    func portFieldAcceptsOtherPorts(text: String, port: Int) {
        let field = RemoteMacsPortField(text: text)
        #expect(field.port == port)
        #expect(field.message == nil)
        #expect(field.canApply(over: 47611))
        #expect(!field.canApply(over: port))
    }

    @Test func removalWarningAfterAFailedSave() {
        #expect(laptop.removalNotSavedMessage == "MacBook Air was removed, but the change couldn't be saved. It will be able to connect again after dmux restarts.")
        #expect(host.stillListsThisMacMessage == "The pairing was removed on this Mac, but \"Studio\" couldn't be reached and still lists this Mac as paired. Remove this Mac there, too.")
        #expect(host.mayListThisMacMessage == "\"Studio\" may list this Mac as paired. If it does, remove this Mac there.")
    }

    @Test func unwiredHostOffersNoCode() async {
        let actions = RemoteMacsSettingsActions()
        guard case .unavailable = await actions.startPairing() else {
            Issue.record("A host without pairing gave a code")
            return
        }
    }
}
