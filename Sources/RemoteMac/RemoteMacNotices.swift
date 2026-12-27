import Foundation
import Observation

/// Fork: results of removals, until the user has dismissed them.
///
/// A removal can take some seconds, and by then the window that asked for it may be gone. So the
/// results are kept here. The settings page and the Connect window show them while they are open,
/// and an alert does when neither is.
@MainActor
@Observable
final class RemoteMacNotices {
    /// Oldest first.
    private(set) var unread: [RemoteMacNotice] = []

    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private let showAlert: @MainActor (RemoteMacNotice) async -> Void

    /// - Parameter showAlert: Shows an alert, and returns once the user has dismissed it.
    init(showAlert: @escaping @MainActor (RemoteMacNotice) async -> Void) {
        self.showAlert = showAlert
    }

    /// Keeps a notice, unless the same one is still unread.
    func add(_ notice: RemoteMacNotice) {
        guard !unread.contains(where: { $0.subject == notice.subject && $0.text == notice.text }) else { return }
        unread.append(notice)
        guard viewers == 0 else { return }
        Task {
            await showAlert(notice)
            dismiss(notice.id)
        }
    }

    func dismiss(_ id: UUID) {
        unread.removeAll { $0.id == id }
    }

    /// Call it when something that shows ``unread`` opens.
    func beginShowing() {
        viewers += 1
    }

    /// Call it once for each ``beginShowing()``.
    func endShowing() {
        viewers -= 1
    }
}
