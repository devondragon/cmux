import Testing

/// Other suites rely on this clock for deadlines, so a sleep that never ends would hang them.
@Suite struct ManualClockTests {
    private let clock = ManualClock()

    @Test func sleepEndsAtItsDeadline() async throws {
        let clock = clock
        let start = clock.now
        let short = Task { try await clock.sleep(until: start.advanced(by: .seconds(5))) }
        let long = Task { try await clock.sleep(until: start.advanced(by: .seconds(10))) }

        try await Deadline().run { await clock.waitForSleepers(2) }
        clock.advance(by: .seconds(5))
        try await Deadline().run { try await short.value }
        #expect(start.duration(to: clock.now) == .seconds(5))
        // Its deadline has passed, so this returns at once.
        try await Deadline().run { try await clock.sleep(until: start.advanced(by: .seconds(5))) }

        // A sleeper that woke early would return here instead of throwing.
        long.cancel()
        await #expect(throws: CancellationError.self) {
            try await Deadline().run { try await long.value }
        }
    }

    @Test func canceledTaskDoesNotSleep() async {
        let clock = clock
        let sleeper = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(until: clock.now.advanced(by: .seconds(5)))
        }
        await #expect(throws: CancellationError.self) {
            try await Deadline().run { try await sleeper.value }
        }
    }
}
