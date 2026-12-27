import CMUXAgentLaunch
import CmuxAgentChat
import CmuxSettings
import CmuxSidebar
import Foundation

/// Keeps the sidebar agent usage (`sidebar.showAgentUsage`, on by default in
/// dmux) current.
///
/// Every accepted Claude Code / Codex hook event updates a lightweight
/// per-session record (workspace, transcript path, last activity); no I/O.
/// While row usage or output tokens are on, the event also schedules a coalesced sample of
/// that session's transcript through the ``AgentUsageSampler`` actor, which
/// reads only new bytes off the main actor.
///
/// **Which session a row shows.** A workspace has one status entry per agent
/// (`claude_code`, `codex`), written by whichever session reported last. The
/// usage appended to it is therefore the usage of the most recently active
/// session of that agent in the workspace, so the numbers always describe
/// the session the status text describes. Other sessions keep their own
/// records: a `SessionStart`/`SessionEnd` in one pane never erases another
/// pane's usage, and the row switches back when that pane reports again.
///
/// **Setting changes** are observed directly: turning the setting (or its
/// prerequisites, "Hide All Details" off and metadata shown) on samples every
/// known session immediately; turning it off clears shown usage. When output
/// tokens are off too, that also cancels pending samples and drops the
/// sampler's cursors. There is no polling.
///
/// **Output tokens** (Fork: DMX-17). `sidebar.showOutputTokens` is a second
/// reason to sample Claude sessions, with or without the rows. Every read's
/// messages go to the ``SidebarOutputTokenStore``, even when the row's own
/// update is discarded, because the sampler reads each line only once.
@MainActor
final class SidebarAgentUsageCoordinator {
    typealias MetadataLookup = @MainActor (UUID) -> WorkspaceSidebarMetadataModel?
    /// Fork: DMX-17. Takes a workspace id and, when known, the agent's pane id.
    typealias WindowLookup = @MainActor (UUID, UUID?) -> UUID?

    private struct SessionRecord {
        let source: AgentUsageSource
        var workspaceID: UUID
        /// Fork: DMX-17. The last pane an event named. Some hooks send only
        /// the workspace, which can be the one a moved pane started in.
        var paneID: UUID?
        /// Fork: DMX-17. The window the workspace was last found in; kept
        /// after the workspace closes.
        var windowID: UUID?
        /// Fork: DMX-17. The window before that, when the workspace moved.
        var previousWindowID: UUID?
        var transcriptPath: String?
        var lastEventAt: Date
        /// Bumped on `SessionStart`, so a sample started for the previous
        /// run of a resumed session id is discarded.
        var epoch: UInt64
        var snapshot: AgentUsageSnapshot?
    }

    private struct RowKey: Hashable {
        let workspaceID: UUID
        let source: AgentUsageSource
    }

    /// Records kept for idle sessions; the least recently active is dropped.
    static let maxTrackedSessions = 64
    /// Fork: DMX-17. Most reads of a transcript when its session ends.
    private static let maxLastReads = 8

    /// The sidebar settings keys ``isEnabled`` reads, built once.
    private static let sidebarSection = SidebarCatalogSection()

    /// How many samples have been scheduled since launch. The observable
    /// consequence of usage being off is that nothing is read, and a test that
    /// only checks the shown usage cannot tell "never scheduled" apart from
    /// "read the transcript and then discarded the result". This counter lets a
    /// test assert the first one, which is the property the feature rests on.
    private(set) var scheduledFlushCount = 0

    private let sampler: AgentUsageSampler
    private let defaults: UserDefaults
    private let coalesceInterval: Duration
    private let clock: any Clock<Duration>
    private let metadataLookup: MetadataLookup
    private let tokenStore: SidebarOutputTokenStore? // Fork: DMX-17
    private let windowLookup: WindowLookup // Fork: DMX-17
    private var sessions: [String: SessionRecord] = [:]
    private var flushTasks: [String: Task<Void, Never>] = [:]
    private var dirtyWhileReading: Set<String> = []
    private var readingSessionIDs: Set<String> = []
    private var rowsShowingUsage: Set<RowKey> = []
    /// Session whose snapshot currently owns each visible row.
    private var rowOwners: [RowKey: String] = [:]
    private var epochCounter: UInt64 = 0
    private var lastKnownEnabled: Bool
    private var lastKnownCountsTokens: Bool // Fork: DMX-17
    private var observationTasks: [Task<Void, Never>] = []
    /// The last sampler reset (disable) or forget (session end), chained in
    /// issue order; flushes wait for it so a quick off→on or a resumed
    /// session cannot have its fresh read discarded by a late reset/forget.
    private var resetTask: Task<Void, Never>?

    /// Creates a coordinator.
    ///
    /// - Parameters:
    ///   - sampler: Off-main transcript sampler.
    ///   - defaults: Settings store for `sidebar.showAgentUsage`,
    ///     `sidebar.showCustomMetadata` and `sidebar.hideAllDetails`.
    ///   - coalesceInterval: Delay that folds a burst of hook events (tool
    ///     storms) into one transcript read per session.
    ///   - clock: Clock driving the coalescing delay (tests inject their own).
    ///   - tokenStore: Receives the messages of every read, or `nil` to
    ///     show row usage only.
    ///   - windowLookup: Resolves an agent's workspace and pane to a window.
    ///   - metadataLookup: Resolves a workspace id to its sidebar metadata.
    init(
        sampler: AgentUsageSampler = AgentUsageSampler(),
        defaults: UserDefaults = .standard,
        coalesceInterval: Duration = .milliseconds(750),
        clock: any Clock<Duration> = ContinuousClock(),
        tokenStore: SidebarOutputTokenStore? = nil,
        windowLookup: @escaping WindowLookup = { _, _ in nil },
        metadataLookup: @escaping MetadataLookup
    ) {
        self.sampler = sampler
        self.defaults = defaults
        self.coalesceInterval = coalesceInterval
        self.clock = clock
        self.metadataLookup = metadataLookup
        self.tokenStore = tokenStore
        self.windowLookup = windowLookup
        lastKnownEnabled = Self.isEnabled(defaults: defaults)
        lastKnownCountsTokens = tokenStore != nil && Self.countsTokens(defaults: defaults)
    }

    /// Starts consuming accepted agent hook events and settings changes for
    /// the app's lifetime. The observation tasks hold the coordinator, so
    /// the composition root can start it without storing it. Idempotent.
    func start() {
        guard observationTasks.isEmpty else { return }
        observationTasks.append(Task { @MainActor in
            for await notification in NotificationCenter.default.notifications(named: .workstreamEventReceived) {
                guard !Task.isCancelled else { return }
                guard let event = notification.object as? WorkstreamEvent else { continue }
                self.noteHookEvent(event)
            }
        })
        observationTasks.append(Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                guard !Task.isCancelled else { return }
                self.settingsDidChange()
            }
        })
    }

    /// Whether row usage is displayed, and therefore sampled.
    var isEnabled: Bool {
        Self.isEnabled(defaults: defaults)
    }

    /// Reads only the three settings that gate usage (this runs on every
    /// `UserDefaults` change notification). Usage renders inside the
    /// metadata rows, so hidden rows mean no reads.
    private static func isEnabled(defaults: UserDefaults) -> Bool {
        let settings = UserDefaultsSettingsClient(defaults: defaults)
        // Declaring a catalog section builds every key in it, and this runs on
        // every `UserDefaults` write anywhere in the app, so it is built once.
        let sidebar = sidebarSection
        return settings.value(for: sidebar.showAgentUsage)
            && settings.value(for: sidebar.showCustomMetadata)
            && !settings.value(for: sidebar.hideAllDetails)
    }

    // Fork: DMX-17.
    private var countsTokens: Bool {
        tokenStore != nil && Self.countsTokens(defaults: defaults)
    }

    private static func countsTokens(defaults: UserDefaults) -> Bool {
        UserDefaultsSettingsClient(defaults: defaults).value(for: sidebarSection.showOutputTokens)
    }

    private func shouldSample(_ source: AgentUsageSource) -> Bool {
        isEnabled || (source == .claude && countsTokens)
    }

    /// Reacts to a settings change: samples every known session when usage
    /// or the token total becomes visible, clears the rows when usage stops
    /// being visible, and stops reading when neither is.
    func settingsDidChange() {
        let enabled = isEnabled
        let countsTokens = countsTokens
        guard enabled != lastKnownEnabled || countsTokens != lastKnownCountsTokens else { return }
        lastKnownEnabled = enabled
        lastKnownCountsTokens = countsTokens
        if !enabled { clearRows() }
        if !enabled, !countsTokens {
            stopSampling()
            return
        }
        for (sessionID, record) in sessions where shouldSample(record.source) {
            scheduleFlush(sessionID: sessionID)
        }
    }

    /// Records one accepted hook event and, while enabled, schedules a
    /// coalesced sample of its session transcript.
    ///
    /// - Parameter event: The hook event as accepted by the feed pipeline.
    func noteHookEvent(_ event: WorkstreamEvent) {
        guard let source = AgentUsageSource(hookSource: event.source),
              let workspaceID = event.workspaceId
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .flatMap(UUID.init(uuidString:)) else { return }
        let sessionID = event.sessionId
        if event.hookEventName == .sessionEnd {
            endSession(sessionID)
            return
        }
        var record = sessions[sessionID] ?? SessionRecord(
            source: source,
            workspaceID: workspaceID,
            windowID: nil,
            transcriptPath: nil,
            lastEventAt: event.receivedAt,
            epoch: 0,
            snapshot: nil
        )
        let isNewSession = sessions[sessionID] == nil
        let newTranscriptPath = event.transcriptPath.flatMap { $0.isEmpty ? nil : $0 }
        let transcriptChanged = newTranscriptPath != nil && newTranscriptPath != record.transcriptPath
        if event.hookEventName == .sessionStart {
            cancelPending(sessionID: sessionID)
        }
        if event.hookEventName == .sessionStart || isNewSession || transcriptChanged {
            // Discard any in-flight read. Usage is cumulative per transcript,
            // so a SessionStart for the same transcript (resume, compaction)
            // keeps what is shown; only a different transcript clears it.
            epochCounter &+= 1
            record.epoch = epochCounter
            if isNewSession || transcriptChanged { record.snapshot = nil }
        }
        let previousWorkspaceID = record.workspaceID
        record.workspaceID = workspaceID
        // Fork: DMX-17.
        record.paneID = event.surfaceId.flatMap(UUID.init(uuidString:)) ?? record.paneID
        if let windowID = windowLookup(workspaceID, record.paneID), windowID != record.windowID {
            record.previousWindowID = record.windowID
            record.windowID = windowID
        }
        record.lastEventAt = max(record.lastEventAt, event.receivedAt)
        if let newTranscriptPath {
            record.transcriptPath = newTranscriptPath
        }
        sessions[sessionID] = record
        evictIfNeeded()
        publish(RowKey(workspaceID: workspaceID, source: source))
        if previousWorkspaceID != workspaceID {
            publish(RowKey(workspaceID: previousWorkspaceID, source: source))
        }
        if shouldSample(source), record.transcriptPath != nil {
            scheduleFlush(sessionID: sessionID)
        }
    }

    private func endSession(_ sessionID: String) {
        cancelPending(sessionID: sessionID)
        guard let record = sessions.removeValue(forKey: sessionID) else { return }
        if let path = record.transcriptPath {
            // Also discards a sample of this transcript that is still running.
            // Chained so a resumed session's first flush waits for it.
            let previous = resetTask
            // Fork: DMX-17. The canceled read would have been the only one to
            // see the session's last message, so read once more first.
            let countsLastMessage = tokenStore != nil && record.source == .claude && shouldSample(.claude)
            resetTask = Task { [sampler] in
                await previous?.value
                // One read is bounded, so a very large rest takes several.
                for _ in 0..<(countsLastMessage ? Self.maxLastReads : 0) {
                    let last = await sampler.sampleUsage(transcriptPath: path, source: record.source)
                    guard !last.messages.isEmpty else { break }
                    self.recordTokens(last, for: record)
                }
                await sampler.forget(transcriptPath: path)
            }
        }
        let row = RowKey(workspaceID: record.workspaceID, source: record.source)
        if rowOwners[row] == sessionID {
            rowOwners.removeValue(forKey: row)
            publish(row)
        }
    }

    // Fork: DMX-17.
    private func recordTokens(_ sample: AgentUsageSample, for record: SessionRecord) {
        guard !sample.messages.isEmpty, record.source == .claude,
              let windowID = record.windowID ?? windowLookup(record.workspaceID, nil) else { return }
        tokenStore?.record(sample.messages, windowID: windowID, previousWindowID: record.previousWindowID)
    }

    private func cancelPending(sessionID: String) {
        flushTasks.removeValue(forKey: sessionID)?.cancel()
        dirtyWhileReading.remove(sessionID)
        readingSessionIDs.remove(sessionID)
    }

    private func scheduleFlush(sessionID: String) {
        scheduledFlushCount += 1
        guard flushTasks[sessionID] == nil else {
            if readingSessionIDs.contains(sessionID) { dirtyWhileReading.insert(sessionID) }
            return
        }
        flushTasks[sessionID] = Task { @MainActor [weak self, clock, coalesceInterval] in
            do {
                // Bounded, cancellable coalescing delay (not a poll).
                try await clock.sleep(for: coalesceInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.flush(sessionID: sessionID)
        }
    }

    private func flush(sessionID: String) async {
        defer {
            // A cancelled flush was already removed by whoever cancelled it.
            if !Task.isCancelled {
                flushTasks[sessionID] = nil
                readingSessionIDs.remove(sessionID)
                // Events that arrived while reading get their own pass.
                if dirtyWhileReading.remove(sessionID) != nil { scheduleFlush(sessionID: sessionID) }
            }
        }
        guard let record = sessions[sessionID], shouldSample(record.source),
              let path = record.transcriptPath else { return }
        readingSessionIDs.insert(sessionID)
        await resetTask?.value
        let sample = await sampler.sampleUsage(transcriptPath: path, source: record.source)
        recordTokens(sample, for: record) // Fork: DMX-17, before any reason to discard the row's update.
        // The setting may have flipped, or the session ended or restarted,
        // while sampling; `nil` means "nothing new" and keeps what is shown.
        guard !Task.isCancelled, isEnabled, let snapshot = sample.snapshot,
              var current = sessions[sessionID],
              current.epoch == record.epoch,
              current.transcriptPath == path else { return }
        current.snapshot = snapshot
        sessions[sessionID] = current
        publish(RowKey(workspaceID: current.workspaceID, source: current.source))
    }

    /// Shows the usage of the most recently active session of `row.source`
    /// in `row.workspaceID` (see the type documentation).
    private func publish(_ row: RowKey) {
        // Two panes of the same workspace can share a `lastEventAt`: hook
        // events arrive in batches and `receivedAt` is not fine grained. The
        // session id breaks the tie, so the row does not flip between two
        // panes' numbers across refreshes that the user did not cause.
        let ownerPair = sessions
            .filter { $0.value.workspaceID == row.workspaceID && $0.value.source == row.source }
            .max { ($0.value.lastEventAt, $0.key) < ($1.value.lastEventAt, $1.key) }
        let owner = ownerPair?.value
        let usage = isEnabled ? owner?.snapshot.map(Self.sidebarUsage) : nil
        if usage == nil, !rowsShowingUsage.contains(row) { return }
        metadataLookup(row.workspaceID)?.updateAgentUsage(usage, forStatusKey: row.source.sidebarStatusKey)
        if usage == nil {
            rowsShowingUsage.remove(row)
            rowOwners.removeValue(forKey: row)
        } else {
            rowsShowingUsage.insert(row)
            rowOwners[row] = ownerPair?.key
        }
    }

    private func evictIfNeeded() {
        while sessions.count > Self.maxTrackedSessions,
              let oldest = sessions.min(by: { $0.value.lastEventAt < $1.value.lastEventAt })?.key {
            endSession(oldest)
        }
    }

    private func clearRows() {
        for sessionID in Array(sessions.keys) {
            sessions[sessionID]?.snapshot = nil
        }
        for row in rowsShowingUsage {
            metadataLookup(row.workspaceID)?.updateAgentUsage(nil, forStatusKey: row.source.sidebarStatusKey)
        }
        rowsShowingUsage.removeAll()
        rowOwners.removeAll()
    }

    private func stopSampling() {
        for task in flushTasks.values { task.cancel() }
        flushTasks.removeAll()
        dirtyWhileReading.removeAll()
        readingSessionIDs.removeAll()
        let previousReset = resetTask
        resetTask = Task { [sampler] in
            await previousReset?.value
            await sampler.reset()
        }
    }

    /// Fork: DMX-17. Whether a session's transcript is being read (tests).
    func isReading(sessionID: String) -> Bool { readingSessionIDs.contains(sessionID) }

    /// Waits until no sample is scheduled or running (tests use this to
    /// observe the result of a coalesced sample deterministically).
    func waitUntilIdle() async {
        while let task = flushTasks.values.first {
            await task.value
        }
        await resetTask?.value // Fork: DMX-17 the last read of an ended session.
    }

    static func sidebarUsage(_ snapshot: AgentUsageSnapshot) -> SidebarAgentUsage {
        SidebarAgentUsage(
            modelName: snapshot.modelDisplayName,
            contextFraction: snapshot.contextFraction,
            estimatedCostUSD: snapshot.estimatedCost?.usd,
            costIsLowerBound: snapshot.estimatedCost?.isLowerBound ?? false,
            // Fork: DMX-4 context tokens for the sidebar text.
            contextTokens: snapshot.contextTokens,
            contextWindow: snapshot.contextWindow
        )
    }
}
