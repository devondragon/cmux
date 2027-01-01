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

    @Test func theKeepAwakeSwitchChangesOnlyThat() async throws {
        defer { page.close() }
        #expect(!host.snapshot.keepsAwake)
        try await page.click(downFrom: 595) { host.snapshot.keepsAwake }
        #expect(host.snapshot.isAllowed)
        #expect(host.starts == 0)
    }

    @Test func theKeepAwakeSwitchIsLockedWhileConnectionsAreOff() async throws {
        host.snapshot.isAllowed = false
        page.close()
        let locked = HostedPage(RemoteMacsSection(actions: host.actions))
        defer { locked.close() }
        // Once down the whole page, over the same places as above.
        var clicks = 0
        try await locked.click(downFrom: 595) {
            clicks += 1
            return clicks == 55
        }
        #expect(!host.snapshot.keepsAwake)
    }

    /// An agent could otherwise read the code from a screenshot of the settings.
    @Test func settingsCanNotBeCapturedWhileTheSheetIsOpen() async throws {
        defer { page.close() }
        #expect(!page.isProtectedFromCapture)
        try await openSheet()
        #expect(page.isProtectedFromCapture)
        host.snapshot.isAllowed = false
        try await page.waitForSheetToClose()
        #expect(page.isProtectedFromCapture)
        try await page.waitUntilItCanBeCaptured()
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

    /// The app keeps the notices, so they are still there when the page opens again.
    @Test func noticesStayUntilTheUserDismissesThem() async throws {
        host.snapshot.hostNotices = [
            .init(id: UUID(), text: "Studio still lists this Mac."), .init(id: UUID(), text: "Mini still lists this Mac.")
        ]
        page.close()
        let again = HostedPage(RemoteMacsSection(actions: host.actions))
        defer { again.close() }
        #expect(host.snapshot.hostNotices.count == 2)
        // OK is at the right edge, like the other buttons. None of those opens anything here.
        try await again.click(downFrom: 595) { host.snapshot.hostNotices.isEmpty }
    }

    private func openSheet() async throws {
        try await page.openSheet()
        try await ChangeWaiter().wait { host.log.last == "started" }
    }
}
