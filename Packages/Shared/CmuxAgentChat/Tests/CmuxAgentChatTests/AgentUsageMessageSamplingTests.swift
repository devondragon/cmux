import Foundation
import Testing

@testable import CmuxAgentChat

// Fork: DMX-17 per-message token counts for the sidebar total.
@Suite("AgentUsageMessageSampling")
struct AgentUsageMessageSamplingTests {
    private typealias Fixture = AgentUsageFixtures

    private func withDirectory(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-messages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(url)
    }

    private func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func append(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }

    private func date(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    @Test func repeatedLinesYieldOneMessageWithItsLastCountsAndTime() throws {
        var accumulator = AgentUsageTranscriptAccumulator(source: .claude)
        accumulator.ingest(line: Fixture.claudeAssistant(id: "m", input: 5, cacheRead: 7, output: 1, timestamp: "2026-12-27T10:00:00.000Z"))
        accumulator.ingest(line: Fixture.claudeAssistant(id: "m", input: 5, cacheRead: 7, output: 900, timestamp: "2026-12-27T10:00:04.500Z"))

        let messages = accumulator.drainMessages()
        #expect(messages == [AgentUsageMessage(
            id: "m",
            timestamp: try date("2026-12-27T10:00:04.500Z"),
            counts: AgentUsageTokenCounts(uncachedInput: 5, cacheRead: 7, output: 900)
        )])
        #expect(accumulator.drainMessages().isEmpty)
    }

    @Test func messagesWithoutAnIDTimeOrTokensAreNotReported() {
        var accumulator = AgentUsageTranscriptAccumulator(source: .claude)
        accumulator.ingest(line: Fixture.claudeAssistant(id: nil, input: 1, output: 1, timestamp: "2026-12-27T10:00:00.000Z"))
        accumulator.ingest(line: Fixture.claudeAssistant(id: "no-time", input: 1, output: 1))
        accumulator.ingest(line: Fixture.claudeAssistant(id: "zero", input: 0, output: 0, timestamp: "2026-12-27T10:00:00.000Z"))
        #expect(accumulator.drainMessages().isEmpty)
    }

    @Test func timestampsWithoutFractionalSecondsAreAccepted() throws {
        var accumulator = AgentUsageTranscriptAccumulator(source: .claude)
        accumulator.ingest(line: Fixture.claudeAssistant(id: "m", input: 1, output: 1, timestamp: "2026-12-27T10:00:00Z"))
        #expect(accumulator.drainMessages().first?.timestamp == (try date("2026-12-27T10:00:00.000Z")))
    }

    @Test func laterSamplesReturnOnlyNewMessages() async throws {
        try await withDirectory { directory in
            let url = directory.appendingPathComponent("s.jsonl")
            try write([Fixture.claudeAssistant(id: "a", input: 1, output: 10, timestamp: "2026-12-27T10:00:00.000Z")], to: url)
            let sampler = AgentUsageSampler()
            let first = await sampler.sampleUsage(transcriptPath: url.path, source: .claude)
            #expect(first.snapshot != nil)
            #expect(first.messages.map(\.id) == ["a"])
            #expect(await sampler.sampleUsage(transcriptPath: url.path, source: .claude).messages.isEmpty)

            try append(Fixture.claudeAssistant(id: "b", input: 1, output: 20, timestamp: "2026-12-27T10:01:00.000Z"), to: url)
            #expect(await sampler.sampleUsage(transcriptPath: url.path, source: .claude).messages.map(\.id) == ["b"])

            // A forgotten transcript is read from the start; the ledger drops the repeats.
            await sampler.forget(transcriptPath: url.path)
            #expect(await sampler.sampleUsage(transcriptPath: url.path, source: .claude).messages.count == 2)
        }
    }

    @Test func subagentAndWorkflowTranscriptsAreIncluded() async throws {
        try await withDirectory { directory in
            let url = directory.appendingPathComponent("session.jsonl")
            let time = "2026-12-27T10:00:00.000Z"
            // $25 per million output tokens: 1000 tokens each.
            try write([Fixture.claudeAssistant(id: "main", input: 0, output: 1000, timestamp: time)], to: url)
            let subagents = directory.appendingPathComponent("session/subagents")
            try write(
                [Fixture.claudeAssistant(id: "sub", input: 0, output: 1000, isSidechain: true, timestamp: time)],
                to: subagents.appendingPathComponent("agent-a.jsonl")
            )
            let run = subagents.appendingPathComponent("workflows/wf_1")
            try write(
                [Fixture.claudeAssistant(id: "flow", input: 0, output: 1000, isSidechain: true, timestamp: time)],
                to: run.appendingPathComponent("agent-b.jsonl")
            )
            try write(["{}"], to: run.appendingPathComponent("journal.jsonl"))

            let sample = await AgentUsageSampler().sampleUsage(transcriptPath: url.path, source: .claude)
            #expect(Set(sample.messages.map(\.id)) == ["main", "sub", "flow"])
            #expect(abs(try #require(sample.snapshot?.estimatedCost).usd - 0.075) < 1e-9)
        }
    }

    @Test func subagentsCountBeforeTheMainThreadHasAnswered() async throws {
        try await withDirectory { directory in
            let url = directory.appendingPathComponent("session.jsonl")
            try write([Fixture.claudeUserToolResult()], to: url)
            try write(
                [Fixture.claudeAssistant(id: "sub", input: 0, output: 9, isSidechain: true, timestamp: "2026-12-27T10:00:00.000Z")],
                to: directory.appendingPathComponent("session/subagents/agent-a.jsonl")
            )
            let sample = await AgentUsageSampler().sampleUsage(transcriptPath: url.path, source: .claude)
            #expect(sample.snapshot == nil)
            #expect(sample.messages.map(\.id) == ["sub"])
        }
    }

    @Test func absurdCountsAreCappedInsteadOfOverflowing() {
        var accumulator = AgentUsageTranscriptAccumulator(source: .claude)
        var ledger = AgentTokenLedger()
        let window = UUID()
        ledger.openWindow(window, at: .distantPast)
        for id in ["a", "b"] {
            accumulator.ingest(line: Fixture.claudeAssistant(id: id, input: .max, cacheRead: .max, output: .max, timestamp: "2026-12-27T10:00:00.000Z"))
        }
        ledger.record(accumulator.drainMessages(), windowID: window)
        #expect((ledger.totals(windowID: window)?.output ?? 0) > 0)
    }
}
