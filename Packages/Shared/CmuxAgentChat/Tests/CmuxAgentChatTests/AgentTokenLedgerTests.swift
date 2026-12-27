import Foundation
import Testing

@testable import CmuxAgentChat

// Fork: DMX-17 per-window token totals.
@Suite("AgentTokenLedger")
struct AgentTokenLedgerTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let windowA = UUID()
    private let windowB = UUID()

    private func message(_ id: String, at seconds: TimeInterval, output: Int, input: Int = 0) -> AgentUsageMessage {
        AgentUsageMessage(
            id: id,
            timestamp: start.addingTimeInterval(seconds),
            counts: AgentUsageTokenCounts(uncachedInput: input, output: output)
        )
    }

    private func ledger(b openedAfter: TimeInterval = 0) -> AgentTokenLedger {
        var ledger = AgentTokenLedger()
        ledger.openWindow(windowA, at: start)
        ledger.openWindow(windowB, at: start.addingTimeInterval(openedAfter))
        return ledger
    }

    @Test func repeatedMessagesCountOnceWithTheFinalOutput() {
        var ledger = ledger()
        ledger.record([message("m", at: 1, output: 3, input: 10)], windowID: windowA)
        ledger.record([message("m", at: 2, output: 500, input: 10)], windowID: windowA)
        ledger.record([message("m", at: 2, output: 500, input: 10)], windowID: windowA)
        // A fork taken mid-reply holds an unfinished copy.
        ledger.record([message("m", at: 1, output: 3, input: 10)], windowID: windowA)
        #expect(ledger.totals(windowID: windowA) == AgentUsageTokenCounts(uncachedInput: 10, output: 500))
    }

    @Test func aMessageStaysWithTheWindowThatReportedItFirst() {
        var ledger = ledger()
        ledger.record([message("m", at: 1, output: 3)], windowID: windowA)
        ledger.record([message("m", at: 2, output: 40), message("n", at: 3, output: 5)], windowID: windowB)
        #expect(ledger.totals(windowID: windowA)?.output == 40)
        #expect(ledger.totals(windowID: windowB)?.output == 5)
    }

    @Test func messagesFromBeforeTheWindowOpenedAreIgnored() {
        var ledger = ledger(b: 100)
        ledger.record([message("old", at: 99, output: 7), message("new", at: 100, output: 2)], windowID: windowB)
        #expect(ledger.totals(windowID: windowB)?.output == 2)
    }

    @Test func aClosedWindowIsDroppedButItsMessagesAreNotCountedElsewhere() {
        var ledger = ledger()
        ledger.record([message("m", at: 1, output: 9)], windowID: windowA)
        ledger.closeWindow(windowA)
        // The last read of a session can arrive after its window closed.
        ledger.record([message("late", at: 5, output: 9)], windowID: windowA)
        #expect(ledger.totals(windowID: windowA) == nil)

        ledger.record([message("m", at: 1, output: 9), message("late", at: 5, output: 9)], windowID: windowB)
        #expect(ledger.totals(windowID: windowB) == .zero)
    }

    @Test func openingAnOpenWindowAgainKeepsItsTotals() {
        var ledger = ledger()
        ledger.record([message("m", at: 1, output: 9)], windowID: windowA)
        ledger.openWindow(windowA, at: start.addingTimeInterval(50))
        #expect(ledger.totals(windowID: windowA)?.output == 9)
    }

    @Test func theRateAveragesFiveMinutesAndFallsToZero() {
        var ledger = ledger()
        ledger.record([message("a", at: 0, output: 1000), message("b", at: 60, output: 4000)], windowID: windowA)
        #expect(ledger.outputPerMinute(windowID: windowA, at: start.addingTimeInterval(60)) == 1000)
        #expect(ledger.nextRateChange() == start.addingTimeInterval(300))
        #expect(ledger.outputPerMinute(windowID: windowA, at: start.addingTimeInterval(300)) == 800)
        #expect(ledger.nextRateChange() == start.addingTimeInterval(360))
        #expect(ledger.outputPerMinute(windowID: windowA, at: start.addingTimeInterval(360)) == 0)
        #expect(ledger.nextRateChange() == nil)
        #expect(ledger.totals(windowID: windowA)?.output == 5000)
    }

    @Test func aSmallRateIsNotShownAsZero() {
        var ledger = ledger()
        ledger.record([message("a", at: 0, output: 1)], windowID: windowA)
        #expect(ledger.outputPerMinute(windowID: windowA, at: start) == 1)
        #expect(ledger.outputPerMinute(windowID: windowB, at: start) == 0)
    }

    @Test func closingWindowsDropsMessagesNoOpenWindowCanCount() {
        var ledger = ledger(b: 100)
        ledger.record([message("old", at: 1, output: 1), message("new", at: 150, output: 1)], windowID: windowA)
        #expect(ledger.trackedMessageCount == 2)
        ledger.closeWindow(windowA)
        #expect(ledger.trackedMessageCount == 1)
        ledger.closeWindow(windowB)
        #expect(ledger.trackedMessageCount == 0)
    }

    @Test func aCorrectedMessageReplacesItsCounts() {
        var ledger = ledger()
        ledger.record([message("m", at: 1, output: 5, input: 1)], windowID: windowA)
        ledger.record([message("m", at: 1, output: 5, input: 30)], windowID: windowA)
        #expect(ledger.totals(windowID: windowA) == AgentUsageTokenCounts(uncachedInput: 30, output: 5))
    }

    @Test func anUnreadMessageFromBeforeAMoveStaysWithThePreviousWindow() {
        var ledger = ledger(b: 100)
        ledger.record(
            [message("before", at: 50, output: 7), message("after", at: 150, output: 2), message("old", at: -1, output: 9)],
            windowID: windowB,
            previousWindowID: windowA
        )
        #expect(ledger.totals(windowID: windowA)?.output == 7)
        #expect(ledger.totals(windowID: windowB)?.output == 2)
    }

    @Test func aLongHistoryIsRecordedQuickly() {
        var ledger = ledger()
        let messages = (0..<50_000).map { message("m\($0)", at: 1, output: 1) }
        let elapsed = ContinuousClock().measure { ledger.record(messages, windowID: windowA) }
        #expect(ledger.totals(windowID: windowA)?.output == 50_000)
        // Copying the recent ids for every message takes minutes here.
        #expect(elapsed < .seconds(5))
    }
}
