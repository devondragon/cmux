/// Fails a wait that takes too long, so a lost event can't hang the test run.
struct Deadline: Sendable {
    /// Thrown when the time runs out.
    struct Passed: Error {}

    var limit: Duration = .seconds(10)

    /// Runs `operation` and cancels it when the limit passes.
    func run<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw Passed() }
            return value
        }
    }
}
