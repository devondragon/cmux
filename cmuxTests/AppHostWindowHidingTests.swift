import AppKit
import Testing

/// Fork: guards `CmuxTestWindowHider.m`, which keeps the windows of a test run
/// out of sight of the person at the Mac.
@MainActor
@Suite(.serialized)
struct AppHostWindowHidingTests {
    private let areWindowsShown = ProcessInfo.processInfo.environment["CMUX_SHOW_TEST_WINDOWS"] == "1"

    /// AppKit makes a deferred window's screen window when it is ordered in.
    @Test(arguments: [false, true])
    func windowIsTransparentOnScreenButNotForTheApp(isDeferred: Bool) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 200, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: isDeferred
        )
        defer { window.close() }
        #expect(window.alphaValue == 1)
        #expect(!window.ignoresMouseEvents)
        window.orderFront(nil)
        #expect(window.isVisible)
        try #require(await AppKitTestEventPump().waitUntil { alphaOnScreen(window) != nil })
        #expect(alphaOnScreen(window) == (areWindowsShown ? 1 : 0))

        window.alphaValue = 0.5
        window.ignoresMouseEvents = true
        await AppKitTestEventPump().drain()
        #expect(window.alphaValue == 0.5)
        #expect(window.ignoresMouseEvents)
        #expect(alphaOnScreen(window) == (areWindowsShown ? 0.5 : 0))
    }

    private func alphaOnScreen(_ window: NSWindow) -> Double? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber))
        return (list as? [[String: Any]])?.first?[kCGWindowAlpha as String] as? Double
    }
}
