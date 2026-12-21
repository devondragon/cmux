import Foundation
import Testing
@testable import CmuxAgentJournal

// Fork: DMX-5 stalled-agent badge.
@Suite("Agent quiet clock")
struct AgentQuietClockTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func quietTimeCountsFromTheLastEventWhileRunning() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "claude_code", isRunning: true, nativeEvent: "UserPromptSubmit", at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "claude_code", now: at(90)) == 90)
        clock.record(surfaceId: "s", agentKey: "claude_code", isRunning: true, nativeEvent: "Notification", at: at(100))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "claude_code", now: at(130)) == 30)
    }

    @Test func anOpenToolCallIsNeverQuiet() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PreToolUse", at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_600)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PostToolUse", at: at(3_600))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_660)) == 60)
    }

    @Test func parallelToolCallsStayBusyUntilTheLastOneEnds() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PreToolUse", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PreToolUse", at: at(1))
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PostToolUse", at: at(2))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(900)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PostToolUseFailure", at: at(900))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(960)) == 60)
    }

    @Test func extraToolEndsNeverCountBelowZero() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PostToolUse", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PostToolUse", at: at(1))
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PreToolUse", at: at(2))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(600)) == nil)
    }

    @Test func leavingTheRunningPhaseForgetsTheEntry() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "PreToolUse", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", isRunning: false, nativeEvent: "Stop", at: at(10))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(900)) == nil)
        #expect(clock.isEmpty)
        // A new turn starts with no open tool calls left over.
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: "UserPromptSubmit", at: at(1_000))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(1_060)) == 60)
    }

    @Test func aMissingNativeEventRefreshesTheTime() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", isRunning: true, nativeEvent: nil, at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(45)) == 45)
    }

    @Test func entriesAreKeptPerSurfaceAndAgent() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "a", agentKey: "claude_code", isRunning: true, nativeEvent: "PreToolUse", at: at(0))
        clock.record(surfaceId: "b", agentKey: "claude_code", isRunning: true, nativeEvent: "UserPromptSubmit", at: at(0))
        clock.record(surfaceId: "b", agentKey: "codex", isRunning: true, nativeEvent: "UserPromptSubmit", at: at(30))
        #expect(clock.quietDuration(surfaceId: "a", agentKey: "claude_code", now: at(60)) == nil)
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "claude_code", now: at(60)) == 60)
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "codex", now: at(60)) == 30)
        #expect(clock.entries.count == 3)
        clock.remove(surfaceId: "b", agentKey: "codex")
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "codex", now: at(60)) == nil)
        clock.removeSurface("b")
        #expect(clock.entries == [AgentQuietClock.Key(surfaceId: "a", agentKey: "claude_code")])
    }
}
