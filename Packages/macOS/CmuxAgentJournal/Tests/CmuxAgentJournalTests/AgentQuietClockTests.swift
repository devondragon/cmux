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
        clock.record(surfaceId: "s", agentKey: "claude_code", state: .running, nativeEvent: "UserPromptSubmit", toolCallId: nil, at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "claude_code", now: at(90)) == 90)
        clock.record(surfaceId: "s", agentKey: "claude_code", state: .running, nativeEvent: "Notification", toolCallId: nil, at: at(100))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "claude_code", now: at(130)) == 30)
    }

    @Test func anOpenToolCallIsNeverQuiet() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "t", at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_600)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: "t", at: at(3_600))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_660)) == 60)
    }

    @Test func aToolEventWithoutAnIDOnlyRefreshesTheTime() {
        // Feed telemetry repeats a tool start without its ID; counting it
        // would leave a call open forever and hide the badge.
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: nil, at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(90)) == 90)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "t", at: at(100))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: nil, at: at(200))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(900)) == nil)
    }

    @Test func anEmptyIDCountsAsNoID() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "", at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(30)) == 30)
    }

    @Test func endingTheTurnForgetsTheEntry() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: nil, at: at(0))
        clock.remove(surfaceId: "s", agentKey: "k")
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(900)) == nil)
        #expect(clock.isEmpty)
        // A new turn starts with no open tool calls left over.
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "UserPromptSubmit", toolCallId: nil, at: at(1_000))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(1_060)) == 60)
    }

    @Test func aMissingNativeEventRefreshesTheTime() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: nil, toolCallId: nil, at: at(0))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(45)) == 45)
    }

    @Test func entriesAreKeptPerSurfaceAndAgent() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "a", agentKey: "claude_code", state: .running, nativeEvent: "PreToolUse", toolCallId: "t", at: at(0))
        clock.record(surfaceId: "b", agentKey: "claude_code", state: .running, nativeEvent: "UserPromptSubmit", toolCallId: nil, at: at(0))
        clock.record(surfaceId: "b", agentKey: "codex", state: .running, nativeEvent: "UserPromptSubmit", toolCallId: nil, at: at(30))
        #expect(clock.quietDuration(surfaceId: "a", agentKey: "claude_code", now: at(60)) == nil)
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "claude_code", now: at(60)) == 60)
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "codex", now: at(60)) == 30)
        #expect(clock.entries.count == 3)
        clock.remove(surfaceId: "b", agentKey: "codex")
        #expect(clock.quietDuration(surfaceId: "b", agentKey: "codex", now: at(60)) == nil)
        clock.removeSurface("b")
        #expect(clock.entries == [AgentQuietClock.Key(surfaceId: "a", agentKey: "claude_code")])
    }

    @Test func aToolCallSeenTwiceCountsOnce() {
        // Claude's PreToolUse reaches the journal from the hook and again from
        // Feed telemetry; the tool-call ID keeps the count honest.
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "toolu_1", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "toolu_1", at: at(1))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(600)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: "toolu_1", at: at(600))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(660)) == 60)
    }

    @Test func parallelToolCallsWithIDsCloseIndependently() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "a", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "b", at: at(1))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: "a", at: at(2))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: "a", at: at(3))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(900)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUseFailure", toolCallId: "b", at: at(900))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(960)) == 60)
    }

    @Test func aPermissionPromptPausesWithoutForgettingOpenToolCalls() {
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "bash", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", state: .waiting, nativeEvent: "PermissionRequest", toolCallId: "bash", at: at(1))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(600)) == nil)
        #expect(!clock.isEmpty)
        // Approved: the long command runs with no further events.
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: nil, toolCallId: "bash", at: at(600))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_000)) == nil)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PostToolUse", toolCallId: "bash", at: at(3_000))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(3_120)) == 120)
    }

    @Test func aNewPromptForgetsToolCallsAnInterruptedTurnLeftOpen() {
        // Esc ends a turn without a Stop or a tool end.
        var clock = AgentQuietClock()
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "orphan", at: at(0))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "UserPromptSubmit", toolCallId: nil, at: at(100))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(400)) == 300)
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "PreToolUse", toolCallId: "again", at: at(500))
        clock.record(surfaceId: "s", agentKey: "k", state: .running, nativeEvent: "SessionStart", toolCallId: nil, at: at(600))
        #expect(clock.quietDuration(surfaceId: "s", agentKey: "k", now: at(660)) == 60)
    }
}
