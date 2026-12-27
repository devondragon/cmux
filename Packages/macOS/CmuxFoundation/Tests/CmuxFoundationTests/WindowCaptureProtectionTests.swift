import AppKit
import SwiftUI
import Testing
@testable import CmuxFoundation

@MainActor
@Suite(.serialized) struct WindowCaptureProtectionTests {
    private let protection = WindowCaptureProtection()
    /// When a mark that is gone by now has stopped counting.
    private var later: ContinuousClock.Instant { .now + WindowCaptureProtection.afterglow }

    init() { _ = NSApplication.shared }

    private func window(_ view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 100), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: view)
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        return window
    }

    @Test func coversAWindowWhileItShowsAMarkedView() {
        let marked = window(VStack { Text("Code").modifier(WindowCaptureProtection()) })
        #expect(protection.covers(marked))
        #expect(protection.covers(marked, at: later))
        // The screen may still show the old content.
        marked.contentView = NSHostingView(rootView: Text("Done"))
        #expect(protection.covers(marked))
        #expect(!protection.covers(marked, at: later))
        marked.contentView = nil
        #expect(!protection.covers(marked, at: later))
    }

    /// ScreenCaptureKit captures them together with the window.
    @Test func coversTheWindowBehindAMarkedSheetOrChild() {
        let parent = window(Text("Settings")), other = window(Text("Terminal"))
        let sheet = window(Text("Code").modifier(WindowCaptureProtection()))
        parent.orderBack(nil)
        parent.beginSheet(sheet)
        #expect(protection.covers(parent))
        #expect(!protection.covers(other))
        parent.endSheet(sheet)
        sheet.orderOut(nil)
        // Its last picture may still be on the screen.
        #expect(protection.covers(parent))
        #expect(!protection.covers(parent, at: later))
        #expect(!protection.covers(other))

        parent.addChildWindow(sheet, ordered: .above)
        #expect(protection.covers(parent))
        parent.removeChildWindow(sheet)
        #expect(!protection.covers(parent, at: later))
        parent.close()
    }
}
