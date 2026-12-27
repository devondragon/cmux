import Testing

/// Other suites rely on this clock for deadlines, so a sleep that never ends would hang them.
@Suite struct ManualClockTests {
    private let clock = ManualClock()

    @Test func sleepEndsAtItsDeadline() async throws {
        let start = clock.now
        let short = sleeper(until: start.advanced(by: .seconds(5)))
        let long = sleeper(until: start.advanced(by: .seconds(10)))

        try await waiter(for: 2).finish()
        clock.advance(by: .seconds(5))
        try await short.finish()
        #expect(start.duration(to: clock.now) == .seconds(5))
        // Its deadline has passed, so this returns at once.
        try await sleeper(until: start.advanced(by: .seconds(5))).finish()

        // A sleeper that woke early would return here instead of throwing.
        long.cancel()
        await #expect(throws: CancellationError.self) { try await long.finish() }
    }

    @Test func canceledTaskDoesNotSleep() async {
        let sleeper = ObservedTask { [clock] in
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(until: clock.now.advanced(by: .seconds(5)))
        }
        await #expect(throws: CancellationError.self) { try await sleeper.finish() }
    }

    @Test func waitThatEndsEarlyThrows() async {
        // One sleeper is not two.
        let sleeper = sleeper(until: clock.now.advanced(by: .seconds(5)))
        defer { sleeper.cancel() }
        let waiter = waiter(for: 2)
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.finish() }
    }

    /// Repeated, because the second wait and the sleep can start in either order.
    @Test func waitWorksAfterACanceledOne() async throws {
        for _ in 0..<100 {
            let clock = ManualClock()
            let canceled = ObservedTask { try await clock.waitForSleepers() }
            canceled.cancel()
            await #expect(throws: CancellationError.self) { try await canceled.finish() }

            let next = ObservedTask {
                try await clock.waitForSleepers()
                #expect(clock.sleeperCount == 1)
            }
            await Task.yield()
            let sleeper = ObservedTask { try await clock.sleep(until: clock.now.advanced(by: .seconds(5))) }
            try await next.finish()
            sleeper.cancel()
        }
    }

    private func sleeper(until deadline: ManualClock.Instant) -> ObservedTask {
        ObservedTask { [clock] in try await clock.sleep(until: deadline) }
    }

    private func waiter(for count: Int) -> ObservedTask {
        ObservedTask { [clock] in try await clock.waitForSleepers(count) }
    }
}
