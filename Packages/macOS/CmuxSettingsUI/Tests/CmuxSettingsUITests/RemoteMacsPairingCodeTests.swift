import AppKit
import Foundation
import Testing
@testable import CmuxSettingsUI

@MainActor
@Suite struct RemoteMacsPairingCodeTests {
    private let code = RemoteMacsPairingCode("K7QX-92MD-4HTP-W3RC")

    @Test func isSpokenOneCharacterAtATime() {
        #expect(code.spoken == "K, 7, Q, X, 9, 2, M, D, 4, H, T, P, W, 3, R, C")
    }

    @Test func printingShowsNoCharacters() {
        var dumped = ""
        dump(RemoteMacsPairingOffer.code(code, expires: .distantFuture), to: &dumped)
        dump(RemoteMacsPairingModel.Phase.code(code), to: &dumped)
        for text in [String(describing: code), String(reflecting: code), "\(RemoteMacsPairingModel.Phase.code(code))", dumped] {
            #expect(!text.contains("K7QX"))
        }
    }

    @Test func copyIsMarkedConcealed() {
        // A pasteboard of its own, so the user's is never touched.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        RemoteMacsCodePasteboard(pasteboard: pasteboard).copy(code)

        #expect(pasteboard.string(forType: .string) == "K7QX-92MD-4HTP-W3RC")
        #expect(pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
        #expect(pasteboard.pasteboardItems?.count == 1)
    }
}
