import Foundation

/// Keeps an announced log out or shutdown apart from a quit that really happens.
///
/// macOS announces a power-off before it asks each app to quit, and another app
/// can still stop it. The app counts as terminating from the announcement on,
/// but only until ``end()`` if no quit follows. That is when the user closes a
/// window, or some time after the save that the announcement caused.
@MainActor
final class PowerOffAnnouncement {
    private let clock: any Clock<Duration>
    private let limit: Duration
    private let setTerminating: @MainActor (Bool) -> Void
    /// Whether the app counts as terminating only because of an announcement.
    private var isOnlyReason = false
    /// The announcement whose save is still wanted.
    private var current: Int?
    private var count = 0
    private var quitHasSaved = false
    private var expiry: Task<Void, Never>?

    /// - Parameters:
    ///   - limit: How long the announcement lasts after its save.
    ///   - setTerminating: Changes whether the app counts as terminating.
    init(
        clock: any Clock<Duration> = ContinuousClock(),
        limit: Duration = .seconds(60),
        setTerminating: @escaping @MainActor (Bool) -> Void
    ) {
        self.clock = clock
        self.limit = limit
        self.setTerminating = setTerminating
    }

    /// Notes an announcement. It replaces an earlier one.
    ///
    /// - Parameter isAlreadyTerminating: Whether the app counts as terminating now.
    /// - Returns: What to pass to ``maySave(_:)`` and ``didSave(_:)``, or `nil`
    ///   if a quit has saved already.
    func begin(isAlreadyTerminating: Bool) -> Int? {
        guard !quitHasSaved else { return nil }
        if !isAlreadyTerminating { isOnlyReason = true }
        expiry?.cancel()
        expiry = nil
        count += 1
        current = count
        setTerminating(true)
        return count
    }

    /// Whether the announcement's save is still wanted. It is not after ``end()``,
    /// a newer announcement or ``quitWillSave()``.
    func maySave(_ announcement: Int) -> Bool { current == announcement }

    /// Lets the announcement end after the limit, unless a quit was confirmed.
    func didSave(_ announcement: Int) {
        guard isOnlyReason, current == announcement else { return }
        expiry = Task { [weak self, clock, limit] in
            guard (try? await clock.sleep(for: limit)) != nil, !Task.isCancelled,
                  let self, self.current == announcement else { return }
            self.end()
        }
    }

    /// Ends the announcement, and the app goes on as usual. Does nothing if
    /// there is none or the app really quits.
    func end() {
        guard isOnlyReason else { return }
        isOnlyReason = false
        current = nil
        expiry?.cancel()
        expiry = nil
        setTerminating(false)
    }

    /// Notes that the app really quits, so the announcement no longer ends.
    func quitIsCertain() {
        isOnlyReason = false
        expiry?.cancel()
        expiry = nil
    }

    /// Notes that the quit saves the session now and then stops the agents. A
    /// search for agents that began earlier must not be saved after that.
    func quitWillSave() {
        quitIsCertain()
        current = nil
        quitHasSaved = true
    }
}
