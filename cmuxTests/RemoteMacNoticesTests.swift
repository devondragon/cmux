import AppKit
import CmuxRemoteMac
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: who shows the results of removals, and for how long.
@MainActor
@Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(1)))
struct RemoteMacNoticesTests {
    private let alerts = RemoteMacTestAlerts()
    private let notices: RemoteMacNotices
    private let studio = RemoteMacNotice.Subject.host(MobileHostAuthorizationTests.newMacID())
    private let mini = RemoteMacNotice.Subject.host(MobileHostAuthorizationTests.newMacID())

    init() {
        notices = RemoteMacNotices(alerts: alerts)
        alerts.staysOpen = true
    }

    @Test func oneAlertAtATimeHasEverythingThatWaited() async {
        notices.add(RemoteMacNotice(about: studio, text: "1"))
        await eventually { alerts.open == "1" }
        for text in ["2", "3", "3"] { notices.add(RemoteMacNotice(about: mini, text: text)) }
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.texts == ["1"])
        alerts.pressOK()
        await eventually { alerts.open == "2\n\n3" }
        #expect(notices.unread.map(\.text) == ["2", "3"])
        alerts.pressOK()
        await eventually { alerts.open == nil && notices.unread.isEmpty }
        #expect(alerts.texts == ["1", "2\n\n3"])
    }

    @Test func anAlertWaitsForAFreeWindow() async {
        alerts.isPossible = false
        notices.add(RemoteMacNotice(about: studio, text: "1"))
        for _ in 0..<20 { await Task.yield() }
        notices.add(RemoteMacNotice(about: mini, text: "2"))
        #expect(alerts.texts.isEmpty)
        alerts.isPossible = true
        await eventually { alerts.open == "1\n\n2" }

        // Whoever opens the window or the page in the meantime sees them there.
        alerts.pressOK()
        await eventually { notices.unread.isEmpty }
        alerts.isPossible = false
        notices.add(RemoteMacNotice(about: studio, text: "3"))
        notices.beginShowing()
        alerts.isPossible = true
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.texts == ["1\n\n2"])
        #expect(notices.unread.map(\.text) == ["3"])
    }

    @Test func aViewerTakesOverFromTheAlert() async {
        notices.add(RemoteMacNotice(about: studio, text: "1"))
        await eventually { alerts.open == "1" }
        notices.beginShowing()
        await eventually { alerts.open == nil }
        #expect(notices.unread.map(\.text) == ["1"])

        // It has been seen, so closing the window brings no alert back. Only something new does.
        notices.endShowing()
        for _ in 0..<20 { await Task.yield() }
        #expect(alerts.texts == ["1"])
        notices.add(RemoteMacNotice(about: mini, text: "2"))
        await eventually { alerts.open == "2" }
        #expect(notices.unread.map(\.text) == ["1", "2"])
    }

    @Test func dismissingANoticeClosesItsAlert() async throws {
        alerts.isPossible = false
        notices.add(RemoteMacNotice(about: studio, text: "1"))
        notices.add(RemoteMacNotice(about: mini, text: "2"))
        alerts.isPossible = true
        await eventually { alerts.open == "1\n\n2" }
        // Studio was paired again. The other one is still news.
        notices.dismissAll(about: studio)
        await eventually { alerts.open == "2" }
        notices.dismiss(try #require(notices.unread.first).id)
        await eventually { alerts.open == nil }
        #expect(notices.unread.isEmpty)
        #expect(alerts.texts == ["1\n\n2", "2"])
    }

    /// Real sheets on a real window. One belongs to another dialog.
    @Test func theAlertIsTheOnlySheet() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        let other = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false
        )
        other.isReleasedWhenClosed = false
        window.beginSheet(other) { _ in }
        #expect(window.attachedSheet === other)
        let notices = RemoteMacNotices(alerts: RemoteMacAlerts(window: { window }))
        notices.add(RemoteMacNotice(about: studio, text: "1"))
        for _ in 0..<20 { await Task.yield() }
        #expect(window.attachedSheet === other)
        #expect(window.sheets == [other])

        window.endSheet(other)
        other.orderOut(nil)
        await eventually { window.attachedSheet != nil && window.attachedSheet !== other }
        let alert = try #require(window.attachedSheet)
        notices.beginShowing()
        await eventually { window.attachedSheet == nil }
        #expect(!alert.isVisible)
        #expect(notices.unread.count == 1)

        notices.endShowing()
        notices.add(RemoteMacNotice(about: mini, text: "2"))
        await eventually { window.attachedSheet != nil }
        window.endSheet(try #require(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        await eventually { notices.unread.map(\.text) == ["1"] }
    }

    /// AppKit doesn't publish its sheets, so this looks again and again.
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("It didn't happen", sourceLocation: sourceLocation)
    }
}
