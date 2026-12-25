import AppKit
import CMUXAgentLaunch
import CmuxControlSocket
import CmuxCore
import CmuxFoundation
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What windows left for Recently Closed, in order. `nil` means no entry.
@MainActor
private final class RecordedHistory {
    var windows: [SessionWindowSnapshot?] = []
}

/// Closing a window that has saved groups, and quitting.
@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupWindowCloseTests {
    enum CloseRoute: CaseIterable, Sendable { case redButton, closeWindow }

    enum SocketRefusal: CaseIterable, Sendable { case busyWithoutSavedGroup, busy, unsavable, busyAndUnsavable }

    enum BusyPart: CaseIterable, Sendable { case tab, looseTab, windowDock }

    enum Holder: CaseIterable, Sendable { case closeAndSave, otherAction }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-window-close-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let launchGuard = AgentResumeLaunchGuard()
    private let controller: SavedWorkspaceGroupController
    private let history = RecordedHistory()
    private var processes: [Process] = []

    private var saver: SavedWorkspaceGroupSaver { controller.saver }

    init() {
        store = SavedWorkspaceGroupStore(directory: folder.appendingPathComponent("groups", isDirectory: true))
        controller = SavedWorkspaceGroupController(store: store, host: host, resumeLaunchGuard: launchGuard)
    }

    deinit {
        for process in processes where process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What goes where

    @Test func closingSavesTheGroupsAndTrimsHistory() async throws {
        let manager = makeWindow()
        let loose = manager.tabs[0]
        loose.setCustomTitle("Loose")
        let first = try await addSavedGroup(["A", "B"], to: manager)
        let second = try await addSavedGroup(["C"], to: manager)
        try setScrollback("a\r\n", of: "A", in: manager)
        try setScrollback("c\r\n", of: "C", in: manager)
        manager.selectWorkspace(try workspace("C", in: manager))

        close(manager)
        #expect(history.windows.isEmpty, "The entry comes after the writes")
        await finish()

        for (id, names, text) in [(first, ["A", "B"], "a\r\n"), (second, ["C"], "c\r\n")] {
            let copy = try await store.load(id: id)
            #expect(copy.snapshot.tabManager.workspaces.map(\.customTitle) == names)
            #expect(copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == text)
            #expect(copy.closedItsWindow)
            #expect(copy.snapshot.frame?.width == StubSavedWorkspaceGroupHost.frame.width)
            #expect(copy.savedAt.timeIntervalSinceNow > -60)
        }
        let entry = try #require(try onlyEntry())
        #expect(entry.tabManager.workspaces.map(\.workspaceId) == [loose.id])
        #expect(entry.tabManager.workspaceGroups == nil)
        #expect(entry.tabManager.selectedWorkspaceIndex == nil)
        #expect(entry.frame?.width == StubSavedWorkspaceGroupHost.frame.width)
    }

    /// The session is saved right after the close, and the groups are gone then.
    @Test func closedWindowIsWrittenOnlyOnce() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let writes = countWrites()
        let start = Date()

        close(manager)
        saver.noteOpenGroups()
        await finish()

        #expect(writes.ids == [id])
        #expect(try await store.load(id: id).savedAt >= start.addingTimeInterval(-1))
    }

    @Test func groupGetsItsClosingDateIfTheClosesWriteFails() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try workspace("A", in: manager).setCustomTitle("Renamed")
        let writes = countWrites()
        // The first shell was that of the saved copy.
        host.failingSave = 2

        close(manager)
        saver.noteOpenGroups()
        await finish()

        #expect(writes.ids == [id])
        #expect(try await names(id) == ["A"])
        #expect(try await store.load(id: id).savedAt.timeIntervalSinceNow > -60)
        #expect(try #require(try onlyEntry()).tabManager.workspaces.count == 2)
    }

    /// The write of the close belongs to that close only.
    @Test(arguments: [false, true])
    func groupThatOpensAgainGetsItsNextClosingDate(isNotedMeanwhile: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let other = makeWindow()
        // This version ignores the copy, so the group does not end with the first window.
        other.workspaceGroups = manager.workspaceGroups
        other.workspaceGroups[0].ignoresSavedCopy = true
        close(manager)
        if isNotedMeanwhile { saver.noteOpenGroups() }
        await finish()
        other.workspaceGroups[0].ignoresSavedCopy = false
        saver.noteOpenGroups()
        try await changeCopy(id) { $0.savedAt = Date(timeIntervalSince1970: 0) }

        other.workspaceGroups = []
        saver.noteOpenGroups()
        await finish()

        #expect(try await store.load(id: id).savedAt.timeIntervalSinceNow > -60)
    }

    @Test func entryKeepsTheSelectedWorkspaceAndOtherGroups() async throws {
        let manager = makeWindow()
        _ = try await addSavedGroup(["A"], to: manager)
        let others = try addWorkspaces(["C", "D"], to: manager)
        let other = try #require(manager.createWorkspaceGroup(name: "Other", childWorkspaceIds: others.map(\.id)))
        manager.selectWorkspace(others[1])

        close(manager)
        await finish()

        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.filter { $0.groupId == other }.map(\.customTitle) == ["C", "D"])
        #expect(entry.workspaceGroups?.map(\.id) == [other])
        let selected = try #require(entry.selectedWorkspaceIndex)
        #expect(entry.workspaces[selected].customTitle == "D")
    }

    @Test func nothingLeftMeansNoEntry() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])

        close(manager)
        await finish()

        #expect(try onlyEntry() == nil)
        #expect(try await names(id) == ["A"])
    }

    @Test func windowWithoutASavedGroupIsRecordedAtOnce() async throws {
        let manager = makeWindow()
        let members = try addWorkspaces(["A"], to: manager)
        let id = try #require(manager.createWorkspaceGroup(name: "Unsaved", childWorkspaceIds: members.map(\.id)))

        close(manager)

        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.count == 2)
        #expect(entry.workspaceGroups?.map(\.id) == [id])
        await finish()
        #expect(try await store.list().isEmpty)
    }

    @Test func groupIgnoringItsCopyGoesToHistory() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == id })
        manager.workspaceGroups[index].ignoresSavedCopy = true
        try workspace("A", in: manager).setCustomTitle("Renamed")
        let before = bytes(id)

        close(manager)
        saver.noteOpenGroups()
        await finish()

        #expect(bytes(id) == before)
        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.filter { $0.groupId == id }.map(\.customTitle) == ["Renamed", "B"])
        #expect(entry.workspaceGroups?.map(\.id) == [id])
    }

    @Test func sshWorkspaceGoesToHistoryOutsideItsGroup() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A", "SSH"])
        let remote = try workspace("SSH", in: manager)
        makeRemote(remote)

        close(manager)
        await finish()

        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.map(\.workspaceId) == [remote.id])
        #expect(entry.workspaces[0].groupId == nil)
        #expect(entry.workspaceGroups == nil)
        // It keeps its earlier contents in the copy, too.
        #expect(try await names(id) == ["A", "SSH"])
        #expect(try await store.load(id: id).snapshot.tabManager.workspaces.allSatisfy { $0.remote == nil })
    }

    @Test func dockTabsStayInHistory() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        let dock = try dockSnapshot()

        close(manager, dock: dock)
        await finish()

        let entry = try #require(try onlyEntry())
        #expect(entry.tabManager.workspaces.isEmpty)
        #expect(entry.dock?.panels.map(\.id) == dock.panels.map(\.id))
        #expect(try await store.load(id: id).snapshot.dock == nil)
        let items = ClosedItemHistoryStore(loadPersisted: false)
        items.push(.window(ClosedWindowHistoryEntry(snapshot: entry)))
        #expect(items.menuSnapshot().items.map(\.detail) == ["Dock tabs"])
    }

    @Test func workspaceClosedRightBeforeTheWindowLeavesTheCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        saver.noteOpenGroups()

        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)
        close(manager)
        await finish()

        #expect(try await names(id) == ["A"])
    }

    @Test func lastWorkspaceOfAPinnedGroupStaysInTheCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        manager.setWorkspaceGroupPinned(groupId: id, isPinned: true)
        saver.noteOpenGroups()

        manager.closeWorkspace(try workspace("A", in: manager), recordHistory: false)
        #expect(manager.workspaceGroups.map(\.id) == [id])
        close(manager)
        await finish()

        #expect(try await names(id) == ["A"])
        #expect(try #require(try onlyEntry()).tabManager.workspaceGroups == nil)
    }

    /// It has a new identity, so the copy keeps the saved one and history gets the blank one.
    @Test func workspaceThatCameBackBlankGoesToHistory() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A", "B"])
        let blank = try workspace("B", in: manager)
        blank.cameBackWithoutTabs = true

        close(manager)
        await finish()

        #expect(try await names(id) == ["A", "B"])
        #expect(try #require(try onlyEntry()).tabManager.workspaces.map(\.workspaceId) == [blank.id])
    }

    // MARK: Failures

    /// The group that was written is in both places.
    @Test(arguments: [0, 1])
    func failedWriteKeepsTheWholeWindow(failing: Int) async throws {
        let manager = makeWindow()
        let ids = [
            try await addSavedGroup(["A"], to: manager), try await addSavedGroup(["B"], to: manager),
        ]
        let damaged = Data("{damaged".utf8)
        try damaged.write(to: file(ids[failing]))
        try workspace("A", in: manager).setCustomTitle("A2")
        try workspace("B", in: manager).setCustomTitle("B2")

        close(manager)
        await finish()

        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.count == 3)
        #expect(entry.workspaces.compactMap(\.groupId) == ids)
        #expect(entry.workspaceGroups?.map(\.id) == ids)
        #expect(bytes(ids[failing]) == damaged)
        #expect(try await names(ids[1 - failing]) == [failing == 0 ? "B2" : "A2"])
    }

    @Test func groupWhoseCopyIsGoneGoesToHistory() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        try await store.delete(id: id)

        close(manager)
        await finish()

        #expect(bytes(id) == nil)
        #expect(try #require(try onlyEntry()).tabManager.workspaces.map(\.customTitle) == ["A"])
    }

    @Test func failureInOneWindowDoesNotAffectTheNext() async throws {
        let (failing, failingId) = try await makeWindowWithOnlyASavedGroup(["A"])
        let (other, otherId) = try await makeWindowWithOnlyASavedGroup(["B"])
        try Data("{damaged".utf8).write(to: file(failingId))

        close(failing)
        close(other)
        await finish()

        #expect(history.windows.count == 2)
        #expect(history.windows.compactMap { $0?.tabManager.workspaces.map(\.customTitle) } == [["A"]])
        #expect(try await store.load(id: otherId).closedItsWindow)
    }

    @Test func closeDuringAnAutomaticSaveWins() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try await setSavedScrollback("old\r\n", id)
        try setScrollback("last\r\n", of: "A", in: manager)
        let member = try workspace("A", in: manager)
        member.setCustomTitle("Earlier")
        saver.sessionWasCaptured(
            AppSessionSnapshot(
                version: SessionSnapshotSchema.currentVersion, createdAt: 1,
                windows: [snapshot(of: manager, includeScrollback: false)]
            ),
            source: .automatic, hasFreshAgents: true
        )
        member.setCustomTitle("Last")

        close(manager)
        await finish()

        #expect(try await names(id) == ["Last"])
        #expect(try await scrollback(id) == ["last\r\n"])
    }

    /// The writes can take longer than the app has left.
    @Test(.timeLimit(.minutes(1)))
    func unfinishedWindowsAreRecordedWholeAndOnlyOnce() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let release = try await holdStore()

        close(manager)
        #expect(await !saver.queue.waitForAll(within: .milliseconds(50)))
        #expect(history.windows.isEmpty)
        saver.recordUnfinishedWindowCloses()

        let entry = try #require(try onlyEntry()).tabManager
        #expect(entry.workspaces.count == 2)
        #expect(entry.workspaceGroups?.map(\.id) == [id])
        release()
        await finish()
        saver.recordUnfinishedWindowCloses()
        #expect(history.windows.count == 1)
    }

    // MARK: Groups that are busy or in two windows

    /// A close that then fails puts the earlier copy back, so what is open must be in history.
    @Test(arguments: Holder.allCases)
    func groupHeldByAnotherAction(holder: Holder) async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        saver.groupsInProgress = [id]
        if holder == .closeAndSave { saver.groupsBeingClosed = [id] }
        try workspace("A", in: manager).setCustomTitle("Renamed")
        let before = bytes(id)

        close(manager)
        await finish()

        if holder == .closeAndSave {
            #expect(bytes(id) == before)
            let entry = try #require(try onlyEntry()).tabManager
            #expect(entry.workspaces.map(\.groupId) == [id])
            #expect(entry.workspaceGroups?.map(\.id) == [id])
        } else {
            #expect(try await names(id) == ["Renamed"])
            #expect(try onlyEntry() == nil)
        }
    }

    /// The real Close and Save, not only its mark.
    @Test func closingTheWindowDuringCloseAndSave() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        _ = makeWindow()
        try workspace("A", in: manager).setCustomTitle("Renamed")
        host.whileLoadingIndexes = { [self] in
            host.whileLoadingIndexes = {}
            close(manager)
        }

        await #expect(throws: SavedWorkspaceGroupError.self) {
            _ = try await controller.close(groupId: id, in: manager, approval: .force)
        }
        await finish()

        #expect(try await names(id) == ["A"])
        #expect(try #require(try onlyEntry()).tabManager.workspaces.compactMap(\.customTitle) == ["Renamed"])
        #expect(saver.groupsInProgress.isEmpty)
        #expect(saver.groupsBeingClosed.isEmpty)
    }

    /// The other window's next save would drop these workspaces from the copy.
    @Test func groupThatAlsoFollowsItsCopyInAnotherWindowGoesToHistory() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let other = makeWindow()
        other.restoreSessionSnapshot(
            manager.sessionSnapshot(includeScrollback: false),
            excludingStableIdentities: manager.liveStableIdentitySet(),
            excludingWorkspaceIds: manager.liveWorkspaceIdSet()
        )
        #expect(saver.isSaved(id, in: other))
        let before = bytes(id)

        close(manager)
        await finish()

        #expect(bytes(id) == before)
        #expect(try #require(try onlyEntry()).tabManager.workspaceGroups?.map(\.id) == [id])
    }

    // MARK: Agents and reopening

    @Test func agentMissedByTheCaptureIsKept() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        try await changeCopy(id) { copy in
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.agent = self.agent("missed")
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.wasAgentRunning = true
        }
        #expect(launchGuard.claimResumeLaunch(kind: "codex", sessionId: "missed"))

        close(manager)
        await finish()

        let terminal = try await store.load(id: id).snapshot.tabManager.workspaces[0].panels[0].terminal
        #expect(terminal?.agent?.sessionId == "missed")
        // It just resumed, or the capture would know it, so its claim still blocks a reopen.
        #expect(launchGuard.claimResumeLaunch(kind: "codex", sessionId: "missed"))
    }

    @Test(.timeLimit(.minutes(1)))
    func groupCanReopenAtOnce() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        let other = makeWindow()
        let member = try workspace("A", in: manager)
        // It exits a second after it gets a line, which is long after an open that does not wait for it.
        let input = Pipe()
        let process = try startProcess("/bin/sh", ["-c", "read -r line; exec /bin/sleep 1"], input: input)
        let identity = try #require(AgentPIDProcessIdentity(pid: process.processIdentifier))
        let index = try agentIndex("running", in: member, process: process)
        #expect(launchGuard.claimResumeLaunch(kind: "codex", sessionId: "running"))
        member.setCustomTitle("Renamed")
        let release = try await holdStore()

        close(manager, agentIndex: index)
        let opening = Task { try await controller.open(ids: [id], destination: .window(other), activate: true) }
        #expect(await !saver.queue.waitForAll(within: .milliseconds(100)))
        #expect(other.workspaceGroups.isEmpty)
        // Not before the group is saved.
        #expect(!launchGuard.claimResumeLaunch(kind: "codex", sessionId: "running"))
        release()
        await finish()
        try input.fileHandleForWriting.write(contentsOf: Data("exit\n".utf8))
        let result = try await opening.value

        #expect(AgentPIDProcessIdentity(pid: identity.pid) != identity, "It opened while the old process still ran")
        #expect(result.openedGroupIds == [id])
        #expect(other.tabs.contains { $0.groupId == id && $0.customTitle == "Renamed" })
        #expect(launchGuard.claimResumeLaunch(kind: "codex", sessionId: "running"))
    }

    @Test func failedWriteKeepsResumeClaims() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        let index = try agentIndex("running", in: try workspace("A", in: manager), process: try startProcess())
        #expect(launchGuard.claimResumeLaunch(kind: "codex", sessionId: "running"))
        try Data("{damaged".utf8).write(to: file(id))

        close(manager, agentIndex: index)
        await finish()

        #expect(!launchGuard.claimResumeLaunch(kind: "codex", sessionId: "running"))
    }

    /// The open looks for Claude's sessions after it has read the copy. That
    /// search is held until the window has closed.
    @Test(.timeLimit(.minutes(1)))
    func openThatOverlapsTheCloseGetsTheLastContents() async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"])
        let other = makeWindow()
        try await changeCopy(id) { copy in
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.claudeBackgroundViewer =
                ClaudeBackgroundSessionViewer(reference: "job", launchArguments: ["claude"], environment: nil)
        }
        try workspace("A", in: manager).setCustomTitle("Renamed")
        saver.noteOpenGroups()
        saver.groupsInProgress = [id]
        let gate = DispatchSemaphore(value: 0)
        let (searches, continuation) = AsyncStream.makeStream(of: Void.self)
        let operation = SavedWorkspaceGroupOpenOperation(
            groupIds: [id],
            destination: .window(other),
            activate: false,
            preparation: SavedWorkspaceGroupOpenPreparation(
                autoResumesAgents: true, now: Date(),
                backgroundSessions: ClaudeBackgroundSessionAttach(lookup: { _, _ in
                    continuation.yield()
                    // Once open, the gate stays open.
                    gate.wait()
                    gate.signal()
                    return nil
                })
            ),
            store: store, saver: saver, host: host,
            waitForEarlierWork: { [saver] in await saver.queue.wait(for: [id]) }
        )
        let opening = Task { try await operation.run() }
        var search = searches.makeAsyncIterator()
        try #require(await search.next() != nil)

        close(manager)
        await finish()
        #expect(try await names(id) == ["Renamed"])
        gate.signal()
        _ = try await opening.value
        saver.finishProgress(of: [id], closedAndSaved: false)

        #expect(other.tabs.filter { $0.groupId == id }.map(\.customTitle) == ["Renamed"])
        other.tabs.forEach { $0.teardownAllPanels() }
    }

    // MARK: The question

    @Test func reviewNamesTheWorkspacesThatCannotBeSaved() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "SSH", "Cloud"])
        let loose = try #require(try addWorkspaces(["Loose SSH"], to: manager).first)
        #expect(saver.windowCloseReview(of: manager, isLastWindow: false).warning == nil)
        #expect(saver.windowCloseReview(of: manager, isLastWindow: false).hasSavedGroups)
        let remote = [try workspace("SSH", in: manager), try workspace("Cloud", in: manager)]
        (remote + [loose]).forEach(makeRemote)

        let review = saver.windowCloseReview(of: manager, isLastWindow: false)

        #expect(review.unsavable.map(\.id) == remote.map(\.id))
        #expect(review.warning == """
            These workspaces can't be saved with their group. They go to Recently Closed:
            • SSH
            • Cloud
            """)

        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == id })
        manager.workspaceGroups[index].ignoresSavedCopy = true
        let ignoring = saver.windowCloseReview(of: manager, isLastWindow: false)
        #expect(!ignoring.hasSavedGroups)
        #expect(ignoring.warning == nil)
    }

    /// A capture leaves out a tmux sign-in, so it is in neither place.
    @Test(arguments: [["SSH"], ["Sign-in"], ["SSH", "Sign-in"]])
    func warningSaysWhereEachWorkspaceGoes(names: [String]) async throws {
        let (manager, id) = try await makeWindowWithOnlyASavedGroup(["A"] + names)
        if names.contains("SSH") { makeRemote(try workspace("SSH", in: manager)) }
        if names.contains("Sign-in") { try workspace("Sign-in", in: manager).isRemoteTmuxAuthLogin = true }

        let review = saver.windowCloseReview(of: manager, isLastWindow: false)
        close(manager)
        await finish()

        #expect(review.unsavable.map(\.title) == names.filter { $0 == "SSH" })
        #expect(review.unrecoverable.map(\.title) == names.filter { $0 == "Sign-in" })
        let sections = [
            "SSH": """
                These workspaces can't be saved with their group. They go to Recently Closed:
                • SSH
                """,
            "Sign-in": """
                These workspaces can't be saved and won't be in Recently Closed:
                • Sign-in
                """,
        ]
        #expect(review.warning == names.compactMap { sections[$0] }.joined(separator: "\n\n"))
        // The dialog tells the truth.
        let entry = try onlyEntry()
        let titles = entry?.tabManager.workspaces.compactMap(\.customTitle) ?? []
        #expect(titles == review.unsavable.map(\.title))
        #expect(try await store.load(id: id).snapshot.tabManager.workspaces.allSatisfy { $0.remote == nil })
    }

    @Test func lastWindowDoesNotMentionThem() async throws {
        let (manager, _) = try await makeSavedGroup(["A", "SSH", "Sign-in"])
        makeRemote(try workspace("SSH", in: manager))
        try workspace("Sign-in", in: manager).isRemoteTmuxAuthLogin = true

        let review = saver.windowCloseReview(of: manager, isLastWindow: true)

        #expect(review.hasSavedGroups)
        #expect(review.unsavable.isEmpty)
        #expect(review.unrecoverable.isEmpty)
        #expect(review.warning == nil)
    }

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: CloseRoute.allCases, BusyPart.allCases)
    func asksOnce(route: CloseRoute, busy: BusyPart) async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markIdle()
        switch busy {
        case .tab: setup.markBusy(setup.member)
        case .looseTab: setup.markBusy(setup.manager.tabs[0])
        case .windowDock: try setup.addBusyDockTab()
        }

        setup.accepts = false
        setup.close(route)
        #expect(setup.questions == 1)
        #expect(setup.isOpen)
        #expect(setup.offered == [[.window, .safety]])

        setup.accepts = true
        setup.close(route)
        #expect(setup.questions == 2)
        #expect(!setup.isOpen)
        await setup.finish()
    }

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func doesNotAskWithoutReason() async throws {
        let idle = try await AppWindows()
        defer { idle.tearDown() }
        idle.markIdle()
        idle.close(.redButton)
        #expect(idle.questions == 0)
        #expect(!idle.isOpen)
        await idle.finish()

        let unsaved = try await AppWindows(savesGroup: false)
        defer { unsaved.tearDown() }
        unsaved.markBusy(unsaved.member)
        unsaved.close(.redButton)
        #expect(unsaved.questions == 0)
        #expect(!unsaved.isOpen)
    }

    /// Also with the warnings turned off, and no checkbox turns this one off.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: CloseRoute.allCases)
    func alwaysAsksAboutUnsavableWorkspaces(route: CloseRoute) async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markIdle()
        makeRemote(setup.member)
        let key = AppCatalogSection().warnBeforeClosingWindow
        let defaults = setup.manager.closeTabWarningDefaults
        let wasStored = key.hasStoredValue(in: defaults)
        let original = key.value(in: defaults)
        key.set(false, in: defaults)
        defer { if wasStored { key.set(original, in: defaults) } else { key.removeValue(in: defaults) } }

        setup.accepts = false
        setup.close(route)
        setup.close(route)

        #expect(setup.questions == 2)
        #expect(setup.offered == [[], []])
        #expect(setup.isOpen)
    }

    /// Only a workspace of a saved group that cannot be saved changes the refusal from before.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: SocketRefusal.allCases)
    func socketRefusesWithoutForce(_ refusal: SocketRefusal) async throws {
        let setup = try await AppWindows(savesGroup: refusal != .busyWithoutSavedGroup)
        defer { setup.tearDown() }
        let loose = setup.manager.tabs[0]
        let signIn = try #require(
            setup.manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)
        )
        setup.manager.addWorkspaceToGroup(workspaceId: signIn.id, groupId: setup.groupId)
        // Not in the group, so it does not count.
        makeRemote(loose)
        setup.markIdle()
        var expected: Set<UUID> = []
        if refusal != .unsavable {
            setup.markBusy(loose)
            expected.insert(loose.id)
        }
        if refusal != .busy {
            // In a group that is not saved, these do not count either.
            signIn.isRemoteTmuxAuthLogin = true
            makeRemote(setup.member)
            if refusal != .busyWithoutSavedGroup { expected.formUnion([signIn.id, setup.member.id]) }
        }
        let message = refusal == .unsavable || refusal == .busyAndUnsavable
            ? "One or more workspaces or Dock surfaces have a running process or can't be saved with their group; retry with --force"
            : "One or more workspaces or Dock surfaces have a running process; retry with --force"

        let coordinator = ControlCommandCoordinator(context: TerminalController.shared)
        let params: [String: JSONValue] = ["window_id": .string(setup.windowId.uuidString)]
        let reply = coordinator.handle(ControlRequest(id: .int(1), method: "window.close", params: params))
        // The CLI sends this one.
        let lineReply = await TerminalController.shared.processCommandUsingSocketExecutionPolicyAsync(
            "close_window \(setup.windowId.uuidString)"
        )

        guard case .err(let code, let text, .object(let data)?) = reply else {
            Issue.record("expected a refusal, got \(String(describing: reply))")
            return
        }
        #expect(code == "confirmation_required")
        #expect(text == message)
        #expect(lineReply == "ERROR: \(message)")
        let ids = setup.manager.tabs.map(\.id).filter(expected.contains)
        #expect(ids.count == expected.count)
        #expect(data["workspace_ids"] == .array(ids.map { .string($0.uuidString) }))
        #expect(setup.isOpen)
        #expect(setup.questions == 0)

        #expect(TerminalController.shared.controlCloseWindow(id: setup.windowId, force: true) == .resolved)
        #expect(!setup.isOpen)
        await setup.finish()
    }

    /// Closing the last workspace asked already.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func confirmedCloseDoesNotAskAgain() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markBusy(setup.member)
        let window = try #require(setup.window)

        setup.app.performPreconfirmedMainWindowClose(window)

        #expect(setup.questions == 0)
        #expect(!setup.isOpen)
        await setup.finish()
    }

    /// The shell of the last tab ended. `exit` counts as a running command, but nothing is left to lose
    /// except in the window's Dock.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: [false, true])
    func endOfTheLastShellAsksOnlyForTheDock(dockIsBusy: Bool) async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.manager.closeWorkspace(setup.manager.tabs[0], recordHistory: false)
        while setup.manager.tabs.count > 1, let extra = setup.manager.tabs.first(where: { $0 !== setup.member }) {
            setup.manager.closeWorkspace(extra, recordHistory: false)
        }
        setup.markBusy(setup.member)
        if dockIsBusy { try setup.addBusyDockTab() }
        var cancellations = 0
        func endShell() {
            setup.app.closeMainWindowContainingTabId(
                setup.member.id, recordHistory: false, onCancelled: { cancellations += 1 }
            )
        }

        setup.accepts = false
        endShell()
        #expect(setup.questions == (dockIsBusy ? 1 : 0))
        #expect(cancellations == (dockIsBusy ? 1 : 0))
        #expect(setup.isOpen == dockIsBusy)

        if dockIsBusy {
            setup.accepts = true
            endShell()
            #expect(setup.questions == 2)
            #expect(cancellations == 1)
            #expect(!setup.isOpen)
        }
        await setup.finish()
    }

    // MARK: Closing without history

    @Test func silentCloseOnlySetsTheDate() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        saver.noteOpenGroups()
        let contents = try await store.load(id: id).snapshot.tabManager.savedGroupContents()
        try workspace("A", in: manager).setCustomTitle("Renamed")

        saver.windowWillCloseWithoutHistory(manager: manager)
        await finish()

        let copy = try await store.load(id: id)
        #expect(try copy.snapshot.tabManager.savedGroupContents() == contents)
        #expect(copy.savedAt.timeIntervalSinceNow > -60)
        #expect(!copy.closedItsWindow)
    }

    @Test(arguments: [true, false])
    func silentCloseLeavesOtherGroupsAlone(isInProgress: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        if isInProgress {
            saver.groupsInProgress = [id]
        } else {
            makeWindow().workspaceGroups = manager.workspaceGroups
        }
        let before = bytes(id)

        saver.windowWillCloseWithoutHistory(manager: manager)
        await finish()

        #expect(bytes(id) == before)
    }

    // MARK: Quitting

    @Test func quitSavesWithScrollback() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try await setSavedScrollback("old\r\n", id)
        try setScrollback("quit\r\n", of: "A", in: manager)
        let session = AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1,
            windows: [snapshot(of: manager, includeScrollback: true)]
        )

        saver.sessionWasCaptured(session, source: .quit, hasFreshAgents: true)
        await finish()

        #expect(try await scrollback(id) == ["quit\r\n"])
        #expect(try await store.load(id: id).closedItsWindow)
    }

    @Test(.timeLimit(.minutes(1)))
    func slowDiskDoesNotBlockTheQuit() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let before = bytes(id)
        try workspace("A", in: manager).setCustomTitle("Renamed")
        let release = try await holdStore()
        saver.sessionWasCaptured(
            AppSessionSnapshot(
                version: SessionSnapshotSchema.currentVersion, createdAt: 1,
                windows: [snapshot(of: manager, includeScrollback: true)]
            ),
            source: .quit, hasFreshAgents: true
        )

        #expect(await !saver.queue.waitForAll(within: .milliseconds(50)))
        #expect(bytes(id) == before)
        release()
        await finish()
    }

    /// Without a terminal, only this makes the quit wait and save.
    @Test func quitKnowsWhetherASavedGroupIsOpen() async throws {
        let unsaved = makeWindow()
        let members = try addWorkspaces(["A"], to: unsaved)
        _ = try #require(unsaved.createWorkspaceGroup(name: "Unsaved", childWorkspaceIds: members.map(\.id)))
        #expect(!saver.hasOpenSavedGroup)

        let (manager, id) = try await makeSavedGroup(["B"])
        #expect(saver.hasOpenSavedGroup)
        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == id })
        manager.workspaceGroups[index].ignoresSavedCopy = true
        #expect(!saver.hasOpenSavedGroup)
    }

    // MARK: A power-off that is stopped

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: [.redButton, .closeWindow, nil] as [CloseRoute?])
    func windowClosedAfterAnAnnouncementIsSavedAsUsual(route: CloseRoute?) async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        let app = setup.app
        setup.markBusy(setup.member)
        setup.member.setCustomTitle("Renamed")
        let loose = setup.manager.tabs[0].id
        _ = try #require(app.powerOffAnnouncement.begin(isAlreadyTerminating: false))
        defer { app.powerOffAnnouncement.end() }
        #expect(app.isTerminatingApp)

        if let route {
            setup.close(route)
            #expect(setup.questions == 1)
        } else {
            // The CLI and the socket.
            #expect(app.closeMainWindow(windowId: setup.windowId))
        }
        await setup.finish()

        #expect(!app.isTerminatingApp)
        #expect(!setup.isOpen)
        let listing = try #require(try await setup.controller.listings().first { $0.id == setup.groupId })
        #expect(listing.workspaces.map(\.name).contains("Renamed"))
        #expect(setup.takeHistoryEntry()?.workspaceIds == [loose])
    }

    /// A power-off can end shells, and nobody asked for that.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func endOfTheLastShellKeepsTheAnnouncement() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        for loose in setup.manager.tabs where loose.groupId == nil {
            setup.manager.closeWorkspace(loose, recordHistory: false)
        }
        _ = try #require(setup.app.powerOffAnnouncement.begin(isAlreadyTerminating: false))
        defer { setup.app.powerOffAnnouncement.end() }

        setup.app.closeMainWindowContainingTabId(setup.member.id, recordHistory: false, onCancelled: {})

        #expect(setup.app.isTerminatingApp)
        #expect(!setup.isOpen)
        #expect(setup.questions == 0)
    }

    @Test(.exclusiveAppContext)
    func autosavesGoOnWhenAnAnnouncementEnds() throws {
        let app = try #require(AppDelegate.shared)
        let autosaves = app.sessionAutosaveCoordinator
        // Another test can have left one that still runs.
        autosaves.stop()
        _ = try #require(app.powerOffAnnouncement.begin(isAlreadyTerminating: false))
        defer { app.powerOffAnnouncement.end() }
        let generation = autosaves.nextProcessDetectedSaveGeneration()
        autosaves.run(source: "test")
        #expect(autosaves.isCurrentProcessDetectedSaveGeneration(generation))

        app.powerOffAnnouncement.end()

        #expect(!app.isTerminatingApp)
        #expect(!autosaves.isCurrentProcessDetectedSaveGeneration(generation))
    }

    /// The real notification, sent only inside this process.
    @Test(.exclusiveAppContext, .besideManyOtherWindows, .timeLimit(.minutes(2)))
    func announcementSavesTheGroups() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.member.setCustomTitle("Renamed")
        let queue = setup.controller.saver.queue
        let writes = AsyncStream.makeStream(of: UUID.self)
        let didWrite = queue.didWrite
        queue.didWrite = {
            didWrite($0)
            writes.continuation.yield($0)
        }
        defer {
            queue.didWrite = didWrite
            setup.app.powerOffAnnouncement.end()
        }

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willPowerOffNotification, object: nil)
        for await written in writes.stream where written == setup.groupId { break }

        #expect(setup.app.isTerminatingApp)
        let listing = try #require(try await setup.controller.listings().first { $0.id == setup.groupId })
        #expect(listing.workspaces.map(\.name).contains("Renamed"))
        setup.app.powerOffAnnouncement.end()
        #expect(!setup.app.isTerminatingApp)
    }

    /// The user closes a window while the observer waits for the writes. The
    /// window's own write is not done then, and must decide what history gets.
    @Test(.exclusiveAppContext, .besideManyOtherWindows, .timeLimit(.minutes(2)))
    func windowClosedDuringTheAnnouncementsWritesIsNotRecordedTwice() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.member.setCustomTitle("Renamed")
        let loose = setup.manager.tabs[0].id
        let queue = setup.controller.saver.queue
        let closes = AsyncStream.makeStream(of: Void.self)
        let didWrite = queue.didWrite
        queue.didWrite = { id in
            didWrite(id)
            guard id == setup.groupId, setup.isOpen else { return }
            #expect(setup.app.closeMainWindow(windowId: setup.windowId))
            closes.continuation.finish()
        }
        defer {
            queue.didWrite = didWrite
            setup.app.powerOffAnnouncement.end()
        }

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willPowerOffNotification, object: nil)
        for await _ in closes.stream {}
        await setup.finish()

        #expect(!setup.app.isTerminatingApp)
        let listing = try #require(try await setup.controller.listings().first { $0.id == setup.groupId })
        #expect(listing.workspaces.map(\.name).contains("Renamed"))
        #expect(setup.takeHistoryEntry()?.workspaceIds == [loose])
    }

    /// The announcement's own wait then records nothing, so the quit must.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func quitConfirmedDuringTheAnnouncementsWaitRecordsTheWindow() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        let ids = Set(setup.manager.tabs.map(\.id))
        // Not the app's own, because a quit that saved can't be taken back.
        let announcement = PowerOffAnnouncement { _ in }
        let number = try #require(announcement.begin(isAlreadyTerminating: false))
        let release = try await holdStore(setup.controller.store)
        defer { release() }
        #expect(setup.app.closeMainWindow(windowId: setup.windowId))
        announcement.quitWillSave()

        await setup.app.finishSavedGroupsBeforeExit(within: .milliseconds(50)) { announcement.maySave(number) }
        #expect(setup.takeHistoryEntry() == nil)

        await setup.app.finishSavedGroupsBeforeExit(within: .milliseconds(50))
        #expect(setup.takeHistoryEntry().map { Set($0.workspaceIds) } == ids)

        release()
        await setup.finish()
        #expect(setup.takeHistoryEntry() == nil)
    }

    // MARK: The app

    /// The entry is worth keeping: it brings the group back with its name and look.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func entryWithOnlyAnEmptyGroupReopens() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markIdle()
        let only = try #require(setup.manager.tabs.first { $0.groupId == nil })
        let emptyId = try #require(setup.manager.createWorkspaceGroup(name: "Empty", childWorkspaceIds: [only.id]))
        setup.manager.setWorkspaceGroupPinned(groupId: emptyId, isPinned: true)
        for workspace in setup.manager.tabs where workspace.groupId != setup.groupId {
            setup.manager.closeWorkspace(workspace, recordHistory: false)
        }
        #expect(setup.manager.workspaceGroups.first { $0.id == emptyId }?.isEmpty == true)

        #expect(setup.app.closeMainWindow(windowId: setup.windowId))
        await setup.finish()

        #expect(ClosedItemHistoryStore.shared.menuSnapshot().items.first?.detail == "1 empty group")
        let entry = try #require(setup.takeHistoryEntry())
        #expect(entry.snapshot.tabManager.workspaces.isEmpty)
        let recordId = UUID()
        ClosedItemHistoryStore.shared.push(ClosedItemHistoryRecord(id: recordId, entry: .window(entry)))
        let managersBefore = setup.app.liveManagers()
        #expect(setup.app.reopenClosedHistoryItem(id: recordId, shouldActivate: false))
        let reopened = try #require(setup.app.liveManagers().first { manager in
            !managersBefore.contains { $0 === manager }
        })
        #expect(reopened.workspaceGroups.map(\.name) == ["Empty"])
        #expect(reopened.workspaceGroups.allSatisfy { $0.isPinned && $0.isEmpty })
    }

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func appSavesTheGroupAndRecordsTheRest() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markIdle()
        setup.manager.tabs[0].setCustomTitle("Loose \(setup.groupId)")
        setup.member.setCustomTitle("Renamed")
        let loose = setup.manager.tabs[0].id
        let start = Date()

        #expect(setup.app.closeMainWindow(windowId: setup.windowId))
        await setup.app.finishSavedGroupsBeforeExit()

        let listing = try #require(try await setup.controller.listings().first { $0.id == setup.groupId })
        #expect(listing.workspaces.map(\.name).contains("Renamed"))
        #expect(listing.savedAt >= start.addingTimeInterval(-1))
        let entry = try #require(setup.takeHistoryEntry())
        #expect(entry.snapshot.tabManager.workspaces.map(\.workspaceId) == [loose])
        #expect(entry.workspaceIds == [loose])
        #expect(entry.snapshot.frame != nil)
    }

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)))
    func entryWithOnlyDockTabsReopens() async throws {
        let setup = try await AppWindows()
        defer { setup.tearDown() }
        setup.markIdle()
        let dock = setup.app.windowDock(forWindowId: setup.windowId)
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        let panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        let surfaceId = try #require(dock.panels[panelId]).stableSurfaceId
        for loose in setup.manager.tabs where loose.groupId == nil {
            setup.manager.closeWorkspace(loose, recordHistory: false)
        }

        #expect(setup.app.closeMainWindow(windowId: setup.windowId))
        await setup.finish()

        let entry = try #require(setup.takeHistoryEntry())
        #expect(entry.snapshot.tabManager.workspaces.isEmpty)
        let recordId = UUID()
        ClosedItemHistoryStore.shared.push(ClosedItemHistoryRecord(id: recordId, entry: .window(entry)))
        let managersBefore = setup.app.liveManagers()
        #expect(setup.app.reopenClosedHistoryItem(id: recordId, shouldActivate: false))
        let reopened = try #require(setup.app.liveManagers().first { manager in
            !managersBefore.contains { $0 === manager }
        })
        #expect(reopened.tabs.count == 1)
        #expect(reopened.workspaceGroups.isEmpty)
        let reopenedDock = try #require(setup.app.existingWindowDock(for: reopened))
        #expect(reopenedDock.panels.values.map(\.stableSurfaceId) == [surfaceId])
    }

    // MARK: Fixtures

    /// Two real windows, one of them with a loose workspace and a group. The questions are counted.
    @MainActor
    private final class AppWindows {
        let app: AppDelegate
        let windowId: UUID
        let manager: TabManager
        let member: Workspace
        let groupId: UUID
        private(set) var questions = 0
        private(set) var offered: [CloseWarningKinds] = []
        var accepts = true
        private let windowsBefore: Set<UUID>
        private let recordsBefore: Int

        var controller: SavedWorkspaceGroupController { app.savedWorkspaceGroupController }
        var window: NSWindow? { app.mainWindowContexts.values.first { $0.windowId == windowId }?.window }
        var isOpen: Bool { app.mainWindowContexts.values.contains { $0.windowId == windowId } }

        init(savesGroup: Bool = true) async throws {
            let app = try #require(AppDelegate.shared)
            self.app = app
            windowsBefore = Set(app.mainWindowContexts.values.map(\.windowId))
            recordsBefore = ClosedItemHistoryStore.shared.menuSnapshot().totalItemCount
            _ = app.createMainWindow(shouldActivate: false)
            windowId = app.createMainWindow(preferredWindowId: .ofWindowInEverySession(), shouldActivate: false)
            manager = try #require(app.tabManagerFor(windowId: windowId))
            member = try #require(manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false))
            member.setCustomTitle("Member")
            groupId = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: [member.id]))
            if savesGroup {
                _ = try await app.savedWorkspaceGroupController.save(groupId: groupId, in: manager)
            }
            app.debugCloseMainWindowConfirmationHandler = { [unowned self] _ in
                questions += 1
                return accepts
            }
            app.debugCloseMainWindowDontAskAgainHandler = { [unowned self] in
                offered.append($0)
                return false
            }
        }

        func close(_ route: CloseRoute) {
            guard let window else {
                Issue.record("The window is gone")
                return
            }
            switch route {
            case .redButton: window.performClose(nil)
            case .closeWindow: _ = app.closeWindowWithConfirmation(window)
            }
        }

        func markIdle() { manager.tabs.forEach { mark($0, .promptIdle) } }

        func markBusy(_ workspace: Workspace) { mark(workspace, .commandRunning) }

        func addBusyDockTab() throws {
            let dock = app.windowDock(forWindowId: windowId)
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            let panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
            let terminal = try #require(dock.panels[panelId] as? TerminalPanel)
            terminal.surface.setNeedsConfirmCloseOverrideForTesting(true)
        }

        func finish() async {
            #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
        }

        /// The newest entry, if this added one. It is taken out of the history.
        func takeHistoryEntry() -> ClosedWindowHistoryEntry? {
            let snapshot = ClosedItemHistoryStore.shared.menuSnapshot()
            guard snapshot.totalItemCount == recordsBefore + 1, let item = snapshot.items.first,
                  case .window(let entry) = ClosedItemHistoryStore.shared.removeRecord(id: item.id)?.record.entry
            else { return nil }
            return entry
        }

        func tearDown() {
            app.debugCloseMainWindowConfirmationHandler = nil
            app.debugCloseMainWindowDontAskAgainHandler = nil
            for id in app.mainWindowContexts.values.map(\.windowId) where !windowsBefore.contains(id) {
                _ = app.closeMainWindow(windowId: id, recordHistory: false)
            }
            controller.saver.queue.delete(groupId, revision: nil)
            while ClosedItemHistoryStore.shared.menuSnapshot().totalItemCount > recordsBefore,
                  let item = ClosedItemHistoryStore.shared.menuSnapshot().items.first {
                _ = ClosedItemHistoryStore.shared.removeRecord(id: item.id)
            }
        }

        private func mark(_ workspace: Workspace, _ state: PanelShellActivityState) {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: state)
            }
        }
    }

    /// Closes the window as the app does: capture, save, then finalize.
    private func close(
        _ manager: TabManager,
        dock: SessionSplitContainerSnapshot? = nil,
        agentIndex: RestorableAgentSessionIndex = .empty
    ) {
        var window = snapshot(of: manager, includeScrollback: true, agentIndex: agentIndex)
        window.dock = dock
        saver.windowWillClose(window, manager: manager, agentIndex: agentIndex) { [history] in
            history.windows.append($0)
        }
        manager.finalizeAllWorkspacesForWindowClose()
        host.openManagers.removeAll { $0 === manager }
    }

    private func snapshot(
        of manager: TabManager, includeScrollback: Bool, agentIndex: RestorableAgentSessionIndex = .empty
    ) -> SessionWindowSnapshot {
        var window = host.windowShell(for: manager, keepingFrame: true)
        window.windowId = manager.windowId
        window.tabManager = manager.sessionSnapshot(
            includeScrollback: includeScrollback, restorableAgentIndex: agentIndex
        )
        return window
    }

    @MainActor
    private final class Writes {
        var ids: [UUID] = []
    }

    /// The groups whose copies are written from here on, once for each write.
    private func countWrites() -> Writes {
        let writes = Writes()
        let didWrite = saver.queue.didWrite
        saver.queue.didWrite = {
            writes.ids.append($0)
            didWrite($0)
        }
        return writes
    }

    /// What the only closed window left, which can be nothing.
    private func onlyEntry() throws -> SessionWindowSnapshot? {
        try #require(history.windows.count == 1)
        return history.windows[0]
    }

    private func finish() async {
        #expect(await saver.queue.waitForAll(within: .seconds(30)))
    }

    /// Keeps the store busy until the returned function is called.
    private func holdStore(
        _ other: SavedWorkspaceGroupStore<SessionWindowSnapshot>? = nil
    ) async throws -> () -> Void {
        let gate = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let store = other ?? store
        Task.detached {
            _ = try await store.update(id: UUID()) { _ in
                continuation.finish()
                gate.wait()
                return nil
            }
        }
        for await _ in started {}
        return { gate.signal() }
    }

    /// Opens a window with one loose workspace and a group with a copy of these workspaces.
    private func makeSavedGroup(_ names: [String]) async throws -> (TabManager, UUID) {
        let manager = makeWindow()
        return (manager, try await addSavedGroup(names, to: manager))
    }

    private func makeWindowWithOnlyASavedGroup(_ names: [String]) async throws -> (TabManager, UUID) {
        let (manager, id) = try await makeSavedGroup(names)
        manager.closeWorkspace(manager.tabs[0], recordHistory: false)
        try #require(manager.tabs.allSatisfy { $0.groupId == id })
        return (manager, id)
    }

    @discardableResult
    private func makeWindow() -> TabManager {
        let suiteName = "cmux.saved-group-window-close-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            workspaceCustomizationStore: WorkspaceCustomizationStore(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        manager.windowId = UUID()
        host.openManagers.append(manager)
        return manager
    }

    private func addWorkspaces(_ names: [String], to manager: TabManager) throws -> [Workspace] {
        try names.map { name in
            let workspace = try #require(
                manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)
            )
            workspace.setCustomTitle(name)
            return workspace
        }
    }

    private func addSavedGroup(_ names: [String], to manager: TabManager) async throws -> UUID {
        let members = try addWorkspaces(names, to: manager)
        let id = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
        let group = try #require(manager.workspaceGroups.first { $0.id == id })
        var snapshot = host.windowShell(for: manager, keepingFrame: false)
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: group, members: members, keeping: [], resumeIndexes: .cached(restorableAgentIndex: .empty)
        )
        try await store.save(SavedSidebarGroup(
            id: id, name: group.name, workspaceCount: members.count, savedAt: Date(timeIntervalSince1970: 0),
            closedItsWindow: false, snapshot: snapshot
        ))
        saver.didWriteCopy(of: id)
        return id
    }

    private func workspace(_ name: String, in manager: TabManager) throws -> Workspace {
        try #require(manager.tabs.first { $0.customTitle == name })
    }

    private func setScrollback(_ text: String, of name: String, in manager: TabManager) throws {
        let workspace = try workspace(name, in: manager)
        workspace.restoredTerminalScrollbackByPanelId[try #require(workspace.focusedPanelId)] = text
    }

    private func dockSnapshot() throws -> SessionSplitContainerSnapshot {
        let source = Workspace()
        defer { source.teardownAllPanels() }
        let dock = source.requiredDockSplitForTesting
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        _ = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        return try #require(source.sessionSnapshot(includeScrollback: false).dock)
    }

    private func setSavedScrollback(_ text: String, _ id: UUID) async throws {
        try await changeCopy(id) { $0.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback = text }
    }

    private func changeCopy(_ id: UUID, _ change: (inout SavedSidebarGroup) -> Void) async throws {
        var copy = try await store.load(id: id)
        change(&copy)
        try await store.save(copy)
    }

    private func names(_ id: UUID) async throws -> [String?] {
        try await store.load(id: id).snapshot.tabManager.workspaces.map(\.customTitle)
    }

    private func scrollback(_ id: UUID) async throws -> [String?] {
        try await store.load(id: id).snapshot.tabManager.workspaces.flatMap(\.panels).map { $0.terminal?.scrollback }
    }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent("groups/\(id.uuidString).json")
    }

    private func bytes(_ id: UUID) -> Data? { try? Data(contentsOf: file(id)) }

    private func makeRemote(_ workspace: Workspace) {
        workspace.configureRemoteConnection(
            WorkspaceRemoteConfiguration(
                destination: "build.example.com", port: nil, identityFile: nil, sshOptions: [], localProxyPort: nil,
                relayPort: nil, relayID: nil, relayToken: nil, localSocketPath: nil, terminalStartupCommand: nil
            ),
            autoConnect: false
        )
    }

    private func agent(_ sessionId: String) -> SessionRestorableAgentSnapshot {
        SessionRestorableAgentSnapshot(
            kind: .codex,
            sessionId: sessionId,
            workingDirectory: "/tmp",
            launchCommand: AgentLaunchCommandSnapshot(
                launcher: "codex", executablePath: "/usr/local/bin/codex", arguments: ["/usr/local/bin/codex"],
                workingDirectory: "/tmp", environment: nil, capturedAt: nil, source: nil
            )
        )
    }

    /// Stands in for an agent. The test ends it.
    private func startProcess(
        _ path: String = "/bin/sleep", _ arguments: [String] = ["60"], input: Pipe? = nil
    ) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let input { process.standardInput = input }
        try process.run()
        processes.append(process)
        return process
    }

    /// An index that has this Codex session in the workspace's focused tab, run by the process.
    private func agentIndex(
        _ sessionId: String, in workspace: Workspace, process: Process
    ) throws -> RestorableAgentSessionIndex {
        let panelId = try #require(workspace.focusedPanelId)
        let home = folder.appendingPathComponent("home", isDirectory: true)
        let file = RestorableAgentKind.codex.hookStoreFileURL(homeDirectory: home.path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pid = process.processIdentifier
        let identity = try #require(AgentPIDProcessIdentity(pid: pid))
        let session: [String: Any] = [
            "sessionId": sessionId,
            "workspaceId": workspace.id.uuidString,
            "surfaceId": panelId.uuidString,
            "cwd": "/tmp",
            "pid": Int(pid),
            "pidStartSeconds": identity.startSeconds,
            "pidStartMicroseconds": identity.startMicroseconds,
            "agentLifecycle": "idle",
            "updatedAt": Date().timeIntervalSince1970,
            "launchCommand": [
                "launcher": "codex", "executablePath": "/bin/sleep", "arguments": ["/bin/sleep", "60"],
                "workingDirectory": "/tmp",
            ],
        ]
        try JSONSerialization.data(withJSONObject: ["version": 1, "sessions": [sessionId: session]]).write(to: file)
        let arguments = CmuxTopProcessArguments(
            arguments: ["/bin/sleep", "60"],
            environment: [
                "CMUX_WORKSPACE_ID": workspace.id.uuidString,
                "CMUX_SURFACE_ID": panelId.uuidString,
                "CMUX_AGENT_LAUNCH_KIND": "codex",
            ]
        )
        let index = RestorableAgentSessionIndex.load(
            homeDirectory: home.path,
            fileManager: .default,
            registry: CmuxVaultAgentRegistry(registrations: []),
            detectedSnapshots: [:],
            processArgumentsProvider: { $0 == Int(pid) ? arguments : nil }
        )
        try #require(index.hasLiveProcess(workspaceId: workspace.id, panelId: panelId))
        return index
    }
}
