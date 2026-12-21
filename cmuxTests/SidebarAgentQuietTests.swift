import CmuxAgentJournal
import CmuxSettings
import CmuxSidebar
import Foundation
import Testing
@testable import cmux_DEV

// Fork: DMX-5 stalled-agent badge.
@MainActor
@Suite("SidebarAgentQuiet")
struct SidebarAgentQuietTests {
    private static let start = Date(timeIntervalSince1970: 2_000_000)

    private static func entry(
        key: String = "claude_code",
        value: String = "Running",
        color: String? = "#4C8DFF",
        workState: SidebarAgentWorkState? = .running
    ) -> SidebarStatusEntry {
        SidebarStatusEntry(
            key: key, value: value, icon: "bolt.fill", color: color, priority: 5,
            timestamp: Date(timeIntervalSince1970: 10), workState: workState
        )
    }

    private static func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "SidebarAgentQuietTests.\(UUID().uuidString)")!
    }

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private struct Harness {
        let monitor: AgentQuietMonitor
        let clock: Clock
        let center: NotificationCenter
        let defaults: UserDefaults
        let sent: SentNotifications
    }

    private final class SentNotifications {
        var items: [(workspaceId: UUID, panelId: UUID, minutes: Int)] = []
    }

    private static func makeHarness(minutes: Int = 5, notify: Bool = false) -> Harness {
        let defaults = makeDefaults()
        defaults.set(minutes, forKey: SidebarCatalogSection().agentQuietMinutes.userDefaultsKey)
        defaults.set(notify, forKey: SidebarCatalogSection().agentQuietNotification.userDefaultsKey)
        let clock = Clock(start)
        let center = NotificationCenter()
        let sent = SentNotifications()
        let monitor = AgentQuietMonitor(
            defaults: defaults,
            notificationCenter: center,
            now: { clock.now },
            schedulesTimer: false,
            sendNotification: { workspaceId, panelId, minutes in
                sent.items.append((workspaceId, panelId, minutes))
            }
        )
        return Harness(monitor: monitor, clock: clock, center: center, defaults: defaults, sent: sent)
    }

    // MARK: Decorator

    @Test func aQuietRunningEntryShowsQuietMinutesInAmber() {
        let decorated = SidebarAgentQuietDecorator.decorate([Self.entry()], quietMinutesByStatusKey: ["claude_code": 6])
        #expect(decorated.count == 1)
        #expect(decorated[0].value == "Quiet 6m")
        #expect(decorated[0].color == "#FF9500")
        #expect(decorated[0].key == "claude_code")
        #expect(decorated[0].workState == .running)
        #expect(decorated[0].icon == "bolt.fill")
    }

    @Test func entriesThatAreNotRunningOrNotQuietAreUnchanged() {
        let waiting = Self.entry(value: "Waiting", workState: .waiting)
        let subagents = Self.entry(value: "Running subagents", workState: .subagents)
        let other = Self.entry(key: "codex")
        let input = [waiting, subagents, other]
        #expect(SidebarAgentQuietDecorator.decorate(input, quietMinutesByStatusKey: ["claude_code": 9]) == input)
        #expect(SidebarAgentQuietDecorator.decorate([Self.entry()], quietMinutesByStatusKey: [:]) == [Self.entry()])
    }

    @Test func theErrorColorIsKept() {
        let failed = Self.entry(color: "#ff453a")
        let decorated = SidebarAgentQuietDecorator.decorate([failed], quietMinutesByStatusKey: ["claude_code": 7])
        #expect(decorated[0].value == "Quiet 7m")
        #expect(decorated[0].color == "#ff453a")
    }

    @Test func usageTextFollowsTheQuietText() {
        let quiet = SidebarAgentQuietDecorator.decorate([Self.entry()], quietMinutesByStatusKey: ["claude_code": 6])
        let usage = SidebarAgentUsage(modelName: "Opus 4.8", contextFraction: 0.42, estimatedCostUSD: nil,
                                      contextTokens: 420_000, contextWindow: 1_000_000)
        let decorated = SidebarAgentUsageFormatter(locale: Locale(identifier: "en_US"))
            .decorate(quiet, usageByStatusKey: ["claude_code": usage])
        #expect(decorated[0].value == "Quiet 6m · Opus 4.8 · 420K/1M · 42%")
        #expect(decorated[0].color == "#FF9500")
    }

    // MARK: Monitor

    @Test func minutesAppearOnlyAtTheThresholdAndOnlyForThatWorkspace() {
        let h = Self.makeHarness(minutes: 5)
        let workspace = UUID(), otherWorkspace = UUID(), panel = UUID()
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "UserPromptSubmit")
        h.clock.now = Self.start.addingTimeInterval(4 * 60 + 59)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now).isEmpty)
        h.clock.now = Self.start.addingTimeInterval(6 * 60 + 30)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now) == ["claude_code": 6])
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: otherWorkspace, thresholdMinutes: 5, now: h.clock.now).isEmpty)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 0, now: h.clock.now).isEmpty)
    }

    @Test func theQuietestPanelWinsForAKey() {
        let h = Self.makeHarness()
        let workspace = UUID(), a = UUID(), b = UUID()
        h.monitor.record(panelId: a, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: nil)
        h.clock.now = Self.start.addingTimeInterval(120)
        h.monitor.record(panelId: b, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: nil)
        h.clock.now = Self.start.addingTimeInterval(9 * 60)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now) == ["claude_code": 9])
    }

    @Test func anOpenToolCallOrAWaitForTheUserIsNeverQuiet() {
        let h = Self.makeHarness()
        let workspace = UUID(), panel = UUID()
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "PreToolUse", toolCallId: "t1")
        h.clock.now = Self.start.addingTimeInterval(3_600)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now).isEmpty)
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "PostToolUse", toolCallId: "t1")
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .needsInput, nativeEvent: "Notification")
        h.clock.now = Self.start.addingTimeInterval(7_200)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now).isEmpty)
        #expect(h.monitor.isTracking)
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .idle, nativeEvent: "Stop")
        #expect(!h.monitor.isTracking)
    }

    @Test func anApprovedLongCommandStaysBusyAfterThePermissionPrompt() {
        let h = Self.makeHarness()
        let workspace = UUID(), panel = UUID()
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "PreToolUse", toolCallId: "bash")
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .needsInput, nativeEvent: "PermissionRequest", toolCallId: "bash")
        h.clock.now = Self.start.addingTimeInterval(30)
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: nil)
        h.clock.now = Self.start.addingTimeInterval(1_800)
        #expect(h.monitor.quietMinutesByStatusKey(workspaceId: workspace, thresholdMinutes: 5, now: h.clock.now).isEmpty)
    }

    @Test func dockPanelsWithoutAWorkspaceAreNotTracked() {
        let h = Self.makeHarness()
        h.monitor.record(panelId: UUID(), workspaceId: nil, agentKey: "claude_code", phase: .running, nativeEvent: nil)
        #expect(!h.monitor.isTracking)
    }

    @Test func aTickAnnouncesChangedWorkspacesAndNotifiesOnce() {
        let h = Self.makeHarness(minutes: 5, notify: true)
        let workspace = UUID(), panel = UUID()
        var announced: [Set<UUID>] = []
        let token = h.center.addObserver(forName: .agentQuietStateDidChange, object: nil, queue: nil) { note in
            announced.append(AgentQuietMonitor.workspaceIds(from: note))
        }
        defer { h.center.removeObserver(token) }

        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: nil)
        h.clock.now = Self.start.addingTimeInterval(60)
        h.monitor.tick()
        #expect(announced.isEmpty)

        h.clock.now = Self.start.addingTimeInterval(5 * 60 + 1)
        h.monitor.tick()
        #expect(announced == [[workspace]])
        #expect(h.sent.items.count == 1)
        #expect(h.sent.items.first?.minutes == 5)

        // Same minute: nothing new. Next minute: the row text changes, no second notification.
        h.monitor.tick()
        h.clock.now = Self.start.addingTimeInterval(6 * 60 + 1)
        h.monitor.tick()
        #expect(announced == [[workspace], [workspace]])
        #expect(h.sent.items.count == 1)

        // Activity clears the badge at once and re-arms the notification.
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "PreToolUse", toolCallId: "t9")
        #expect(announced.count == 3)
        h.monitor.record(panelId: panel, workspaceId: workspace, agentKey: "claude_code", phase: .running, nativeEvent: "PostToolUse", toolCallId: "t9")
        h.clock.now = h.clock.now.addingTimeInterval(5 * 60 + 1)
        h.monitor.tick()
        #expect(h.sent.items.count == 2)
    }

    @Test func noNotificationWhenTheSettingIsOff() {
        let h = Self.makeHarness(minutes: 5, notify: false)
        h.monitor.record(panelId: UUID(), workspaceId: UUID(), agentKey: "claude_code", phase: .running, nativeEvent: nil)
        h.clock.now = Self.start.addingTimeInterval(30 * 60)
        h.monitor.tick()
        #expect(h.sent.items.isEmpty)
    }

    // MARK: Settings

    @Test func thresholdDefaultsToFiveMinutesAndIsClamped() {
        let defaults = Self.makeDefaults()
        #expect(SidebarWorkspaceDetailSettings(defaults: defaults).agentQuietMinutes == 5)
        defaults.set(99, forKey: "sidebarAgentQuietMinutes")
        #expect(SidebarWorkspaceDetailSettings(defaults: defaults).agentQuietMinutes == 60)
        defaults.set(-3, forKey: "sidebarAgentQuietMinutes")
        #expect(SidebarWorkspaceDetailSettings(defaults: defaults).agentQuietMinutes == 0)
        #expect(!SidebarCatalogSection().agentQuietNotification.defaultValue)
    }

    @Test func thresholdChangesTheRowPresentationKey() {
        let defaults = Self.makeDefaults()
        let five = SidebarWorkspaceSnapshotFactory.presentationKey(
            settings: SidebarTabItemSettingsSnapshot(defaults: defaults), showsAgentActivity: true, customColorHex: nil)
        defaults.set(10, forKey: "sidebarAgentQuietMinutes")
        let ten = SidebarWorkspaceSnapshotFactory.presentationKey(
            settings: SidebarTabItemSettingsSnapshot(defaults: defaults), showsAgentActivity: true, customColorHex: nil)
        #expect(five != ten)
    }
}
