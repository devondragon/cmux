@testable import CmuxSudoBroker
import Foundation
import Testing

/// A result counts as final only when nothing of its request is left, so the waiting
/// `cmux sudo` has to notice the last file going away, whichever folder it is in.
@Suite("Sudo result waiter wake-ups")
struct SudoResultWaiterWakeTests {
    @Test("The waiter returns when the last leftover of a finished request goes away",
          arguments: ["approved", "executions"])
    func lastLeftoverWakesWaiter(folder: String) throws {
        let fixture = try SudoTestFixture()
        defer { fixture.remove() }
        let requestID = "late-\(folder)"
        let leftover = folder == "approved"
            ? fixture.store.approvedScriptURL(id: requestID)
            : fixture.paths.executions.appendingPathComponent("\(requestID).json")
        try Data("root\n".utf8).write(to: fixture.store.outputURL(id: requestID))
        let expected = SudoResult(id: requestID, status: .completed, exitCode: 0)
        try fixture.store.settle(expected)

        // The waiter prints output after it starts watching and before it looks for the
        // result. The leftover appears there and goes away once the waiter sleeps.
        let io = SudoCLIIO(
            readStandardInput: { _ in Data() },
            writeStandardOutput: { _ in
                try Data("leftover\n".utf8).write(to: leftover)
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                    try? FileManager.default.removeItem(at: leftover)
                }
            },
            writeStandardError: { _ in }
        )
        let started = ContinuousClock.now

        let outcome = try SudoResultWaiter(store: fixture.store, io: io).wait(
            requestID: requestID,
            deadline: Date.now.addingTimeInterval(8),
            approvalTimeoutNote: "timed out"
        )

        #expect(outcome == .result(expected))
        #expect(ContinuousClock.now - started < .seconds(5), "only the deadline ended the wait")
    }
}
