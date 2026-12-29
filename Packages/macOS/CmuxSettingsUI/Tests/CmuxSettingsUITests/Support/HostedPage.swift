import AppKit
import CmuxFoundation
import SwiftUI
import Testing

/// A SwiftUI view in a real window that is off screen.
@MainActor
final class HostedPage {
    enum Key: Sendable {
        case escape, `return`
    }

    private let window: NSWindow

    init(_ view: some View) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 640, height: 560, alignment: .top))
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
    }

    var isSheetOpen: Bool { window.attachedSheet != nil }
    /// Whether the app's own screenshots and recordings leave this window out.
    var isProtectedFromCapture: Bool { WindowCaptureProtection().covers(window) }

    func close() {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.contentView = nil
        window.close()
    }

    /// Clicks down the left edge of the page until a button opens a sheet.
    ///
    /// SwiftUI draws its buttons itself here, and has no accessibility elements without a client.
    /// So a test can't look up a button and its place.
    func openSheet() async throws {
        try await click(downFrom: 50) { isSheetOpen }
    }

    /// Clicks down the page at one distance from its left edge, until something has happened.
    func click(downFrom x: CGFloat, until condition: () -> Bool) async throws {
        while true {
            for y in stride(from: CGFloat(550), to: 0, by: -10) {
                try click(NSPoint(x: x, y: y))
                try await nextUpdate()
                if condition() { return }
            }
        }
    }

    /// Presses a key in the sheet, after the sheet has drawn its latest state.
    func pressInSheet(_ key: Key) async throws {
        for _ in 0..<3 { try await nextUpdate() }
        let sheet = try #require(window.attachedSheet)
        let (characters, code): (String, UInt16) = key == .escape ? ("\u{1B}", 53) : ("\r", 36)
        sheet.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        )))
    }

    /// The protection ends a moment after the sheet has closed.
    func waitUntilItCanBeCaptured() async throws {
        while isProtectedFromCapture { try await nextUpdate() }
    }

    func waitForSheetToClose() async throws {
        while isSheetOpen { try await nextUpdate() }
    }

    private func click(_ point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
    }

    /// AppKit announces no change of these, so this looks again each time the run loop has done its work.
    private func nextUpdate() async throws {
        try Task.checkCancellation()
        await withCheckedContinuation { continuation in
            // After the observer that commits the changes to windows, which has order 2000000.
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in
                continuation.resume()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        for window in [window, window.attachedSheet].compactMap({ $0 }) { window.layoutIfNeeded() }
    }
}
