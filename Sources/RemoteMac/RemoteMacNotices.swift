import Foundation
import Observation

/// Fork: results of removals, until the user has dismissed them.
///
/// A removal can take some seconds, and by then the window that asked for it may be gone. So the
/// results are kept here. The settings page and the Connect window show them while they are open.
/// Results that arrive while neither is open go into an alert, one alert at a time.
@MainActor
@Observable
final class RemoteMacNotices {
    /// Oldest first.
    private(set) var unread: [RemoteMacNotice] = []

    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private let alerts: any RemoteMacAlerting
    /// The notices that need an alert, because nothing has shown them.
    @ObservationIgnored private var unseen: Set<UUID> = []
    /// The notices in the alert that is open.
    @ObservationIgnored private var alerted: Set<UUID> = []
    @ObservationIgnored private var alert: Task<Void, Never>?

    init(alerts: any RemoteMacAlerting) {
        self.alerts = alerts
    }

    /// Keeps a notice, unless the same one is still unread.
    func add(_ notice: RemoteMacNotice) {
        guard !unread.contains(where: { $0.subject == notice.subject && $0.text == notice.text }) else { return }
        unread.append(notice)
        guard viewers == 0 else { return }
        unseen.insert(notice.id)
        startAlert()
    }

    func dismiss(_ id: UUID) {
        dismiss { $0.id == id }
    }

    /// Dismisses what is left about a Mac, because it isn't true any more.
    func dismissAll(about subject: RemoteMacNotice.Subject) {
        dismiss { $0.subject == subject }
    }

    private func dismiss(_ fits: (RemoteMacNotice) -> Bool) {
        let ids = Set(unread.filter(fits).map(\.id))
        guard !ids.isEmpty else { return }
        unread.removeAll { ids.contains($0.id) }
        unseen.subtract(ids)
        // The next alert has the rest.
        if !alerted.isDisjoint(with: ids) { alert?.cancel() }
    }

    /// Call it when something that shows ``unread`` opens. It takes over from an alert.
    func beginShowing() {
        viewers += 1
        unseen = []
        alert?.cancel()
    }

    /// Call it once for each ``beginShowing()``.
    func endShowing() {
        viewers -= 1
    }

    private func startAlert() {
        guard alert == nil, !unseen.isEmpty else { return }
        alert = Task {
            await alerts.waitUntilPossible()
            // Everything that has arrived by now goes into one alert.
            let notices = unread.filter { unseen.contains($0.id) }
            if !Task.isCancelled, !notices.isEmpty {
                alerted = Set(notices.map(\.id))
                let wasRead = await alerts.show(notices.map(\.text).joined(separator: "\n\n"))
                alerted = []
                if wasRead { for notice in notices { dismiss(notice.id) } }
            }
            alert = nil
            startAlert()
        }
    }
}
