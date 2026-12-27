import CMUXAgentLaunch
import CmuxAgentChat
import CmuxSettings
import CmuxSidebar
import Foundation
import Testing
@testable import cmux_DEV

// Fork: DMX-17 output tokens at the bottom of the sidebar.
@MainActor
@Suite("SidebarOutputTokens")
struct SidebarOutputTokenTests {
    private struct UnlimitedLog: SidebarLogEntryLimitProviding {
        let configuredMaxSidebarLogEntries: Int? = nil
    }

    @MainActor
    private final class WallClock {
        var now = Fixture.openedAt
    }

    /// Transcript files, a store with two open windows and a coordinator
    /// whose workspaces can be moved between them.
    @MainActor
    private final class Fixture {
        let directory: URL
        let defaults: UserDefaults
        let store: SidebarOutputTokenStore
        let windowA = UUID()
        let windowB = UUID()
        let workspace = UUID()
        let metadata = WorkspaceSidebarMetadataModel(limitProvider: UnlimitedLog())
        let clock = WallClock()
        var windowByWorkspace: [UUID: UUID] = [:]
        var windowByPane: [UUID: UUID] = [:]
        private(set) var coordinator: SidebarAgentUsageCoordinator!
        private var eventSeconds: TimeInterval = 0
        static let openedAt = Date(timeIntervalSince1970: 1_800_000_000)

        init(rows: Bool = false, tokens: Bool? = nil) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("tokens-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let defaults = UserDefaults(suiteName: "SidebarOutputTokenTests.\(UUID().uuidString)")!
            defaults.set(!rows, forKey: SidebarCatalogSection().hideAllDetails.userDefaultsKey)
            if let tokens { defaults.set(tokens, forKey: SidebarCatalogSection().showOutputTokens.userDefaultsKey) }
            self.defaults = defaults
            store = SidebarOutputTokenStore(now: { [clock] in clock.now })
            store.setOpenWindows([windowA, windowB])
            windowByWorkspace[workspace] = windowA
            coordinator = SidebarAgentUsageCoordinator(
                defaults: defaults,
                coalesceInterval: .zero,
                tokenStore: store,
                windowLookup: { [unowned self] workspace, pane in
                    if let pane { windowByPane[pane] } else { windowByWorkspace[workspace] }
                }
            ) { [metadata] _ in metadata }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func path(_ name: String) -> String { directory.appendingPathComponent("\(name).jsonl").path }

        func write(_ id: String, output: Int, to name: String, at seconds: TimeInterval = 1) throws {
            let time = Self.openedAt.addingTimeInterval(seconds).formatted(.iso8601)
            let line = """
            {"type":"assistant","isSidechain":false,"timestamp":"\(time)","message":{"id":"\(id)","model":"claude-opus-4-8","usage":{"input_tokens":2,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":\(output)}}}

            """
            let path = path(name)
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            let handle = try #require(FileHandle(forWritingAtPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        }

        func send(
            _ name: WorkstreamEvent.HookEventName,
            session: String,
            workspace: UUID? = nil,
            pane: UUID? = nil,
            source: String = "claude"
        ) {
            eventSeconds += 1
            coordinator.noteHookEvent(WorkstreamEvent(
                sessionId: session,
                hookEventName: name,
                source: source,
                workspaceId: (workspace ?? self.workspace).uuidString,
                surfaceId: pane?.uuidString,
                transcriptPath: path(session),
                receivedAt: Date(timeIntervalSince1970: eventSeconds)
            ))
        }

        func output(_ window: UUID) -> Int? { store.totalsByWindowID[window]?.counts.output }
    }

    // MARK: Counting

    @Test func eachWindowCountsItsOwnWorkspacesWhileRowsAreHidden() async throws {
        let fixture = try Fixture()
        let other = UUID()
        fixture.windowByWorkspace[other] = fixture.windowB
        try fixture.write("a", output: 100, to: "A")
        try fixture.write("b", output: 7, to: "B")
        fixture.send(.preToolUse, session: "A")
        fixture.send(.preToolUse, session: "B", workspace: other)
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 100)
        #expect(fixture.output(fixture.windowB) == 7)
    }

    @Test func tokensStayWithTheWindowThatProducedThemWhenAWorkspaceMoves() async throws {
        let fixture = try Fixture()
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()

        fixture.windowByWorkspace[fixture.workspace] = fixture.windowB
        try fixture.write("b", output: 30, to: "A")
        fixture.send(.postToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 100)
        #expect(fixture.output(fixture.windowB) == 30)
    }

    @Test func aMovedPaneCountsForItsNewWindowEvenWhenEventsNameTheOldWorkspace() async throws {
        let fixture = try Fixture()
        let pane = UUID()
        fixture.windowByPane[pane] = fixture.windowB
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A", pane: pane)
        await fixture.coordinator.waitUntilIdle()

        // The pane closes before the queued event that reads its last message.
        fixture.windowByPane[pane] = nil
        try fixture.write("b", output: 5, to: "A")
        fixture.send(.stop, session: "A", pane: pane)
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 0)
        #expect(fixture.output(fixture.windowB) == 105)
    }

    @Test func anEventWithoutAPaneKeepsAMovedPaneInItsNewWindow() async throws {
        let fixture = try Fixture()
        let pane = UUID()
        fixture.windowByPane[pane] = fixture.windowB
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A", pane: pane)
        await fixture.coordinator.waitUntilIdle()

        // Some hooks send only the workspace the pane started in.
        try fixture.write("b", output: 5, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 0)
        #expect(fixture.output(fixture.windowB) == 105)
    }

    @Test func theLastMessageOfAnEndedSessionIsCounted() async throws {
        let fixture = try Fixture()
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()

        // The workspace closes, and only then does the agent report its end.
        try fixture.write("last", output: 5, to: "A")
        fixture.windowByWorkspace[fixture.workspace] = nil
        fixture.send(.sessionEnd, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 105)
    }

    @Test func aReadDiscardedByTheRowStillCounts() async throws {
        let fixture = try Fixture(rows: true)
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await yield { fixture.coordinator.isReading(sessionID: "A") }
        try #require(fixture.coordinator.isReading(sessionID: "A"))

        // SessionStart cancels the read in progress, and no other read sees its message.
        fixture.send(.sessionStart, session: "A")
        await fixture.coordinator.waitUntilIdle()
        await yield { fixture.output(fixture.windowA) == 100 }
        #expect(fixture.output(fixture.windowA) == 100)
    }

    @Test func aSessionThatEndsBeforeItsFirstReadIsCountedAndCanResume() async throws {
        let fixture = try Fixture()
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        fixture.send(.sessionEnd, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 100)

        try fixture.write("b", output: 5, to: "A")
        fixture.send(.sessionStart, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 105, "the whole transcript is read again, and only the new message counts")
    }

    @Test func aMessageUnreadBeforeAMoveToANewWindowStaysWithTheOldWindow() async throws {
        let fixture = try Fixture()
        try fixture.write("a", output: 1, to: "A", at: 1)
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        try fixture.write("b", output: 100, to: "A", at: 5)

        let windowC = UUID()
        fixture.clock.now = Fixture.openedAt.addingTimeInterval(10)
        fixture.store.setOpenWindows([fixture.windowA, fixture.windowB, windowC])
        fixture.windowByWorkspace[fixture.workspace] = windowC
        try fixture.write("c", output: 30, to: "A", at: 20)
        fixture.send(.postToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 101)
        #expect(fixture.output(windowC) == 30)
    }

    /// Lets other main-actor work run until `condition` holds, within a bound.
    private func yield(until condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { await Task.yield() }
    }

    // MARK: Setting

    @Test func turningTheSettingOffStopsReadingAndOnCatchesUp() async throws {
        let fixture = try Fixture(tokens: false)
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.coordinator.scheduledFlushCount == 0)
        #expect(fixture.output(fixture.windowA) == 0)

        fixture.defaults.set(true, forKey: SidebarCatalogSection().showOutputTokens.userDefaultsKey)
        fixture.coordinator.settingsDidChange()
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 100)

        fixture.defaults.set(false, forKey: SidebarCatalogSection().showOutputTokens.userDefaultsKey)
        fixture.coordinator.settingsDidChange()
        let scheduled = fixture.coordinator.scheduledFlushCount
        fixture.send(.postToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.coordinator.scheduledFlushCount == scheduled)
    }

    @Test func turningTheSettingOnShowsWhatRowUsageAlreadyRead() async throws {
        let fixture = try Fixture(rows: true, tokens: false)
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()

        fixture.defaults.set(true, forKey: SidebarCatalogSection().showOutputTokens.userDefaultsKey)
        fixture.coordinator.settingsDidChange()
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 100)
    }

    @Test func hidingTheRowsClearsThemAndKeepsCounting() async throws {
        let fixture = try Fixture(rows: true)
        try fixture.write("a", output: 100, to: "A")
        fixture.send(.preToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(!fixture.metadata.agentUsageByStatusKey.isEmpty)

        fixture.defaults.set(true, forKey: SidebarCatalogSection().hideAllDetails.userDefaultsKey)
        fixture.coordinator.settingsDidChange()
        #expect(fixture.metadata.agentUsageByStatusKey.isEmpty)
        try fixture.write("b", output: 5, to: "A")
        fixture.send(.postToolUse, session: "A")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.output(fixture.windowA) == 105)
        #expect(fixture.metadata.agentUsageByStatusKey.isEmpty)
    }

    @Test func hiddenRowsDoNotReadCodexForTheTotal() async throws {
        let fixture = try Fixture()
        fixture.send(.preToolUse, session: "C", source: "codex")
        await fixture.coordinator.waitUntilIdle()
        #expect(fixture.coordinator.scheduledFlushCount == 0)
    }

    @Test func theLineShowsByDefaultOnceTokensArriveOutsideMinimalMode() {
        let setting = SidebarCatalogSection().showOutputTokens.defaultValue
        #expect(SidebarOutputTokenLine.isVisible(setting: setting, presentationMode: .standard, output: 1))
        #expect(!SidebarOutputTokenLine.isVisible(setting: setting, presentationMode: .standard, output: 0))
        #expect(!SidebarOutputTokenLine.isVisible(setting: setting, presentationMode: .minimal, output: 1))
        #expect(!SidebarOutputTokenLine.isVisible(setting: false, presentationMode: .standard, output: 1))
    }

    // MARK: Store

    @Test func theRateFallsToZeroOnItsOwnAndThenNothingIsScheduled() async throws {
        let wall = WallClock()
        let clock = SidebarTestManualClock()
        let store = SidebarOutputTokenStore(now: { wall.now }, clock: clock)
        let window = UUID()
        store.setOpenWindows([window])
        #expect(!store.isRefreshScheduled)

        store.record(
            [AgentUsageMessage(id: "m", timestamp: wall.now, counts: AgentUsageTokenCounts(output: 5000))],
            windowID: window
        )
        let totals = try #require(store.totalsByWindowID[window])
        #expect(totals.outputPerMinute == 1000)
        #expect(store.isRefreshScheduled)

        await clock.waitUntilSleeping(for: .seconds(AgentTokenLedger.rateInterval))
        wall.now += AgentTokenLedger.rateInterval
        clock.advance(by: .seconds(AgentTokenLedger.rateInterval))
        await yield { !store.isRefreshScheduled }
        #expect(totals.outputPerMinute == 0)
        #expect(totals.counts.output == 5000)
        #expect(!store.isRefreshScheduled)
    }

    @Test(.exclusiveAppContext)
    func appWindowsAreCountedFromOpeningToClosing() {
        let appDelegate = AppDelegate()
        let manager = TabManager()
        let windowId = appDelegate.registerMainWindowContextForTesting(tabManager: manager)
        #expect(appDelegate.sidebarOutputTokenStore.totalsByWindowID.keys.contains(windowId))

        // The test helper leaves the window recoverable, so it still counts.
        appDelegate.unregisterMainWindowContextForTesting(windowId: windowId)
        #expect(appDelegate.sidebarOutputTokenStore.totalsByWindowID.keys.contains(windowId))
        appDelegate.forgetRecoverableMainWindowRoute(windowId: windowId)
        appDelegate.notifyMainWindowContextsDidChange()
        #expect(appDelegate.sidebarOutputTokenStore.totalsByWindowID.isEmpty)
    }

    @Test(.exclusiveAppContext)
    func anAgentBelongsToTheWindowShowingItsPane() throws {
        let appDelegate = AppDelegate()
        let (managerA, managerB) = (TabManager(), TabManager())
        let workspaceA = managerA.addWorkspace(select: true)
        let workspaceB = managerB.addWorkspace(select: true)
        let windowA = appDelegate.registerMainWindowContextForTesting(tabManager: managerA)
        let windowB = appDelegate.registerMainWindowContextForTesting(tabManager: managerB)
        defer {
            for windowId in [windowA, windowB] {
                appDelegate.unregisterMainWindowContextForTesting(windowId: windowId)
                appDelegate.forgetRecoverableMainWindowRoute(windowId: windowId)
            }
        }
        let paneB = try #require(workspaceB.focusedPanelId)

        #expect(appDelegate.windowId(showingAgentIn: workspaceA.id, surfaceId: nil) == windowA)
        #expect(appDelegate.windowId(showingAgentIn: workspaceA.id, surfaceId: paneB) == windowB, "the event names the workspace the pane left")
        #expect(appDelegate.windowId(showingAgentIn: windowB, surfaceId: nil) == windowB, "an agent in the window's Dock")
        #expect(appDelegate.windowId(showingAgentIn: workspaceA.id, surfaceId: UUID()) == nil, "the pane has closed")
    }

    // MARK: Text

    @Test func theLineShowsTheTotalAndHidesAZeroRate() {
        let formatter = SidebarOutputTokenFormatter(locale: Locale(identifier: "en_US"))
        #expect(formatter.summary(output: 1_234_567, perMinute: 14_200) == "1.2M output · 14K/min")
        #expect(formatter.summary(output: 950, perMinute: 0) == "950 output")
    }

    @Test func theTooltipListsEveryTokenClass() {
        let formatter = SidebarOutputTokenFormatter(locale: Locale(identifier: "en_US"))
        let counts = AgentUsageTokenCounts(uncachedInput: 1200, cacheWrite5m: 30, cacheWrite1h: 4, cacheRead: 5_000_000, output: 678)
        #expect(formatter.helpText(for: counts) == """
        Claude tokens since this window opened
        Input: 1,200
        Cache write: 34
        Cache read: 5,000,000
        Output: 678
        """)
    }
}
