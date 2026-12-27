import AppKit
import CmuxFoundation
import CmuxRemoteMac
import Foundation
import SwiftUI
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: an agent can capture windows over the socket, and must not get a pairing code that way.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(1)))
    struct RemoteMacWindowCaptureTests {
        /// The window that connects to paired hosts, as the app makes it.
        private let controller = RemoteMacConnectWindowController(hosts: RemoteMacTestHostList([]))
        private let window: NSWindow
        private let model: RemoteMacConnectModel

        init() async throws {
            await controller.show().value
            window = try #require(controller.window)
            model = try #require(controller.model)
        }

        private var windowID: CGWindowID { CGWindowID(window.windowNumber) }

        private var canBePicked: Bool {
            WindowRecordingWindowSelection.eligibleWindows(in: NSApp).contains { $0 === window }
        }

        private func openPairingForm() async {
            model.startPairing()
            await waitUntil { window.attachedSheet?.isVisible == true }
        }

        private func waitUntil(_ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition(), ContinuousClock.now < deadline {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            }
            #expect(condition())
        }

        @Test func aWindowWithThePairingFormIsNeverPicked() async throws {
            defer { window.close() }
            #expect(canBePicked)
            await openPairingForm()
            let sheet = try #require(window.attachedSheet)
            #expect(!canBePicked)
            #expect(!WindowRecordingWindowSelection.eligibleWindows(in: NSApp).contains { $0 === sheet })
            // Neither of them, although one is the key window.
            let picked = TerminalController.shared.captureWindowID(handle: nil)
            #expect(picked != windowID)
            #expect(picked != CGWindowID(sheet.windowNumber))

            model.endPairing()
            await waitUntil { window.attachedSheet == nil }
            // The screen can still show the sheet for a moment.
            #expect(!canBePicked)
            await waitUntil { canBePicked }
        }

        /// However the window was picked, and also when it was picked before the form opened.
        @Test func neitherCaptureStartsWithThePairingForm() async throws {
            defer { window.close() }
            await openPairingForm()
            await #expect(throws: OwnWindowFrameCapture.Failure.windowIsProtected) {
                _ = try await OwnWindowFrameCapture(windowID: windowID).captureOnce()
            }
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-\(UUID().uuidString).mp4")
            let session = WindowRecordingSession(
                id: "pairing", request: try WindowRecordingRequest.make(params: [:]), outputURL: output,
                windowID: windowID, windowHandle: nil
            )
            await #expect {
                try await session.start()
            } throws: {
                if case WindowRecordingSessionError.windowIsProtected = $0 { true } else { false }
            }
            #expect(await session.stop().frames == 0)
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }

        /// A recording takes a frame at any moment.
        @Test func aFrameIsThrownAwayWhenTheFormOpensMeanwhile() async throws {
            defer { window.close() }
            let capture = OwnWindowFrameCapture(windowID: windowID)
            #expect(try await capture.whileAllowed { 1 } == 1)
            await #expect(throws: OwnWindowFrameCapture.Failure.windowIsProtected) {
                try await capture.whileAllowed { await openPairingForm() }
            }
            // The next frame isn't even taken.
            var isTaken = false
            await #expect(throws: OwnWindowFrameCapture.Failure.windowIsProtected) {
                try await capture.whileAllowed { isTaken = true }
            }
            #expect(!isTaken)
        }

        @Test func aClosedWindowIsGone() async {
            window.close()
            let capture = OwnWindowFrameCapture(windowID: .max)
            await #expect(throws: OwnWindowFrameCapture.Failure.windowGone) { try await capture.whileAllowed {} }
        }

        @Test func theRefusalSaysWhy() {
            window.close()
            #expect(OwnWindowFrameCapture.Failure.windowIsProtected.localizedDescription
                == "the window shows a pairing code or a field for one, so it can't be captured")
        }
    }
}
