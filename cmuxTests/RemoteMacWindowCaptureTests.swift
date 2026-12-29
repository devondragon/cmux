import AppKit
import CmuxFoundation
import CmuxRemoteMac
import Foundation
import ScreenCaptureKit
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

        private func waitUntil(_ condition: () async -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while await !condition(), ContinuousClock.now < deadline {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            }
            #expect(await condition())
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

        enum Moment: CaseIterable, Sendable { case betweenFrames, duringAFrame }
        enum Secret: CaseIterable, Sendable { case pairingForm, pairSheet }

        /// The recording is a real one, except that this test makes the pictures.
        @Test(arguments: Secret.allCases, Moment.allCases)
        func aRunningRecordingEndsWhenACodeComesUp(_ secret: Secret, _ moment: Moment) async throws {
            defer { window.close() }
            let pictures = Pictures()
            var capture = OwnWindowFrameCapture(windowID: windowID)
            capture.takeFrame = { _ in try await pictures.next() }
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            let session = WindowRecordingSession(
                id: "running", request: try WindowRecordingRequest.make(params: [:]), outputURL: output,
                windowID: windowID, windowHandle: nil, capture: capture
            )
            // The Pair sheet itself is in the settings package, whose tests check that it has the mark.
            let sheet = NSWindow(contentViewController: NSHostingController(
                rootView: Text(verbatim: "Code").modifier(WindowCaptureProtection())
            ))
            sheet.isReleasedWhenClosed = false
            let show = {
                switch secret {
                case .pairingForm: await openPairingForm()
                case .pairSheet: window.beginSheet(sheet) { _ in }
                }
            }
            if moment == .duringAFrame { pictures.onThird = show }

            try await session.start()
            if moment == .betweenFrames {
                await waitUntil { await session.status.frames >= 2 }
                await show()
            }
            await waitUntil { await !session.isRecording }

            let status = await session.status
            #expect(status.state == .failed)
            #expect(status.error == OwnWindowFrameCapture.Failure.windowIsProtected.localizedDescription)
            // What was recorded before that is kept, without the frame that may show the code.
            #expect(status.frames >= 2)
            if moment == .duringAFrame { #expect(status.frames == 2 && pictures.taken == 3) }
            if secret == .pairSheet { window.endSheet(sheet) }
        }

        /// Stands in for ScreenCaptureKit.
        @MainActor
        private final class Pictures {
            private(set) var taken = 0
            /// Runs while the third picture is being taken.
            var onThird: (() async -> Void)?

            func next() async throws -> OwnWindowFrame {
                taken += 1
                if taken == 3 { await onThird?() }
                let context = try #require(CGContext(
                    data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                ))
                return OwnWindowFrame(image: try #require(context.makeImage()), pointPixelScale: 1)
            }
        }

        #if DEBUG // The command exists only in debug builds.
        /// It captures the key window or else the terminal window, or the sheet on it.
        @Test func theDebugScreenshotCommandRefusesToo() async throws {
            // The test app may be in the background, where no window is key.
            let previous = TerminalController.shared.activeTabManagerForCallerNotification()
            let manager = TabManager(autoWelcomeIfNeeded: false, createInitialWorkspace: false)
            manager.window = window
            TerminalController.shared.setActiveTabManager(manager)
            defer {
                TerminalController.shared.setActiveTabManager(previous)
                window.close()
            }
            await openPairingForm()
            let controller = TerminalController.shared
            let answer = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: controller.captureScreenshot("pairing"))
                }
            }
            #expect(answer == "ERROR: the window shows a pairing code or a field for one, so it can't be captured")
        }
        #endif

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
