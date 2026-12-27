import AppKit
import SwiftUI
import Testing
@testable import CmuxSettingsUI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RemoteMacsPairSheetTests {
    /// However the sheet goes away, its view disappears. That alone has to end the code.
    @Test func codeLastsAsLongAsTheView() async throws {
        let host = FakePairingHost()
        let code = RemoteMacsPairingCode("K7QX-92MD-4HTP-W3RC")
        host.offer = .code(code, expires: Date().addingTimeInterval(600))
        let model = RemoteMacsPairingModel(actions: host.actions, copy: { _ in })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        defer { window.close() }

        window.contentView = NSHostingView(rootView: RemoteMacsPairSheet(model: model, address: "studio.local"))
        window.orderBack(nil)
        try await ChangeWaiter().wait { model.phase == .code(code) }

        window.contentView = nil
        try await ChangeWaiter().wait { host.cancels == 1 }
        #expect(model.phase == .closed)
    }
}
