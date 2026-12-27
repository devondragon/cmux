/// A task whose end can be awaited with a deadline.
///
/// Awaiting `Task.value` ignores cancellation, so ``Deadline`` can't stop that wait. It can stop this one.
struct ObservedTask: Sendable {
    private let task: Task<Void, Never>
    private let ended: AsyncStream<Result<Void, any Error>>

    init(_ operation: @escaping @Sendable () async throws -> Void) {
        let (ended, continuation) = AsyncStream.makeStream(of: Result<Void, any Error>.self)
        self.ended = ended
        task = Task {
            do {
                try await operation()
                continuation.yield(.success(()))
            } catch {
                continuation.yield(.failure(error))
            }
            continuation.finish()
        }
    }

    func cancel() { task.cancel() }

    /// Returns or throws what the operation did, or throws ``Deadline/Passed``. Call it once.
    func finish() async throws {
        let result = try await Deadline().run { [ended] in
            for await result in ended { return result }
            throw CancellationError()
        }
        try result.get()
    }
}
