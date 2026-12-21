import CmuxAgentJournal
import CmuxSettings
import Foundation

extension Notification.Name {
    /// Fork: DMX-5. Posted when workspaces' quiet-agent text changes; the
    /// `workspaceIds` user-info entry is a `Set<UUID>`.
    static let agentQuietStateDidChange = Notification.Name("cmux.agentQuietStateDidChange")
}

// Fork: DMX-5 stalled-agent badge.
/// Tracks running agents' last activity for the sidebar "Quiet" badge.
///
/// The journal projection feeds every attributed agent event through
/// ``record(panelId:workspaceId:agentKey:phase:nativeEvent:)``. While any
/// agent is tracked, a 30-second timer announces workspaces whose quiet
/// minute count changed, so the sidebar rebuilds their rows, and sends the
/// optional notification once per quiet stretch.
@MainActor
final class AgentQuietMonitor {
    static let shared = AgentQuietMonitor()

    static let tickInterval: TimeInterval = 30
    /// Agents whose tool starts and ends both carry a tool-call ID. Others
    /// would look quiet during a long tool call.
    static let trackedAgentKeys: Set<String> = ["claude_code", "codex"]
    private static let workspaceIdsKey = "workspaceIds"

    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private let now: () -> Date
    private let schedulesTimer: Bool
    private let panelExists: @MainActor (UUID) -> Bool
    private let sendNotification: @MainActor (_ workspaceId: UUID, _ panelId: UUID, _ minutes: Int) -> Void

    private var clock = AgentQuietClock()
    private var workspaceIdByPanelKey: [String: UUID] = [:]
    /// Quiet minutes last announced per agent, for entries at or past the threshold.
    private var announcedMinutes: [AgentQuietClock.Key: Int] = [:]
    private var notifiedKeys: Set<AgentQuietClock.Key> = []
    private var timer: Timer?

    init(
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init,
        schedulesTimer: Bool = true,
        panelExists: (@MainActor (UUID) -> Bool)? = nil,
        sendNotification: (@MainActor (_ workspaceId: UUID, _ panelId: UUID, _ minutes: Int) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        self.now = now
        self.schedulesTimer = schedulesTimer
        self.panelExists = panelExists ?? { AppDelegate.shared?.workspaceContainingPanel(panelId: $0) != nil }
        self.sendNotification = sendNotification ?? Self.deliverNotification
    }

    var isTracking: Bool { !clock.isEmpty }

    static func workspaceIds(from notification: Notification) -> Set<UUID> {
        notification.userInfo?[workspaceIdsKey] as? Set<UUID> ?? []
    }

    /// Records one agent event for a panel.
    ///
    /// - Parameters:
    ///   - workspaceId: The sidebar workspace that owns the panel, or `nil`
    ///     for a Dock panel, which has no row and is not tracked.
    ///   - phase: The agent's combined phase after the event; `nil` means the
    ///     lifecycle was cleared.
    ///   - nativeEvent: The producer's hook event name, or `nil`.
    ///   - toolCallId: The native tool-call ID, when the event has one.
    func record(
        panelId: UUID,
        workspaceId: UUID?,
        agentKey: String,
        phase: AgentLifecyclePhase?,
        nativeEvent: String?,
        toolCallId: String? = nil
    ) {
        guard Self.trackedAgentKeys.contains(agentKey) else { return }
        let surfaceId = panelId.uuidString
        let key = AgentQuietClock.Key(surfaceId: surfaceId, agentKey: agentKey)
        let previousWorkspaceId = workspaceIdByPanelKey[surfaceId]
        // A row can show "Quiet" from a rebuild before any tick announced it,
        // so check the clock itself, not only what was announced.
        let threshold = Self.thresholdMinutes(defaults: defaults)
        let wasQuiet = announcedMinutes.removeValue(forKey: key) != nil
            || quietMinutes(for: key, thresholdMinutes: threshold, now: now()) != nil
        let state: AgentQuietClock.State?
        switch phase {
        case .running: state = .running
        // A prompt pauses the clock but keeps open tool calls: an approved
        // command keeps running after it.
        case .needsInput: state = .waiting
        default: state = nil
        }
        if let workspaceId, let state {
            clock.record(
                surfaceId: surfaceId, agentKey: agentKey, state: state,
                nativeEvent: nativeEvent, toolCallId: toolCallId, at: now()
            )
            workspaceIdByPanelKey[surfaceId] = workspaceId
        } else {
            clock.remove(surfaceId: surfaceId, agentKey: agentKey)
        }
        notifiedKeys.remove(key)
        // Any activity clears a badge that is showing, without waiting a tick.
        if wasQuiet, let shownIn = previousWorkspaceId ?? workspaceId {
            announce([shownIn])
        }
        pruneWorkspaceMap()
        updateTimer()
    }

    /// Forgets every agent on a closed panel.
    func removePanel(_ panelId: UUID) {
        let surfaceId = panelId.uuidString
        let shownIn = workspaceIdByPanelKey[surfaceId]
        let hadBadge = announcedMinutes.keys.contains { $0.surfaceId == surfaceId }
        clock.removeSurface(surfaceId)
        notifiedKeys = notifiedKeys.filter { $0.surfaceId != surfaceId }
        pruneWorkspaceMap()
        if hadBadge, let shownIn { announce([shownIn]) }
        updateTimer()
    }

    /// Whole quiet minutes per status key for one workspace, only for agents
    /// at or past `thresholdMinutes`. A threshold of 0 turns the badge off.
    func quietMinutesByStatusKey(workspaceId: UUID, thresholdMinutes: Int, now: Date) -> [String: Int] {
        guard thresholdMinutes > 0 else { return [:] }
        var result: [String: Int] = [:]
        for key in clock.entries where workspaceIdByPanelKey[key.surfaceId] == workspaceId {
            guard let minutes = quietMinutes(for: key, thresholdMinutes: thresholdMinutes, now: now) else { continue }
            result[key.agentKey] = max(result[key.agentKey] ?? 0, minutes)
        }
        return result
    }

    /// Announces changed workspaces and sends due notifications.
    func tick() {
        // Panels closed without a final lifecycle event.
        for surfaceId in Set(clock.entries.map(\.surfaceId)) {
            if let panelId = UUID(uuidString: surfaceId), !panelExists(panelId) {
                removePanel(panelId)
            }
        }
        let threshold = Self.thresholdMinutes(defaults: defaults)
        let notifies = threshold > 0
            && UserDefaultsSettingsClient(defaults: defaults).value(for: SidebarCatalogSection().agentQuietNotification)
        let current = now()
        var changed: Set<UUID> = []
        for key in clock.entries {
            let minutes = quietMinutes(for: key, thresholdMinutes: threshold, now: current)
            guard minutes != announcedMinutes[key] else { continue }
            announcedMinutes[key] = minutes
            guard let workspaceId = workspaceIdByPanelKey[key.surfaceId] else { continue }
            changed.insert(workspaceId)
            if let minutes, notifies, !notifiedKeys.contains(key),
               let panelId = UUID(uuidString: key.surfaceId) {
                notifiedKeys.insert(key)
                sendNotification(workspaceId, panelId, minutes)
            }
        }
        if !changed.isEmpty { announce(changed) }
    }

    // MARK: - Private

    private func quietMinutes(for key: AgentQuietClock.Key, thresholdMinutes: Int, now: Date) -> Int? {
        guard thresholdMinutes > 0,
              let seconds = clock.quietDuration(surfaceId: key.surfaceId, agentKey: key.agentKey, now: now) else {
            return nil
        }
        let minutes = Int(seconds / 60)
        return minutes >= thresholdMinutes ? minutes : nil
    }

    private func announce(_ workspaceIds: Set<UUID>) {
        notificationCenter.post(
            name: .agentQuietStateDidChange,
            object: nil,
            userInfo: [Self.workspaceIdsKey: workspaceIds]
        )
    }

    private func pruneWorkspaceMap() {
        let live = Set(clock.entries.map(\.surfaceId))
        workspaceIdByPanelKey = workspaceIdByPanelKey.filter { live.contains($0.key) }
        announcedMinutes = announcedMinutes.filter { live.contains($0.key.surfaceId) }
    }

    private func updateTimer() {
        guard schedulesTimer else { return }
        if clock.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private static func thresholdMinutes(defaults: UserDefaults) -> Int {
        let range = SidebarCatalogSection.agentQuietMinutesRange
        let value = UserDefaultsSettingsClient(defaults: defaults).value(for: SidebarCatalogSection().agentQuietMinutes)
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private static func deliverNotification(workspaceId: UUID, panelId: UUID, minutes: Int) {
        guard let located = AppDelegate.shared?.workspaceContainingPanel(
            panelId: panelId,
            preferredWorkspaceId: workspaceId
        ) else { return }
        AgentNotificationDelivery().enqueue(
            workspaceID: located.workspace.id,
            surfaceID: panelId,
            title: located.workspace.title,
            subtitle: String(localized: "sidebar.agentQuiet.notification.subtitle", defaultValue: "Agent is quiet"),
            body: notificationBody(minutes: minutes),
            category: .other,
            pending: false
        )
    }

    static func notificationBody(minutes: Int) -> String {
        String(
            localized: "sidebar.agentQuiet.notification.body",
            defaultValue: "No agent activity for \(minutes) min"
        )
    }
}
