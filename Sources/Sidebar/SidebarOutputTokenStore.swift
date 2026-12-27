import CmuxAgentChat
import Foundation
import Observation

// Fork: DMX-17 output tokens at the bottom of the sidebar.
/// Holds each open window's token totals for the sidebar line.
///
/// `AppDelegate` reports which windows are open, and
/// ``SidebarAgentUsageCoordinator`` reports the messages it reads. Views
/// observe only their own window's ``SidebarOutputTokenTotals``. A rate can
/// only fall when a message leaves the five-minute interval, so the store
/// sleeps until then instead of ticking, and not at all while every rate is
/// zero. Nothing is saved: totals start at zero after a relaunch.
@MainActor
@Observable
final class SidebarOutputTokenStore {
    /// Shortest wait between two rate updates.
    static let minimumRefreshSeconds: TimeInterval = 10

    /// Changes only when a window opens or closes.
    private(set) var totalsByWindowID: [UUID: SidebarOutputTokenTotals] = [:]

    @ObservationIgnored private var ledger = AgentTokenLedger()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let clock: any Clock<Duration>

    /// Creates a store with no windows.
    ///
    /// - Parameters:
    ///   - now: The wall clock compared with transcript timestamps.
    ///   - clock: Clock driving the wait for the next rate change.
    init(now: @escaping () -> Date = Date.init, clock: any Clock<Duration> = ContinuousClock()) {
        self.now = now
        self.clock = clock
    }

    /// Whether a rate update is scheduled.
    var isRefreshScheduled: Bool { refreshTask != nil }

    /// Starts counting for windows that opened and drops those that closed.
    ///
    /// - Parameter windowIDs: Every open window.
    func setOpenWindows(_ windowIDs: Set<UUID>) {
        let known = ledger.windowIDs
        guard windowIDs != known else { return }
        for windowID in known.subtracting(windowIDs) {
            ledger.closeWindow(windowID)
            totalsByWindowID[windowID] = nil
        }
        for windowID in windowIDs.subtracting(known) {
            ledger.openWindow(windowID, at: now())
            totalsByWindowID[windowID] = SidebarOutputTokenTotals()
        }
        refresh()
    }

    /// Adds the messages of one transcript read.
    ///
    /// - Parameters:
    ///   - messages: The messages, repeats allowed.
    ///   - windowID: The window whose agent wrote them.
    ///   - previousWindowID: The window the agent was in before, if it moved.
    func record(_ messages: [AgentUsageMessage], windowID: UUID, previousWindowID: UUID? = nil) {
        guard !messages.isEmpty else { return }
        ledger.record(messages, windowID: windowID, previousWindowID: previousWindowID)
        refresh()
    }

    /// Publishes every window's totals and schedules the next rate change.
    func refresh() {
        let now = now()
        for (windowID, totals) in totalsByWindowID {
            totals.update(
                counts: ledger.totals(windowID: windowID) ?? .zero,
                outputPerMinute: ledger.outputPerMinute(windowID: windowID, at: now)
            )
        }
        refreshTask?.cancel()
        refreshTask = nil
        guard let change = ledger.nextRateChange() else { return }
        let delay = max(Self.minimumRefreshSeconds, change.timeIntervalSince(now))
        refreshTask = Task { [weak self, clock] in
            // Bounded, cancellable wait for a known deadline (not a poll).
            do { try await clock.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
