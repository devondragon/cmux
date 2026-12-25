import CmuxWorkspaces
import Foundation

/// One write of a captured group over its copy: read, merge, compare and save.
///
/// ``run()`` encodes the capture, so call it off the main thread. The rest runs
/// in the store.
struct SavedWorkspaceGroupUpdate: Sendable {
    struct Finished: Sendable {
        let outcome: Result<SavedSidebarGroup?, SavedWorkspaceGroupError>
        /// What to pass as `lastApplied` next time, or `nil` to read the copy again.
        let applied: SavedWorkspaceGroupAppliedCapture?
        /// Whether nothing was written because the group has no copy any more.
        var copyIsGone = false
    }

    let capture: SavedWorkspaceGroupCapture
    /// Whether a group without a copy stays without one.
    let onlyIfSaved: Bool
    let lastApplied: SavedWorkspaceGroupAppliedCapture?
    let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>

    func run() async -> Finished {
        let id = capture.group.id
        let digest = capture.isAlwaysWritten ? nil : capture.digest()
        // Read before the copy, so a file that changes in between counts as another version.
        let revision = await store.revision(of: id)
        if let lastApplied, lastApplied.digest == digest, lastApplied.revision == revision {
            return Finished(
                outcome: lastApplied.failure.map { .failure($0) } ?? .success(nil), applied: lastApplied
            )
        }
        func applied(
            at revision: SavedWorkspaceGroupRevision?, failure: SavedWorkspaceGroupError? = nil
        ) -> SavedWorkspaceGroupAppliedCapture? {
            digest.map { SavedWorkspaceGroupAppliedCapture(digest: $0, revision: revision, failure: failure) }
        }
        do {
            let result = try await store.update(id: id) { [capture, onlyIfSaved] earlier in
                if onlyIfSaved, earlier == nil { throw SavedWorkspaceGroupStoreError.notFound(id) }
                return try capture.merged(into: earlier)
            }
            return Finished(outcome: .success(result.written), applied: applied(at: result.revision))
        } catch SavedWorkspaceGroupStoreError.notFound {
            return Finished(outcome: .success(nil), applied: nil, copyIsGone: true)
        } catch let error as SavedWorkspaceGroupStoreError {
            let failure = SavedWorkspaceGroupError.storage(error)
            switch error {
            case .unreadable, .newerFormat:
                // The same contents would fail again, so they are not read until they or the capture change.
                return Finished(outcome: .failure(failure), applied: applied(at: revision, failure: failure))
            case .notFound, .readFailed, .changed, .writeFailed, .listFailed:
                return Finished(outcome: .failure(failure), applied: nil)
            }
        } catch let error as SavedWorkspaceGroupError {
            if case .storage = error { return Finished(outcome: .failure(error), applied: nil) }
            return Finished(outcome: .failure(error), applied: applied(at: revision, failure: error))
        } catch {
            return Finished(outcome: .failure(.storage(.writeFailed(error.localizedDescription))), applied: nil)
        }
    }
}
