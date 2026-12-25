import CmuxWorkspaces
import Foundation
import os

/// Changes the copies of saved groups in the background, in order for each group.
///
/// Work for one group runs in the order it was added, so an older save never
/// lands after a newer one. There is no order between groups, but they share
/// one store, which works on one file at a time. A slow write also delays the others.
@MainActor
final class SavedWorkspaceGroupWriteQueue {
    /// What a save wrote, or `nil` if there was nothing to write.
    typealias Outcome = Result<SavedSidebarGroup?, SavedWorkspaceGroupError>

    private struct Work {
        let number: Int
        let task: Task<Void, Never>
    }

    private static let logger = Logger(subsystem: "com.cmuxterm.app", category: "SavedWorkspaceGroups")

    /// Called when a group's copy was written, before the caller gets the outcome.
    var didWrite: @MainActor (UUID) -> Void = { _ in }
    /// Called when a group's copy was deleted or turned out to be gone.
    var didRemove: @MainActor (UUID) -> Void = { _ in }

    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    /// Its only sleep is the time limit of ``waitForAll(within:)``, because a quit cannot wait for a slow disk.
    private let clock: any Clock<Duration>
    /// The newest work of each group that has any.
    private var newestWork: [UUID: Work] = [:]
    /// How much work was ever added, for any group.
    private(set) var workCount = 0
    /// The number of the last work that was added for each group, also if it is done.
    private var lastWorkNumbers: [UUID: Int] = [:]
    private var lastApplied: [UUID: SavedWorkspaceGroupAppliedCapture] = [:]
    /// The last failure of each group since its last success, so the same one
    /// is not logged again on every autosave.
    private var loggedFailures: [UUID: String] = [:]

    init(
        store: SavedWorkspaceGroupStore<SessionWindowSnapshot>, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.store = store
        self.clock = clock
    }

    /// The groups whose copy may still change.
    var pendingIds: Set<UUID> { Set(newestWork.keys) }

    /// Merges a capture into the group's copy and writes it if something changed.
    ///
    /// - Parameters:
    ///   - onlyIfSaved: Whether a group that has no copy when the work runs stays
    ///     without one. Pass `true` for a save that nobody asked for.
    ///   - whenFinished: Runs before anyone who waits for this group goes on.
    @discardableResult
    func save(
        _ capture: SavedWorkspaceGroupCapture,
        onlyIfSaved: Bool = false,
        whenFinished: @escaping @MainActor (Outcome) -> Void = { _ in }
    ) -> Task<Outcome, Never> {
        let id = capture.group.id
        return add(for: id) { [self] in
            let update = SavedWorkspaceGroupUpdate(
                capture: capture, onlyIfSaved: onlyIfSaved, lastApplied: lastApplied[id], store: store
            )
            let finished = await Task.detached(priority: .utility) { await update.run() }.value
            lastApplied[id] = finished.applied
            switch finished.outcome {
            case .success(let written):
                loggedFailures[id] = nil
                if written != nil { didWrite(id) }
                if finished.copyIsGone { didRemove(id) }
            case .failure(let error):
                log(error, action: "saved", id: id)
            }
            whenFinished(finished.outcome)
            return finished.outcome
        }
    }

    /// Sets the date the picker shows. Does nothing if the copy is gone or unreadable.
    ///
    /// - Parameter earlierSave: A save of the group that already gives the copy
    ///   its closing date, if there is one. The date is set only if that wrote nothing.
    @discardableResult
    func markClosed(
        _ id: UUID, at date: Date, unlessWrittenBy earlierSave: Task<Outcome, Never>? = nil
    ) -> Task<Void, Never> {
        add(for: id) { [self] in
            if case .success(.some) = await earlierSave?.value { return }
            lastApplied[id] = nil
            do {
                let result = try await store.update(id: id) { saved in
                    var closed = saved
                    closed?.savedAt = date
                    return closed
                }
                if result.written == nil {
                    didRemove(id)
                } else {
                    didWrite(id)
                }
            } catch {
                log(error, action: "marked as closed", id: id)
            }
        }
    }

    /// Deletes the group's copy.
    ///
    /// - Parameter revision: The version to delete, or `nil` for whatever is there.
    /// - Returns: Why it could not be deleted, or `nil`.
    @discardableResult
    func delete(_ id: UUID, revision: SavedWorkspaceGroupRevision?) -> Task<SavedWorkspaceGroupError?, Never> {
        add(for: id) { [self] in
            lastApplied[id] = nil
            do {
                try await store.delete(id: id, revision: revision)
                loggedFailures[id] = nil
                didRemove(id)
                return nil
            } catch let error as SavedWorkspaceGroupStoreError {
                if case .notFound = error { didRemove(id) }
                log(error, action: "deleted", id: id)
                return .storage(error)
            } catch {
                log(error, action: "deleted", id: id)
                return .storage(.writeFailed(error.localizedDescription))
            }
        }
    }

    /// A number for each group that changes when work is added for it. `nil` if there never was any.
    func lastWorkNumbers(for ids: [UUID]) -> [Int?] { ids.map { lastWorkNumbers[$0] } }

    /// Waits until nothing is left to do for these groups.
    func wait(for ids: Set<UUID>) async {
        for id in ids {
            while let work = newestWork[id] { await work.task.value }
        }
    }

    /// Waits for everything that was added before this call, but not longer than `limit`.
    ///
    /// - Returns: Whether everything finished in time. What did not finish keeps running.
    func waitForAll(within limit: Duration) async -> Bool {
        let tasks = newestWork.values.map(\.task)
        guard !tasks.isEmpty else { return true }
        // A task group would wait for the work itself, however long it takes.
        let (results, continuation) = AsyncStream.makeStream(of: Bool.self)
        let waiting = Task {
            for task in tasks { await task.value }
            continuation.yield(true)
        }
        let deadline = Task { [clock] in
            guard (try? await clock.sleep(for: limit)) != nil else { return }
            continuation.yield(false)
        }
        defer {
            waiting.cancel()
            deadline.cancel()
            continuation.finish()
        }
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? false
    }

    private func add<Value: Sendable>(
        for id: UUID, _ work: @escaping @MainActor () async -> Value
    ) -> Task<Value, Never> {
        let earlier = newestWork[id]?.task
        workCount += 1
        let number = workCount
        lastWorkNumbers[id] = number
        let task = Task {
            await earlier?.value
            return await work()
        }
        newestWork[id] = Work(number: number, task: Task {
            _ = await task.value
            if newestWork[id]?.number == number { newestWork[id] = nil }
        })
        return task
    }

    private func log(_ error: any Error, action: String, id: UUID) {
        let reason = "\(action): \(error)"
        guard loggedFailures[id] != reason else { return }
        loggedFailures[id] = reason
        Self.logger.error(
            "Saved group \(id.uuidString, privacy: .public) could not be \(action, privacy: .public): \(String(describing: error), privacy: .private)"
        )
    }
}
