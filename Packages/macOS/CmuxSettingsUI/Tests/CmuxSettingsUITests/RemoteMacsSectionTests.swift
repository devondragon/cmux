import AppKit
import SwiftUI
import Testing
@testable import CmuxSettingsUI

/// Hosts the real page in a window that is off screen, and uses its real buttons.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteMacsSectionTests {
    private let host = FakePairingHost()
    private let page: HostedPage

    init() {
        host.offer = .code(RemoteMacsPairingCode("K7QX-92MD-4HTP-W3RC"), expires: Date().addingTimeInterval(600))
        page = HostedPage(RemoteMacsSection(actions: host.actions))
    }

    @Test func turningTheSettingOffClosesTheSheet() async throws {
        defer { page.close() }
        try await openSheet()
        host.snapshot.isAllowed = false
        try await page.waitForSheetToClose()
        try await ChangeWaiter().wait { host.cancels > 0 }
        #expect(host.cancels == 1)
    }

    @Test func losingTheListenerEndsTheCodeInTheOpenSheet() async throws {
        defer { page.close() }
        try await openSheet()
        host.snapshot.listenerMessage = "The port is in use."
        try await ChangeWaiter().wait { host.cancels > 0 }
        #expect(page.isSheetOpen)
        #expect(host.starts == 1)
    }

    @Test(arguments: [HostedPage.Key.escape, .return])
    func keyClosesTheSheetAfterPairing(key: HostedPage.Key) async throws {
        defer { page.close() }
        try await openSheet()
        host.pair("MacBook Air")
        try await ChangeWaiter().wait { host.nameStreamsEnded == 1 }
        try await page.pressInSheet(key)
        try await page.waitForSheetToClose()
    }

    @Test(arguments: [HostedPage.Key.escape, .return])
    func keyClosesTheSheetAfterARefusal(key: HostedPage.Key) async throws {
        defer { page.close() }
        host.offer = .unavailable("No code.")
        try await openSheet()
        try await page.pressInSheet(key)
        try await page.waitForSheetToClose()
    }

    private func openSheet() async throws {
        try await page.openSheet()
        try await ChangeWaiter().wait { host.log.last == "started" }
    }
}
