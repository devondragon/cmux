import Foundation
import Testing
@testable import CmuxSettingsUI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RemoteMacsPairSheetTests {
    private let host = FakePairingHost()
    private let code = RemoteMacsPairingCode("K7QX-92MD-4HTP-W3RC")
    private let model: RemoteMacsPairingModel

    init() {
        host.offer = .code(code, expires: Date().addingTimeInterval(600))
        model = RemoteMacsPairingModel(actions: host.actions, copy: { _ in }, announce: { _ in })
    }

    /// However the sheet goes away, its view disappears. That alone has to end the code.
    @Test func codeLastsAsLongAsTheView() async throws {
        let page = HostedPage(RemoteMacsPairSheet(model: model, addresses: [RemoteMacsAddress(text: "studio.local", note: nil)], blockingMessage: nil))
        try await ChangeWaiter().wait { model.phase == .code(code) }

        page.close()
        try await ChangeWaiter().wait { host.cancels == 1 }
        #expect(model.phase == .closed)
    }

    /// The message can arrive between the click and the sheet.
    @Test func sheetThatOpensTooLateShowsNoCode() async throws {
        let page = HostedPage(RemoteMacsPairSheet(model: model, addresses: [RemoteMacsAddress(text: "studio.local", note: nil)], blockingMessage: "The port is in use."))
        defer { page.close() }
        try await ChangeWaiter().wait { host.cancels == 1 }
        #expect(model.phase == .unavailable("The port is in use."))
        #expect(host.starts == 0)
    }
}
