import AppKit
import CMUXAgentLaunch
import CmuxControlSocket
import CmuxCore
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Saving open groups from the captures that the app makes of its session.
@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupAutosaveTests {
    enum Refusal: CaseIterable, Sendable {
        case noSource, staleAgents, inProgress, notSaved, ignoringItsCopy
    }

    /// How a session that can be older than a copy gets into windows.
    enum OlderSession: CaseIterable, Sendable {
        case previousLaunch, backupAtStartup, imported
        /// A normal start.
        case lastSession

        /// How many seconds newer than the session a copy is that must win.
        var newerCopy: TimeInterval { self == .lastSession ? 180 : 11 }
    }

    /// The app's side of ``OlderSession``.
    enum AppRoute: CaseIterable, Sendable {
        case previousLaunch, importedFile, backupAtStartup, archiveAtStartup, lastSessionAtStartup
        /// A normal start after the saves of the session failed or were held back.
        case staleLastSessionAtStartup

        /// When the session was captured, in seconds from now.
        var capturedAt: TimeInterval {
            switch self {
            // An import does not depend on the dates.
            case .importedFile: 60
            case .previousLaunch, .backupAtStartup, .archiveAtStartup: -60
            case .lastSessionAtStartup: -90
            case .staleLastSessionAtStartup: -180
            }
        }
    }

    /// Why a restored group must not follow its copy, although the copy's file is
    /// older than the session.
    enum NewerCopy: CaseIterable, Sendable {
        case groupIsOpen, writtenSinceLaunch, writeIsQueued
    }

    enum Unsavable: CaseIterable, Sendable {
        /// It is in the session, but not in a saved group.
        case ssh
        /// It is not in the session either.
        case remoteTmuxLogin
    }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-autosave-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What is written

    @Test func changeReachesTheCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(with: saver)

        #expect(try await names(id) == ["Renamed", "B"])
        #expect(saver.presence.writtenSinceLaunch == [id])
    }

    @Test func unchangedGroupIsNotWritten() async throws {
        let (_, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        let before = bytes(id)

        await capture(with: saver)
        await capture(with: saver)

        #expect(bytes(id) == before)
        #expect(saver.presence.writtenSinceLaunch.isEmpty)
    }

    @Test(arguments: Refusal.allCases)
    func captureThatMustNotWrite(_ refusal: Refusal) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        if refusal == .notSaved { try await store.delete(id: id) }
        let saver = makeSaver()
        if refusal == .inProgress { saver.groupsInProgress = [id] }
        if refusal == .ignoringItsCopy { try ignoreCopy(of: id, in: manager) }
        let before = bytes(id)
        #expect((before == nil) == (refusal == .notSaved))
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(
            with: saver, source: refusal == .noSource ? nil : .automatic, hasFreshAgents: refusal != .staleAgents
        )

        #expect(bytes(id) == before)
        #expect(saver.isSaved(id, in: manager) == ![.notSaved, .ignoringItsCopy].contains(refusal))
    }

    /// The capture and the deletion overlap, or the file was removed by hand.
    @Test func copyThatIsGoneIsNotWrittenAgain() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        try await store.delete(id: id)

        await capture(with: saver)

        #expect(bytes(id) == nil)
        #expect(!saver.isSaved(id, in: manager))
    }

    /// The capture has no text, and the old place of the tab is gone.
    @Test(arguments: [false, true])
    func textOfAMovedTabStaysWhenItsWorkspaceCloses(intoDock: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        try await changeCopy(id) { copy in
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback = "a"
            copy.snapshot.tabManager.workspaces[1].panels[0].terminal?.scrollback = "b"
        }
        let saver = makeSaver()
        saver.noteOpenGroups()
        let (a, b) = (try workspace("A", in: manager), try workspace("B", in: manager))
        let dock = b.requiredDockSplitForTesting
        let panelId = try #require(a.focusedPanelId)
        let tab = try #require(a.detachSurface(panelId: panelId))
        if intoDock {
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            try #require(dock.attachDetachedSurface(tab, inPane: pane, focus: false) != nil)
        } else {
            let pane = try #require(b.bonsplitController.allPaneIds.first)
            try #require(b.attachDetachedSurface(tab, inPane: pane, focus: false) != nil)
        }
        manager.closeWorkspace(a, recordHistory: false)

        await capture(with: saver)

        #expect(try await names(id) == ["B"])
        let saved = try #require(try await store.load(id: id).snapshot.tabManager.workspaces.first)
        let panels = saved.panels + (saved.dock?.panels ?? [])
        #expect(panels.first { $0.stableSurfaceId == tab.panel.stableSurfaceId }?.terminal?.scrollback == "a")
        #expect(panels.compactMap { $0.terminal?.scrollback }.sorted() == ["a", "b"])
    }

    @Test func quitKeepsTheCopysAgentsAndRecordsTheWindow() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try await changeCopy(id) { copy in
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.agent = self.agent()
        }
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(with: saver, source: .quit, hasFreshAgents: false)

        let saved = try await store.load(id: id)
        #expect(try await names(id) == ["Renamed"])
        #expect(saved.closedItsWindow)
        #expect(saved.snapshot.frame?.width == StubSavedWorkspaceGroupHost.frame.width)
        #expect(saved.snapshot.tabManager.workspaces[0].panels[0].terminal?.agent?.sessionId == "saved-session")
    }

    // MARK: Which workspaces stay

    @Test func workspaceClosedRightAfterLaunchLeaves() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        saver.noteOpenGroups()

        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)
        await capture(with: saver)

        #expect(try await names(id) == ["A"])
    }

    @Test func workspaceThatNeverOpenedStays() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(with: saver)

        #expect(try await names(id) == ["Renamed", "B"])
    }

    /// Without `notesFirst`, the capture still has the workspace under its saved id.
    @Test(arguments: [true, false])
    func blankWorkspaceKeepsItsSavedContents(notesFirst: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let blank = try workspace("B", in: manager)
        let savedId = blank.stableId
        let savedPanelIds = try await store.load(id: id).snapshot.tabManager.workspaces[1].panels.map(\.id)
        try #require(!savedPanelIds.isEmpty)
        let saver = makeSaver()
        blank.setCustomTitle("Blank")
        blank.cameBackWithoutTabs = true
        manager.tabs[0].cameBackWithoutTabs = true

        if notesFirst { saver.noteOpenGroups() }
        await capture(with: saver)
        await capture(with: saver)

        #expect(blank.stableId != savedId)
        // Also outside a group, because it can join one later.
        #expect(!manager.tabs.contains { $0.cameBackWithoutTabs })
        let saved = try await store.load(id: id).snapshot.tabManager.workspaces
        #expect(saved.map(\.customTitle) == ["A", "Blank", "B"])
        #expect(saved.last?.stableId == savedId)
        #expect(saved.last?.panels.map(\.id) == savedPanelIds)
    }

    /// Noted under its saved id first, it would count as departed.
    @Test func blankWorkspaceIsRenewedBeforeItIsNoted() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let blank = try workspace("B", in: manager)
        let savedId = blank.stableId
        blank.cameBackWithoutTabs = true
        let saver = makeSaver()

        saver.noteOpenGroups()

        #expect(!saver.presence.departed(from: id, openNow: []).contains(savedId))
        #expect(saver.presence.departed(from: id, openNow: []).contains(blank.stableId))
    }

    @Test func workspacesPastTheCaptureLimitStay() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        saver.noteOpenGroups()
        manager.tabs[1].setCustomTitle("Renamed")
        var session = session()
        session.windows[0].tabManager.workspaces.removeLast()

        saver.sessionWasCaptured(session, source: .automatic, hasFreshAgents: true)
        await finish(saver)

        #expect(try await names(id) == ["Renamed", "B"])
    }

    @Test(arguments: Unsavable.allCases)
    func unsavableWorkspaceKeepsItsEarlierContents(_ kind: Unsavable) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        saver.noteOpenGroups()
        let unsavable = try workspace("B", in: manager)
        switch kind {
        case .ssh: makeRemote(unsavable)
        case .remoteTmuxLogin: unsavable.isRemoteTmuxAuthLogin = true
        }
        #expect(session().windows[0].tabManager.workspaces.count == (kind == .ssh ? 3 : 2))
        unsavable.setCustomTitle("Remote")
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(with: saver)

        let saved = try await store.load(id: id).snapshot.tabManager.workspaces
        #expect(saved.map(\.customTitle) == ["Renamed", "B"])
        let kept = try #require(saved.last)
        #expect(kept.stableId == unsavable.stableId)
        #expect(kept.remote == nil)
        #expect(!kept.panels.isEmpty)
    }

    /// The open header can have another workspace id than its saved version.
    @Test func headerThatCannotBeSavedStaysTheHeader() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let header = try #require(manager.workspaceGroupAnchor(for: id))
        let savedHeaderId = UUID()
        try await changeCopy(id) { copy in
            for index in copy.snapshot.tabManager.workspaces.indices
            where copy.snapshot.tabManager.workspaces[index].stableId == header.stableId {
                copy.snapshot.tabManager.workspaces[index].workspaceId = savedHeaderId
            }
            copy.snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceId = savedHeaderId
        }
        let provenance = try await store.load(id: id).snapshot.tabManager.workspaceGroups?.first?.anchorWorkspaceProvenance
        let saver = makeSaver()
        makeRemote(header)

        await capture(with: saver)

        let saved = try await store.load(id: id).snapshot.tabManager
        let group = try #require(saved.workspaceGroups?.first)
        let index = try #require(group.anchorMemberIndex)
        #expect(saved.workspaces.count == 2)
        #expect(saved.workspaces[index].stableId == header.stableId)
        #expect(group.anchorWorkspaceId == savedHeaderId)
        #expect(group.anchorWorkspaceProvenance == provenance)
    }

    @Test func movingBetweenSavedGroups() async throws {
        let (manager, first) = try await makeSavedGroup(["A", "B"])
        let other = try addWorkspaces(["C"], to: manager)
        let second = try #require(manager.createWorkspaceGroup(name: "Second", childWorkspaceIds: other.map(\.id)))
        try await saveCopy(of: second, in: manager)
        let saver = makeSaver()
        saver.noteOpenGroups()

        manager.addWorkspaceToGroup(workspaceId: try workspace("B", in: manager).id, groupId: second)
        await capture(with: saver)

        #expect(try await names(first) == ["A"])
        #expect(try await Set(names(second)) == ["B", "C"])
    }

    /// The group is in two windows, for example after Restore Previous Launch.
    /// Only the version that follows the copy is saved.
    @Test func versionInAnotherWindowIsNotMixedIn() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        saver.noteOpenGroups()
        let earlier = saver.preparingToRestorePreviousLaunch(session())
        let other = makeWindow()
        other.restoreSessionSnapshot(
            earlier.windows[0].tabManager,
            excludingStableIdentities: manager.liveStableIdentitySet(),
            excludingWorkspaceIds: manager.liveWorkspaceIdSet()
        )
        other.tabs[1].setCustomTitle("Earlier")
        host.openManagers.reverse()
        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)

        await capture(with: saver)

        #expect(try await names(id) == ["A"])
        #expect(saver.isSaved(id, in: manager))
        #expect(!saver.isSaved(id, in: other))
    }

    /// Opening puts agents to sleep, and nothing runs in their tabs until they are shown.
    @Test func sleepingAgentsStayInTheCopy() async throws {
        let (source, id) = try await makeSavedGroup(["A", "B"])
        try await changeCopy(id) { copy in
            copy.snapshot.tabManager.workspaces[1].panels[0].terminal?.agent = self.agent()
            copy.snapshot.tabManager.workspaces[1].panels[0].terminal?.wasAgentRunning = true
        }
        let copy = try await store.load(id: id)
        host.openManagers.removeAll { $0 === source }
        let manager = makeWindow()
        let preparation = SavedWorkspaceGroupOpenPreparation(autoResumesAgents: true, now: Date())
        let group = try #require(copy.snapshot.tabManager.workspaceGroups?.first)
        let opened = manager.restoreSavedGroup(
            group,
            workspaces: copy.snapshot.tabManager.workspaces.map(preparation.prepare),
            selecting: nil,
            excludingStableIdentities: [],
            excludingWorkspaceIds: []
        )
        #expect(opened == [0, 1])
        let saver = makeSaver()
        try workspace("A", in: manager).setCustomTitle("Renamed")

        await capture(with: saver)
        await capture(with: saver)

        let saved = try await store.load(id: id).snapshot.tabManager.workspaces
        #expect(saved.map(\.customTitle) == ["Renamed", "B"])
        #expect(saved.last?.panels.compactMap(\.terminal?.agent?.sessionId) == ["saved-session"])
    }

    /// No scan can find a command in a terminal that has not started.
    @Test(arguments: ["tmux", "ssh"], [false, true])
    func commandOfATabThatWasNeverShownStays(kind: String, inDock: Bool) async throws {
        let (manager, id, terminal) = try await restoreTab(resuming: kind, inDock: inDock)
        let saver = makeSaver()

        for number in 1...5 {
            try #require(manager.tabs.first { $0.groupId == id }).setCustomTitle("\(number)")
            await capture(with: saver, session: session(resumeBindings: .empty))
            #expect(try await names(id) == ["\(number)"])
            #expect(try await resumeCommand(id, inDock: inDock) == "true")
        }

        #expect(!terminal.surface.hasLiveSurface)
    }

    /// The terminal has only an idle shell, as it has after the command ended.
    @Test(.timeLimit(.minutes(1)), arguments: ["tmux", "ssh"], [false, true])
    func commandLeavesOnceItsTerminalRunsWithoutIt(kind: String, inDock: Bool) async throws {
        let (manager, id, terminal) = try await restoreTab(resuming: kind, inDock: inDock)
        defer { manager.tabs.forEach { $0.teardownAllPanels() } }
        let saver = makeSaver()
        for _ in 1...4 { await capture(with: saver, session: session(resumeBindings: .empty)) }
        #expect(try await resumeCommand(id, inDock: inDock) == "true")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        terminal.hostedView.frame = window.contentLayoutRect
        window.contentView?.addSubview(terminal.hostedView)
        await AppKitTestEventPump().startSurface(terminal.surface)
        try #require(terminal.surface.hasLiveSurface)
        for _ in 1...4 { await capture(with: saver, session: session(resumeBindings: .empty)) }

        #expect(try await resumeCommand(id, inDock: inDock) == nil)
    }

    /// A window that is only kept for recovery can hold an old state of the same group.
    @Test func sessionWindowOfNoOpenWindowIsNotSaved() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        var session = session()
        var old = session.windows[0]
        old.windowId = UUID()
        old.tabManager.workspaces[1].customTitle = "Old"
        session.windows.insert(old, at: 0)
        session.windows[1].tabManager.workspaces[1].customTitle = "Current"

        await capture(with: saver, session: session)

        #expect(try await names(id) == ["Current"])

        session.windows.removeLast()
        old.tabManager.workspaces[1].customTitle = "Older"
        old.windowId = nil
        session.windows = [old]
        await capture(with: saver, session: session)

        #expect(try await names(id) == ["Current"])
        #expect(saver.isSaved(id, in: manager))
    }

    // MARK: Earlier versions

    @Test(arguments: [true, false])
    func restoredEarlierVersionDoesNotOverwrite(isOpen: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let saver = makeSaver()
        let previousLaunch = session()
        if !isOpen {
            manager.tabs[1].setCustomTitle("Newer")
            await capture(with: saver)
            #expect(try await names(id) == ["Newer", "B"])
            manager.ungroupWorkspaceGroup(groupId: id)
        }

        let restored = restorePreviousLaunch(previousLaunch, with: saver)
        // The closing date of the ungrouped version.
        await finish(saver)
        let before = bytes(id)
        try workspace("B", in: restored).setCustomTitle("Older")
        await capture(with: saver)

        #expect(bytes(id) == before)
        #expect(!saver.isSaved(id, in: restored))
        #expect(saver.isSaved(id, in: manager) == isOpen)
    }

    /// The date of the file says nothing here, so each of these must be enough.
    @Test(.timeLimit(.minutes(1)), arguments: NewerCopy.allCases)
    func restoredVersionDoesNotFollowANewerCopy(_ reason: NewerCopy) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let older = session(createdAt: 1_000_000)
        let saver = makeSaver()
        saver.noteOpenGroups()
        var release: () -> Void = {}
        defer { release() }
        switch reason {
        case .groupIsOpen:
            break
        case .writtenSinceLaunch:
            manager.tabs[1].setCustomTitle("Newer")
            await capture(with: saver)
            // The closing date is written too.
            host.openManagers = []
            saver.noteOpenGroups()
            await finish(saver)
        case .writeIsQueued:
            release = try await holdStore()
            host.openManagers = []
            saver.noteOpenGroups()
        }
        try setFileDate(of: id, to: 0)
        try #require(saver.openIds == (reason == .groupIsOpen ? [id] : []))
        try #require(saver.presence.writtenSinceLaunch == (reason == .writtenSinceLaunch ? [id] : []))
        try #require(saver.queue.pendingIds == (reason == .writeIsQueued ? [id] : []))

        let restored = restorePreviousLaunch(older, with: saver)
        release()
        await finish(saver)
        // If two windows follow the copy, the first one is saved.
        host.openManagers.reverse()
        let before = bytes(id)
        try workspace("B", in: restored).setCustomTitle("Older")
        await capture(with: saver)

        #expect(!saver.isSaved(id, in: restored))
        #expect(bytes(id) == before)
    }

    @Test func restoredGroupFollowsAnUntouchedCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let previousLaunch = session()
        try setFileDate(of: id, to: 0)
        host.openManagers.removeAll { $0 === manager }
        let saver = makeSaver()

        let restored = restorePreviousLaunch(previousLaunch, with: saver)
        try workspace("B", in: restored).setCustomTitle("Renamed")
        await capture(with: saver)

        #expect(saver.isSaved(id, in: restored))
        #expect(try await names(id) == ["A", "Renamed"])
    }

    /// An earlier launch wrote the copy after this session was captured, so
    /// nothing was written since this launch and the group is not open.
    @Test(arguments: OlderSession.allCases)
    func olderSessionDoesNotOverwriteANewerCopy(_ route: OlderSession) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let older = session()
        manager.tabs[1].setCustomTitle("Newer")
        try await saveCopy(of: id, in: manager)
        try setFileDate(of: id, to: older.createdAt + route.newerCopy)
        host.openManagers = []
        let controller = SavedWorkspaceGroupController(store: store, host: host)
        let saver = controller.saver
        #expect(saver.presence.writtenSinceLaunch.isEmpty)
        let before = bytes(id)

        let restored = restore(prepare(older, for: route, with: saver))
        saver.noteOpenGroups()
        try workspace("B", in: restored).setCustomTitle("Older")
        await capture(with: saver)
        #expect(bytes(id) == before)

        var recentlyClosed: SessionWindowSnapshot?
        saver.windowWillClose(session().windows[0], manager: restored, agentIndex: .empty) { recentlyClosed = $0 }
        await finish(saver)
        #expect(bytes(id) == before)
        #expect(recentlyClosed?.tabManager.workspaceGroups?.map(\.id) == [id])

        _ = try await controller.save(groupId: id, in: restored)
        #expect(try await names(id) == ["A", "Older"])
        #expect(saver.isSaved(id, in: restored))
    }

    /// A quit writes the copies up to a few seconds after it captured the session.
    /// While the app runs, a copy can be saved more than a minute after the session was.
    @Test(arguments: [
        (OlderSession.previousLaunch, -60), (.previousLaunch, 9), (.backupAtStartup, -60), (.backupAtStartup, 9),
        (.lastSession, -60), (.lastSession, 90),
    ])
    func restoredGroupFollowsACopyThatIsNotNewer(route: OlderSession, seconds: TimeInterval) async throws {
        let (_, id) = try await makeSavedGroup(["A", "B"])
        let older = session(createdAt: 1_000_000)
        try setFileDate(of: id, to: older.createdAt + seconds)
        host.openManagers = []
        let saver = makeSaver()

        let restored = restore(prepare(older, for: route, with: saver))
        try workspace("B", in: restored).setCustomTitle("Renamed")
        await capture(with: saver)

        #expect(saver.isSaved(id, in: restored))
        #expect(try await names(id) == ["A", "Renamed"])
    }

    /// Its date is that of another install, or of a file that someone kept.
    @Test func importIgnoresAnOlderCopyToo() async throws {
        let (_, id) = try await makeSavedGroup(["A", "B"])
        let imported = session(createdAt: 1_000_000)
        try setFileDate(of: id, to: 0)
        host.openManagers = []
        let saver = makeSaver()
        let before = bytes(id)

        let restored = restore(prepare(imported, for: .imported, with: saver))
        try workspace("B", in: restored).setCustomTitle("Imported")
        await capture(with: saver)

        #expect(!saver.isSaved(id, in: restored))
        #expect(bytes(id) == before)
    }

    /// An unsaved group that is open can be saved later, and only the open one may follow that copy.
    @Test(arguments: [false, true])
    func reopenedWindowIgnoresCopiesAndOpenGroups(isStillOpen: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let other = try addWorkspaces(["C"], to: manager)
        let unsaved = try #require(manager.createWorkspaceGroup(name: "Unsaved", childWorkspaceIds: other.map(\.id)))
        let closed = session().windows[0]
        if !isStillOpen { host.openManagers = [] }
        let saver = makeSaver()

        let window = saver.preparingToReopenClosedWindow(closed)

        let flags = Dictionary(uniqueKeysWithValues: (window.tabManager.workspaceGroups ?? []).map {
            ($0.id, $0.ignoresSavedCopy)
        })
        #expect(flags == [id: true, unsaved: isStillOpen ? true : nil])
    }

    @Test func ignoringTheCopyOutlivesARelaunch() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        try ignoreCopy(of: id, in: manager)
        let data = try JSONEncoder().encode(session())
        host.openManagers = []
        let restored = makeWindow()
        restored.restoreSessionSnapshot(
            try JSONDecoder().decode(AppSessionSnapshot.self, from: data).windows[0].tabManager
        )
        let saver = makeSaver()
        saver.noteOpenGroups()
        let before = bytes(id)
        try workspace("B", in: restored).setCustomTitle("Renamed")

        await capture(with: saver)

        #expect(bytes(id) == before)
        #expect(!saver.isSaved(id, in: restored))
    }

    // MARK: The end of a group

    @Test func ungroupKeepsContentsAndSetsTheDate() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let contents = try await store.load(id: id).snapshot.tabManager.savedGroupContents()
        let saver = makeSaver()
        saver.noteOpenGroups()
        let start = Date()

        manager.ungroupWorkspaceGroup(groupId: id)
        manager.tabs[1].setCustomTitle("Renamed")
        await capture(with: saver)

        let saved = try await store.load(id: id)
        #expect(try saved.snapshot.tabManager.savedGroupContents() == contents)
        #expect(saved.savedAt >= start.addingTimeInterval(-1))
        #expect(saver.presence.writtenSinceLaunch == [id])
    }

    @Test func endOfAGroupThatIsBeingClosedSetsNoDate() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        saver.noteOpenGroups()
        let before = bytes(id)
        saver.groupsInProgress = [id]

        manager.ungroupWorkspaceGroup(groupId: id)
        await capture(with: saver)
        saver.groupsInProgress = []
        await capture(with: saver)

        #expect(bytes(id) == before)
    }

    // MARK: The queue

    @Test func writesKeepTheirOrder() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let queue = SavedWorkspaceGroupWriteQueue(store: store)

        for number in 1...20 {
            manager.renameWorkspaceGroup(groupId: id, name: "\(number)")
            queue.save(try groupCapture(id))
        }
        await queue.wait(for: [id])

        #expect(try await store.load(id: id).name == "20")
        #expect(queue.pendingIds.isEmpty)
    }

    /// Also if neither the capture nor the file changed since.
    @Test func failedWriteIsRetried() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        let before = bytes(id)
        manager.tabs[1].setCustomTitle("Renamed")
        // The store repairs the folder's mode, so that would not stop it.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.path) }

        await capture(with: saver)
        #expect(bytes(id) == before)
        #expect(saver.presence.writtenSinceLaunch.isEmpty)
        #expect(saver.isSaved(id, in: manager))

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.path)
        await capture(with: saver)
        #expect(try await names(id) == ["Renamed"])
    }

    @Test(arguments: ["{damaged", #"{"formatVersion": 99}"#])
    func unreadableCopyIsNotOverwritten(contents: String) async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try Data(contents.utf8).write(to: file(id))
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")

        await capture(with: saver)
        #expect(bytes(id) == Data(contents.utf8))

        manager.ungroupWorkspaceGroup(groupId: id)
        await capture(with: saver)
        #expect(bytes(id) == Data(contents.utf8))
    }

    /// A damaged file with the date and size of the good one shows whether it was read.
    @Test(arguments: [false, true])
    func sameCaptureDoesNotReadTheCopyAgain(isPastALimit: Bool) async throws {
        let (_, id) = try await makeSavedGroup(["A"])
        let queue = SavedWorkspaceGroupWriteQueue(store: store)
        var capture = try groupCapture(id)
        capture.exceedsTabLimit = isPastALimit
        // Whole seconds, because setting a date rounds its fractions.
        let modified = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file(id).path)
        let first = describe(await queue.save(capture).value)
        #expect(first == (isPastALimit ? "tooManyTabs(limit: 512)" : "nothing"))
        let handle = try FileHandle(forWritingTo: file(id))
        try handle.write(contentsOf: Data("damaged".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file(id).path)

        // An agent at work changes these all the time.
        capture.capturedAt += 8
        capture.workspaces[0].processTitle = "Working"
        capture.workspaces[0].panels[0].title = "Working"
        #expect(describe(await queue.save(capture).value) == first)

        // Any difference is compared with the copy again, and so is any other file.
        var changed = capture
        changed.departedStableIds = [UUID()]
        #expect(describe(await queue.save(changed).value) == "storage(unreadable)")
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file(id).path)
        #expect(describe(await queue.save(capture).value) == "storage(unreadable)")
    }

    /// Contents of the same size and date show whether the file was read. A
    /// save that the user asked for always reads it.
    @Test(arguments: ["{damaged", #"{"formatVersion": 99}"#])
    func unreadableCopyIsReadAgainOnlyAfterAChange(contents: String) async throws {
        let (_, id) = try await makeSavedGroup(["A"])
        let queue = SavedWorkspaceGroupWriteQueue(store: store)
        let readable = try #require(bytes(id))
        let padding = readable.count - contents.utf8.count
        let unreadable = Data(contents.utf8) + Data(repeating: UInt8(ascii: " "), count: padding)
        let failure = contents == "{damaged" ? "storage(unreadable)" : "storage(newerFormat)"
        var automatic = try groupCapture(id)
        var requested = automatic
        requested.hasScrollback = true

        try overwrite(id, with: unreadable)
        #expect(describe(await queue.save(automatic).value) == failure)
        try overwrite(id, with: readable)
        automatic.capturedAt += 8
        #expect(describe(await queue.save(automatic).value) == failure, "It was read again")

        // Another capture.
        var changed = automatic
        changed.departedStableIds = [UUID()]
        #expect(describe(await queue.save(changed).value) == "nothing")

        // Save Group reports the failure, and writes once the file is repaired.
        try overwrite(id, with: unreadable)
        #expect(describe(await queue.save(automatic).value) == failure)
        #expect(describe(await queue.save(requested).value) == failure)
        #expect(bytes(id) == unreadable)
        #expect(describe(await queue.save(automatic).value) == failure)
        try overwrite(id, with: readable)
        #expect(describe(await queue.save(requested).value) == "written")

        // Another file.
        try unreadable.write(to: file(id))
        #expect(describe(await queue.save(automatic).value) == failure)
        try readable.write(to: file(id), options: .atomic)
        #expect(describe(await queue.save(automatic).value) == "nothing")
    }

    /// The mode changes neither the date, the size nor the number of the file.
    @Test func failedReadIsRetried() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")
        let before = bytes(id)
        let revision = await store.revision(of: id)
        var requested = try groupCapture(id)
        requested.hasScrollback = true
        try setMode(0o000, of: id)
        defer { try? setMode(0o600, of: id) }

        await capture(with: saver)
        #expect(describe(await saver.queue.save(requested).value) == "storage(readFailed)")
        await capture(with: saver)
        #expect(await store.revision(of: id) == revision)
        try setMode(0o600, of: id)
        #expect(bytes(id) == before)
        #expect(saver.presence.writtenSinceLaunch.isEmpty)

        await capture(with: saver)
        #expect(try await names(id) == ["Renamed"])
    }

    /// The same capture is skipped only if it has no scrollback.
    @Test func captureWithScrollbackIsWrittenAgain() async throws {
        let (_, id) = try await makeSavedGroup(["A"])
        let queue = SavedWorkspaceGroupWriteQueue(store: store)
        var capture = try groupCapture(id)
        #expect(describe(await queue.save(capture).value) == "nothing")

        capture.hasScrollback = true
        #expect(describe(await queue.save(capture).value) == "written")
        #expect(describe(await queue.save(capture).value) == "written")

        capture.hasScrollback = false
        #expect(describe(await queue.save(capture).value) == "nothing")
    }

    @Test func deletingRemovesTheCopyAfterEarlierWrites() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        let saver = makeSaver()
        manager.tabs[1].setCustomTitle("Renamed")
        saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)

        let error = await saver.queue.delete(id, revision: nil).value

        #expect(error == nil)
        #expect(bytes(id) == nil)
        #expect(!saver.isSaved(id, in: manager))
        guard case .storage(.notFound(id)) = await saver.queue.delete(id, revision: nil).value else {
            Issue.record("Expected notFound")
            return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func waitingForTheDiskIsLimited() async throws {
        let (_, id) = try await makeSavedGroup(["A"])
        let clock = SidebarTestManualClock()
        let queue = SavedWorkspaceGroupWriteQueue(store: store, clock: clock)
        let release = try await holdStore()
        #expect(await queue.waitForAll(within: .seconds(2)), "Nothing was added")
        queue.save(try groupCapture(id))

        let waiting = Task { await queue.waitForAll(within: .seconds(2)) }
        await clock.waitUntilSleeping(for: .seconds(2))
        clock.advance(by: .seconds(1))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(await !waiting.value)
        #expect(queue.pendingIds == [id])

        release()
        // The clock stands still, so only the end of the work ends this.
        #expect(await queue.waitForAll(within: .seconds(2)))
        await clock.waitUntilIdle()
    }

    // MARK: The app's side

    @Test(.exclusiveAppContext, .besideManyOtherWindows, .timeLimit(.minutes(2)))
    func appPassesItsCapturesAndRestoresToTheSaver() async throws {
        let app = try #require(AppDelegate.shared)
        let saver = app.savedWorkspaceGroupController.saver
        let windowsBefore = Set(app.mainWindowContexts.values.map(\.windowId))
        defer { closeWindows(of: app, except: windowsBefore) }
        let windowId = app.createMainWindow(preferredWindowId: .ofWindowInEverySession(), shouldActivate: false)
        let manager = try #require(app.tabManagerFor(windowId: windowId))
        let members = try addWorkspaces(["A", "B"], to: manager)
        let id = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
        var window = StubSavedWorkspaceGroupHost().windowShell(for: manager, keepingFrame: true)
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        let session = AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1, windows: [window]
        )
        _ = await saver.queue.save(try groupCapture(id, in: session)).value
        #expect(saver.isSaved(id, in: manager))

        // Restore Previous Launch.
        #expect(app.restorePreviousSessionSnapshot(session, shouldActivate: false))
        let restored = try #require(app.liveManagers().first { other in
            other !== manager && other.workspaceGroups.contains { $0.id == id }
        })
        #expect(!saver.isSaved(id, in: restored))
        #expect(saver.isSaved(id, in: manager))
        // Only the end of the restore notes these. They are new, because the first window has the saved ones.
        let restoredIds = Set(restored.tabs.filter { $0.groupId == id }.map(\.stableId))
        #expect(restoredIds.count == 2)
        #expect(restoredIds.isDisjoint(with: members.map(\.stableId)))
        #expect(saver.presence.departed(from: id, openNow: []).isSuperset(of: restoredIds))

        // Recently Closed.
        let recordId = UUID()
        ClosedItemHistoryStore.shared.push(ClosedItemHistoryRecord(
            id: recordId, closedAt: Date(), entry: .window(ClosedWindowHistoryEntry(snapshot: window))
        ))
        let managersBefore = app.liveManagers()
        #expect(app.reopenClosedHistoryItem(id: recordId, shouldActivate: false))
        let reopened = try #require(app.liveManagers().first { other in
            !managersBefore.contains { $0 === other }
        })
        #expect(reopened.workspaceGroups.first { $0.id == id }?.ignoresSavedCopy == true)

        // The autosave.
        let writes = AsyncStream.makeStream(of: UUID.self)
        let didWrite = saver.queue.didWrite
        saver.queue.didWrite = {
            didWrite($0)
            writes.continuation.yield($0)
        }
        defer { saver.queue.didWrite = didWrite }
        // It writes nothing after an incomplete search for running agents, so it
        // tries again, as the app does. The new name keeps it from being skipped as unchanged.
        let autosaves = Task {
            var attempt = 0
            while !Task.isCancelled {
                attempt += 1
                members[0].setCustomTitle("Renamed \(attempt)")
                app.sessionAutosaveCoordinator.run(source: "test")
                // Another search takes about as long as the one that this attempt waits for.
                _ = await ProcessDetectedResumeIndexes.loadFresh()
            }
        }
        defer { autosaves.cancel() }
        for await written in writes.stream where written == id { break }
        autosaves.cancel()
        #expect(await saver.queue.delete(id, revision: nil).value == nil)
    }

    /// The saver did not write the copy, so only what the app passes to it can tell that it is newer.
    @Test(
        .exclusiveAppContext, .cleansRecentlyClosed, .besideManyOtherWindows, .timeLimit(.minutes(2)),
        arguments: AppRoute.allCases
    )
    func appFlagsTheGroupsOfOlderSessions(_ route: AppRoute) async throws {
        let app = try #require(AppDelegate.shared)
        let controller = app.savedWorkspaceGroupController
        let saver = controller.saver
        let windowsBefore = Set(app.mainWindowContexts.values.map(\.windowId))
        defer { closeWindows(of: app, except: windowsBefore) }
        // Closing the last window would quit the app.
        _ = app.createMainWindow(shouldActivate: false)
        let (saved, id) = try await makeSavedGroup(["A", "B"])
        // The window that opens gets the same id.
        saved.windowId = .ofWindowInEverySession()
        let session = session(createdAt: Date().timeIntervalSince1970 + route.capturedAt)
        host.openManagers = []
        try await controller.store.save(try await store.load(id: id))
        #expect(!saver.presence.writtenSinceLaunch.contains(id))
        let revision = await controller.store.revision(of: id)

        try open(session, by: route, in: app)

        let restored = try #require(app.liveManagers().first { $0.workspaceGroups.contains { $0.id == id } })
        #expect(restored.workspaceGroups.first { $0.id == id }?.ignoresSavedCopy == (route != .lastSessionAtStartup))
        // From here on the saver knows of the copy, as after a launch.
        saver.didWriteCopy(of: id)
        #expect(saver.isSaved(id, in: restored) == (route == .lastSessionAtStartup))
        if route != .lastSessionAtStartup {
            try workspace("B", in: restored).setCustomTitle("Older")
            let captured = try #require(app.sessionSnapshotForTesting())
            #expect(captured.windows.contains { $0.windowId == restored.windowId })
            await capture(with: saver, session: captured)
            #expect(app.closeMainWindow(windowId: try #require(restored.windowId)))
            saver.noteOpenGroups()
            await finish(saver)
            #expect(await controller.store.revision(of: id) == revision)
        }
        #expect(await saver.queue.delete(id, revision: nil).value == nil)
    }

    // MARK: Fixtures

    /// Opens the session's windows as the app does.
    ///
    /// The test app has its own bundle id, so its session files are not the
    /// user's. They are put back all the same.
    private func open(_ session: AppSessionSnapshot, by route: AppRoute, in app: AppDelegate) throws {
        let data = try JSONEncoder().encode(session)
        let atStartup: AppSessionSnapshot?
        switch route {
        case .previousLaunch:
            #expect(app.restorePreviousSessionSnapshot(session, shouldActivate: false))
            return
        case .importedFile:
            let file = folder.appendingPathComponent("export.json")
            try data.write(to: file)
            guard case .restored = TerminalController.shared.controlSessionImport(source: .file(path: file.path)) else {
                Issue.record("The file was not imported")
                return
            }
            return
        case .backupAtStartup, .archiveAtStartup:
            let bundleId = try #require(Bundle.main.bundleIdentifier)
            try #require(bundleId.hasPrefix("com.cmuxterm.app.debug"))
            let backup = try #require(app.sessionSnapshotStore.manualRestoreSnapshotFileURL())
            let backupBefore = try? Data(contentsOf: backup)
            // The newest archive counts, so it gets a date after all others.
            let archive = backup.deletingLastPathComponent()
                .appendingPathComponent("session-history/session-\(bundleId)-9999999999999-w3-p3.json")
            defer {
                try? FileManager.default.removeItem(at: archive)
                try? FileManager.default.removeItem(at: backup)
                try? backupBefore?.write(to: backup)
            }
            try? FileManager.default.removeItem(at: backup)
            let file = route == .backupAtStartup ? backup : archive
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: file)
            atStartup = app.loadStartupSessionSnapshotPruningCrashDiagnostics(primaryOutcome: .unusable)
        case .lastSessionAtStartup, .staleLastSessionAtStartup:
            atStartup = app.loadStartupSessionSnapshotPruningCrashDiagnostics(primaryOutcome: .loaded(session))
        }
        for window in try #require(atStartup).windows {
            _ = app.createMainWindow(sessionWindowSnapshot: window, shouldActivate: false)
        }
    }

    private func prepare(
        _ session: AppSessionSnapshot, for route: OlderSession, with saver: SavedWorkspaceGroupSaver
    ) -> AppSessionSnapshot {
        switch route {
        case .previousLaunch: saver.preparingToRestorePreviousLaunch(session)
        case .backupAtStartup: saver.preparingToStart(with: session, isLastSession: false)
        case .lastSession: saver.preparingToStart(with: session, isLastSession: true)
        // The app restores what it imports like the previous launch.
        case .imported: saver.preparingToRestorePreviousLaunch(saver.preparingToImport(session))
        }
    }

    private func setMode(_ mode: Int, of id: UUID) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file(id).path)
    }

    private func setFileDate(of id: UUID, to seconds: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: file(id).path
        )
    }

    /// Changes the contents of a file but not its version. The size must be the same.
    private func overwrite(_ id: UUID, with contents: Data) throws {
        try #require(bytes(id)?.count == contents.count)
        let handle = try FileHandle(forWritingTo: file(id))
        try handle.write(contentsOf: contents)
        try handle.close()
        // Whole seconds, because setting a date rounds its fractions.
        try setFileDate(of: id, to: 1_000_000)
    }

    /// Keeps the store busy until the returned function is called.
    private func holdStore() async throws -> () -> Void {
        let gate = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let store = store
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

    private func makeSaver() -> SavedWorkspaceGroupSaver {
        SavedWorkspaceGroupSaver(store: store, host: host)
    }

    /// Opens a window with one loose workspace and a group with a copy of these workspaces.
    private func makeSavedGroup(_ names: [String]) async throws -> (TabManager, UUID) {
        let manager = makeWindow()
        let members = try addWorkspaces(names, to: manager)
        let id = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
        try #require(manager.tabs.dropFirst().map(\.customTitle) == names)
        try await saveCopy(of: id, in: manager)
        return (manager, id)
    }

    private func makeWindow() -> TabManager {
        let suiteName = "cmux.saved-group-autosave-tests.\(UUID().uuidString)"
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

    private func workspace(_ name: String, in manager: TabManager) throws -> Workspace {
        try #require(manager.tabs.first { $0.customTitle == name })
    }

    private func saveCopy(of id: UUID, in manager: TabManager) async throws {
        let group = try #require(manager.workspaceGroups.first { $0.id == id })
        let members = manager.tabs.filter { $0.groupId == id }
        var snapshot = host.windowShell(for: manager, keepingFrame: false)
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: group, members: members, keeping: [], resumeIndexes: .cached(restorableAgentIndex: .empty)
        )
        try await store.save(SavedSidebarGroup(
            id: id,
            name: group.name,
            workspaceCount: members.count,
            savedAt: Date(timeIntervalSince1970: 0),
            closedItsWindow: false,
            snapshot: snapshot
        ))
    }

    private func changeCopy(_ id: UUID, _ change: (inout SavedSidebarGroup) -> Void) async throws {
        var copy = try await store.load(id: id)
        change(&copy)
        try await store.save(copy)
    }

    /// Restores a saved group with one tab that had this command, as a launch does.
    ///
    /// The command does not resume by itself. Otherwise the tab would start after
    /// a moment without being shown, and type the command into a real shell.
    private func restoreTab(
        resuming kind: String, inDock: Bool
    ) async throws -> (TabManager, UUID, TerminalPanel) {
        let source = makeWindow()
        let member = try #require(try addWorkspaces(["A"], to: source).first)
        if inDock {
            let dock = member.requiredDockSplitForTesting
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            _ = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        }
        let id = try #require(source.createWorkspaceGroup(name: "Group", childWorkspaceIds: [member.id]))
        try await saveCopy(of: id, in: source)
        try await changeCopy(id) { copy in
            let binding = SurfaceResumeBindingSnapshot(
                kind: kind, command: "true", source: "process-detected", autoResume: false, updatedAt: 1
            )
            if inDock {
                copy.snapshot.tabManager.workspaces[0].dock?.panels[0].terminal?.resumeBinding = binding
            } else {
                copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.resumeBinding = binding
            }
        }
        #expect(try await resumeCommand(id, inDock: inDock) == "true")
        host.openManagers = []
        source.tabs.forEach { $0.teardownAllPanels() }

        let manager = makeWindow()
        manager.restoreSessionSnapshot(try await store.load(id: id).snapshot.tabManager)
        let restored = try #require(manager.tabs.first { $0.groupId == id })
        let panels = inDock ? restored._dockSplit?.panels : restored.panels
        let terminal = try #require(panels?.values.first as? TerminalPanel)
        try #require(!terminal.surface.hasLiveSurface)
        let bindings = inDock
            ? restored._dockSplit?.surfaceResumeBindingsByPanelId : restored.surfaceResumeBindingsByPanelId
        try #require(bindings?[terminal.id]?.command == "true")
        return (manager, id, terminal)
    }

    private func resumeCommand(_ id: UUID, inDock: Bool) async throws -> String? {
        let workspace = try #require(try await store.load(id: id).snapshot.tabManager.workspaces.first)
        return (inDock ? workspace.dock?.panels : workspace.panels)?.first?.terminal?.resumeBinding?.command
    }

    private func session(
        createdAt: TimeInterval = 1, resumeBindings: SurfaceResumeBindingIndex? = nil
    ) -> AppSessionSnapshot {
        AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion,
            createdAt: createdAt,
            windows: host.openManagers.map { manager in
                var window = host.windowShell(for: manager, keepingFrame: true)
                window.windowId = manager.windowId
                window.tabManager = manager.sessionSnapshot(
                    includeScrollback: false, surfaceResumeBindingIndex: resumeBindings
                )
                return window
            }
        )
    }

    /// Captures the open windows as the app does, and waits for the writes.
    private func capture(
        with saver: SavedWorkspaceGroupSaver,
        source: SavedWorkspaceGroupCaptureSource? = .automatic,
        hasFreshAgents: Bool = true,
        session: AppSessionSnapshot? = nil
    ) async {
        saver.sessionWasCaptured(session ?? self.session(), source: source, hasFreshAgents: hasFreshAgents)
        await finish(saver)
    }

    private func finish(_ saver: SavedWorkspaceGroupSaver) async {
        #expect(await saver.queue.waitForAll(within: .seconds(30)))
    }

    /// An automatic capture of one group.
    private func groupCapture(_ id: UUID, in session: AppSessionSnapshot? = nil) throws -> SavedWorkspaceGroupCapture {
        let window = try #require((session ?? self.session()).windows.first)
        let group = try #require(window.tabManager.workspaceGroups?.first { $0.id == id })
        return SavedWorkspaceGroupCapture(
            group: group,
            workspaces: window.tabManager.workspaces.filter { $0.groupId == id },
            departedStableIds: [],
            shell: host.windowShell(for: TabManager(autoWelcomeIfNeeded: false), keepingFrame: false),
            selectedStableId: nil,
            closesWindow: false,
            hasScrollback: false,
            hasFreshAgents: true,
            tabsNotRunning: [],
            replacesCopy: false,
            exceedsTabLimit: false,
            capturedAt: Date(timeIntervalSince1970: 1)
        )
    }

    private func restorePreviousLaunch(
        _ session: AppSessionSnapshot, with saver: SavedWorkspaceGroupSaver
    ) -> TabManager {
        restore(saver.preparingToRestorePreviousLaunch(session))
    }

    private func restore(_ prepared: AppSessionSnapshot) -> TabManager {
        let stableIds = host.openManagers.reduce(into: Set<UUID>()) { $0.formUnion($1.liveStableIdentitySet()) }
        let workspaceIds = host.openManagers.reduce(into: Set<UUID>()) { $0.formUnion($1.liveWorkspaceIdSet()) }
        let restored = makeWindow()
        restored.restoreSessionSnapshot(
            prepared.windows[0].tabManager,
            excludingStableIdentities: stableIds,
            excludingWorkspaceIds: workspaceIds
        )
        return restored
    }

    private func ignoreCopy(of id: UUID, in manager: TabManager) throws {
        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == id })
        manager.workspaceGroups[index].ignoresSavedCopy = true
    }

    private func makeRemote(_ workspace: Workspace) {
        workspace.configureRemoteConnection(
            WorkspaceRemoteConfiguration(
                destination: "build.example.com",
                port: nil,
                identityFile: nil,
                sshOptions: [],
                localProxyPort: nil,
                relayPort: nil,
                relayID: nil,
                relayToken: nil,
                localSocketPath: nil,
                terminalStartupCommand: nil
            ),
            autoConnect: false
        )
    }

    private func agent() -> SessionRestorableAgentSnapshot {
        SessionRestorableAgentSnapshot(
            kind: .codex,
            sessionId: "saved-session",
            workingDirectory: "/tmp",
            launchCommand: AgentLaunchCommandSnapshot(
                launcher: "codex",
                executablePath: "/usr/local/bin/codex",
                arguments: ["/usr/local/bin/codex"],
                workingDirectory: "/tmp",
                environment: nil,
                capturedAt: nil,
                source: nil
            )
        )
    }

    private func closeWindows(of app: AppDelegate, except kept: Set<UUID>) {
        let handler = app.debugCloseMainWindowConfirmationHandler
        app.debugCloseMainWindowConfirmationHandler = { _ in true }
        defer { app.debugCloseMainWindowConfirmationHandler = handler }
        for id in app.mainWindowContexts.values.map(\.windowId) where !kept.contains(id) {
            _ = app.closeMainWindow(windowId: id, recordHistory: false)
        }
    }

    private func names(_ id: UUID) async throws -> [String?] {
        try await store.load(id: id).snapshot.tabManager.workspaces.map(\.customTitle)
    }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).json")
    }

    private func bytes(_ id: UUID) -> Data? {
        try? Data(contentsOf: file(id))
    }

    private func describe(_ outcome: SavedWorkspaceGroupWriteQueue.Outcome) -> String {
        switch outcome {
        case .success(let written): written == nil ? "nothing" : "written"
        case .failure(.storage(.unreadable)): "storage(unreadable)"
        case .failure(.storage(.readFailed)): "storage(readFailed)"
        case .failure(.storage(.newerFormat)): "storage(newerFormat)"
        case .failure(let error): String(describing: error)
        }
    }
}
