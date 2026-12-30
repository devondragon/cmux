import AppKit
import CmuxCommandPalette
import CmuxCore
import CmuxFoundation
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Observation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Records messages without showing them.
@MainActor
private final class MessageRecorder: SavedWorkspaceGroupPrompting {
    private(set) var messages: [SavedWorkspaceGroupMessage] = []

    func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool {
        Issue.record("Saving asks nothing")
        return false
    }

    func confirmDeleteGroup(name: String, memberCount: Int, deletesSavedCopy: Bool, remoteNote: String?) -> Bool {
        Issue.record("Saving asks nothing")
        return false
    }

    func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool {
        Issue.record("Saving asks nothing")
        return false
    }

    func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async { messages.append(message) }
}

/// Save Group: saving an open group without closing anything.
@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupSaveTests {
    enum Unsavable: CaseIterable, Sendable {
        /// Every workspace is a remote one.
        case onlyRemote
        /// The last workspace closed, and the copy that the group ignores has one.
        case emptyOverACopy
    }

    enum Failure: CaseIterable, Sendable {
        case notFound, onlyRemote, emptyOverACopy, tooManyWorkspaces, tooManyTabs, damagedCopy, newerCopy, writeFails

        var text: String {
            switch self {
            case .notFound:
                "This group is no longer in the window."
            case .onlyRemote:
                "None of this group's workspaces can be saved."
            case .emptyOverACopy:
                "This group has no open workspaces, so its earlier saved copy was kept."
            case .tooManyWorkspaces:
                "A saved group can't have more than 128 workspaces, and this one would. Move some workspaces out of the group, then try again."
            case .tooManyTabs:
                "A workspace in a saved group can't have more than 512 tabs, and one in this group does. Close some of its tabs or move them to another workspace, then try again."
            case .damagedCopy, .newerCopy:
                "An earlier saved copy of this group can't be read. Choose File > Open Saved Workspace Group, delete the copy that can't be read, then try again."
            case .writeFails:
                "Check that your disk isn't full, then try again.\n\n"
            }
        }
    }

    private static let busyText = "The group is being saved, opened, closed or deleted right now. Try again in a moment."

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-save-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let controller: SavedWorkspaceGroupController

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
        controller = SavedWorkspaceGroupController(store: store, host: host)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What is saved

    @Test func savesWithScrollbackAndClosesNothing() async throws {
        let (manager, id) = try makeGroup(["A", "B"], hasDock: true)
        let (a, b) = (try workspace("A", in: manager), try workspace("B", in: manager))
        a.restoredTerminalScrollbackByPanelId[try #require(a.focusedPanelId)] = "pane\r\n"
        let dock = try #require(a._dockSplit)
        dock.restoredTerminalScrollbackByPanelId[try #require(dock.panels.keys.first)] = "dock\r\n"
        let busyPanel = try #require(b.focusedPanelId)
        b.updatePanelShellActivityState(panelId: busyPanel, state: .commandRunning)
        b.setAgentLifecycle(key: "codex", panelId: busyPanel, lifecycle: .running)
        manager.setWorkspaceGroupColor(groupId: id, hex: "#112233")
        manager.setWorkspaceGroupIcon(groupId: id, symbol: "star.fill")
        manager.setWorkspaceGroupPinned(groupId: id, isPinned: true)
        manager.workspaceGroups[0].keepsSortedByName = true
        let (tabs, groups, selected) = (manager.tabs.map(\.id), manager.workspaceGroups, manager.selectedTabId)
        let panels = manager.tabs.map { $0.savedGroupPanelIds }

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.groupId == id)
        #expect(result.savedWorkspaceCount == 2)
        #expect(result.unsavableTitles.isEmpty)
        let saved = try await store.load(id: id)
        #expect(saved.name == "Group")
        #expect(saved.workspaceCount == 2)
        let group = try #require(saved.snapshot.tabManager.workspaceGroups?.first)
        #expect(group.customColor == "#112233")
        #expect(group.iconSymbol == "star.fill")
        #expect(group.isPinned == true)
        #expect(group.keepsSortedByName == true)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(saved.savedAt.timeIntervalSinceNow > -60)
        #expect(saved.snapshot.tabManager.workspaces.map(\.customTitle) == ["A", "B"])
        #expect(saved.snapshot.tabManager.workspaces[0].panels[0].terminal?.scrollback == "pane\r\n")
        #expect(saved.snapshot.tabManager.workspaces[0].dock?.panels[0].terminal?.scrollback == "dock\r\n")

        #expect(manager.tabs.map(\.id) == tabs)
        #expect(manager.tabs.map { $0.savedGroupPanelIds } == panels)
        #expect(manager.workspaceGroups == groups)
        #expect(manager.selectedTabId == selected)
        #expect(controller.isSaved(groupId: id, in: manager))
        #expect(controller.saver.groupsInProgress.isEmpty)
    }

    @Test func reportsWhatCannotBeSaved() async throws {
        let (manager, id) = try makeGroup(["A", "SSH", "B"])
        makeRemote(try workspace("SSH", in: manager))

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 2)
        #expect(result.unsavableTitles == ["SSH"])
        #expect(try await savedNames(id) == ["A", "B"])
        #expect(manager.tabs.count == 4)
    }

    @Test(arguments: Unsavable.allCases)
    func refusesAGroupWithNothingToSave(_ kind: Unsavable) async throws {
        let (manager, id) = try makeGroup(["A"])
        switch kind {
        case .onlyRemote:
            makeRemote(try workspace("A", in: manager))
        case .emptyOverACopy:
            try await saveCopy(of: id, in: manager)
            manager.workspaceGroups[0].ignoresSavedCopy = true
            try closeLastWorkspace(of: id, in: manager)
        }
        let before = bytes(id)

        let error = await saveError(id, in: manager)

        #expect(error.map { "\($0)" } == (kind == .emptyOverACopy ? "groupIsEmpty" : "nothingToSave"))
        #expect(bytes(id) == before)
        #expect(manager.workspaceGroups.map(\.ignoresSavedCopy) == [kind == .emptyOverACopy])
        #expect(!controller.isSaved(groupId: id, in: manager))
    }

    @Test func emptyPinnedGroupCanBeSaved() async throws {
        let (manager, id) = try makeGroup(["A"])
        try closeLastWorkspace(of: id, in: manager)

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 0)
        let saved = try await store.load(id: id)
        #expect(saved.workspaceCount == 0)
        #expect(saved.snapshot.tabManager.workspaceGroups?.first?.anchorIsEmpty == true)
        #expect(controller.isSaved(groupId: id, in: manager))
    }

    @Test func refusesPastALimit() async throws {
        let (manager, id) = try makeGroup(["A"])
        let member = try workspace("A", in: manager)
        let panel = try #require(member.focusedPanelId.flatMap { member.panels[$0] })
        let extra = (0..<512).map { _ in UUID() }
        for panelId in extra { member.panels[panelId] = panel }
        let tooManyTabs = await saveError(id, in: manager)
        for panelId in extra { member.panels[panelId] = nil }
        #expect(tooManyTabs.map { "\($0)" } == "tooManyTabs(limit: 512)")
        #expect(bytes(id) == nil)
        #expect(!controller.isSaved(groupId: id, in: manager))

        try await saveCopy(of: id, in: manager, neverOpened: (1...128).map { "\($0)" })
        let before = bytes(id)
        let tooManyWorkspaces = await saveError(id, in: manager)
        #expect(tooManyWorkspaces.map { "\($0)" } == "tooManyWorkspaces(limit: 128)")
        #expect(bytes(id) == before)
    }

    @Test func groupThatEndsDuringTheSearchIsNotFound() async throws {
        let (manager, id) = try makeGroup(["A"])
        host.whileLoadingIndexes = { manager.ungroupWorkspaceGroup(groupId: id) }

        let error = await saveError(id, in: manager)

        #expect(error.map { "\($0)" } == "groupNotFound")
        #expect(bytes(id) == nil)
    }

    // MARK: A group that has a copy

    @Test func savingAFlaggedGroupReplacesTheCopy() async throws {
        let (manager, id) = try makeGroup(["A"])
        try await saveCopy(of: id, in: manager, neverOpened: ["Never opened"])
        manager.workspaceGroups[0].ignoresSavedCopy = true
        let other = makeWindow(["Other"])
        other.workspaceGroups = [WorkspaceGroup(
            id: id, name: "Other", isCollapsed: false, isPinned: false,
            anchor: .workspace(other.tabs[1].id), customColor: nil, iconSymbol: nil
        )]
        other.tabs[1].groupId = id
        let member = try workspace("A", in: manager)
        member.setCustomTitle("Renamed")
        #expect(!controller.isSaved(groupId: id, in: manager))

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 1)
        #expect(try await savedNames(id) == ["Renamed"])
        #expect(manager.workspaceGroups.map(\.ignoresSavedCopy) == [false])
        #expect(other.workspaceGroups.map(\.ignoresSavedCopy) == [true])
        #expect(controller.isSaved(groupId: id, in: manager))
        #expect(!controller.isSaved(groupId: id, in: other))

        // Only the saved version is saved from here on.
        member.setCustomTitle("Again")
        await autosave()
        #expect(try await savedNames(id) == ["Again"])
    }

    @Test func failedWriteKeepsTheFlagAndTheCopy() async throws {
        let (manager, id) = try makeGroup(["A"])
        try await saveCopy(of: id, in: manager)
        manager.workspaceGroups[0].ignoresSavedCopy = true
        try workspace("A", in: manager).setCustomTitle("Renamed")
        let before = bytes(id)
        host.failingSave = 1

        guard case .storage(.writeFailed) = await saveError(id, in: manager) else {
            Issue.record("Expected writeFailed")
            return
        }

        #expect(bytes(id) == before)
        #expect(manager.workspaceGroups.map(\.ignoresSavedCopy) == [true])
        #expect(!controller.isSaved(groupId: id, in: manager))
        #expect(controller.saver.groupsInProgress.isEmpty)
        // The next attempt works.
        _ = try await controller.save(groupId: id, in: manager)
        #expect(try await savedNames(id) == ["Renamed"])
    }

    @Test(arguments: ["damaged", #"{"formatVersion": 99}"#], [false, true])
    func copyThatCannotBeReadIsNotReplaced(contents: String, ignoresCopy: Bool) async throws {
        let (manager, id) = try makeGroup(["A"])
        try writeCopy(contents, of: id)
        manager.workspaceGroups[0].ignoresSavedCopy = ignoresCopy

        guard case .storage(let error) = await saveError(id, in: manager) else {
            Issue.record("Expected a storage error")
            return
        }

        #expect(error == (contents == "damaged" ? .unreadable(id) : .newerFormat(id)))
        #expect(bytes(id) == Data(contents.utf8))
        #expect(manager.workspaceGroups.map(\.ignoresSavedCopy) == [ignoresCopy])
    }

    @Test(arguments: [false, true])
    func copyThatWasDeletedOnDiskIsWrittenAgain(ignoresCopy: Bool) async throws {
        let (manager, id) = try makeGroup(["A"])
        try await saveCopy(of: id, in: manager)
        manager.workspaceGroups[0].ignoresSavedCopy = ignoresCopy
        try FileManager.default.removeItem(at: file(id))

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 1)
        #expect(try await savedNames(id) == ["A"])
        #expect(controller.isSaved(groupId: id, in: manager))
    }

    /// The menus do not offer this, but the CLI does.
    @Test func savedGroupIsMergedIntoItsCopy() async throws {
        let (manager, id) = try makeGroup(["A", "B"])
        try await saveCopy(of: id, in: manager, neverOpened: ["Never opened"])
        controller.saver.noteOpenGroups()
        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 2)
        #expect(try await savedNames(id) == ["A", "Never opened"])
    }

    /// Nothing but the output changed, which the comparison with the copy leaves out.
    @Test func savingAgainStoresTheNewScrollback() async throws {
        let (manager, id) = try makeGroup(["A"])
        let member = try workspace("A", in: manager)
        let panelId = try #require(member.focusedPanelId)
        member.restoredTerminalScrollbackByPanelId[panelId] = "old\r\n"
        _ = try await controller.save(groupId: id, in: manager)
        #expect(try await savedTerminal(id)?.scrollback == "old\r\n")
        member.restoredTerminalScrollbackByPanelId[panelId] = "new\r\n"

        _ = try await controller.save(groupId: id, in: manager)

        #expect(try await savedTerminal(id)?.scrollback == "new\r\n")
    }

    /// A search that took too long says nothing about agents, and neither does
    /// any search about a tab that has not started.
    @Test(arguments: [false, true], [false, true])
    func agentLeavesOnlyIfAFreshSearchMissesItInARunningTab(isFresh: Bool, isRunning: Bool) async throws {
        let (manager, id) = try makeGroup(["A"])
        try await saveCopy(of: id, in: manager) { copy in
            copy.snapshot.tabManager.workspaces[0].panels[0].terminal?.agent = SessionRestorableAgentSnapshot(
                kind: .codex, sessionId: "saved-session"
            )
        }
        if isFresh {
            host.resumeIndexes = ProcessDetectedResumeIndexes(
                restorableAgentIndex: .empty, surfaceResumeBindingIndex: .empty
            )
        }
        let member = try workspace("A", in: manager)
        let terminal = try #require(member.focusedPanelId.flatMap { member.terminalPanel(for: $0) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        if isRunning {
            terminal.hostedView.frame = window.contentLayoutRect
            window.contentView?.addSubview(terminal.hostedView)
            await AppKitTestEventPump().startSurface(terminal.surface)
        }
        try #require(terminal.surface.hasLiveSurface == isRunning)

        _ = try await controller.save(groupId: id, in: manager)

        let agent = try await savedTerminal(id)?.agent
        #expect(agent?.sessionId == (isFresh && isRunning ? nil : "saved-session"))
    }

    @Test func headerThatCannotBeSavedStaysTheHeader() async throws {
        let (manager, id) = try makeGroup(["A", "B"])
        manager.workspaceGroups[0].anchorWorkspaceProvenance = .generated
        try await saveCopy(of: id, in: manager)
        let header = try #require(manager.workspaceGroupAnchor(for: id))
        makeRemote(header)

        let result = try await controller.save(groupId: id, in: manager)

        #expect(result.savedWorkspaceCount == 2)
        #expect(result.unsavableTitles == [header.title])
        let saved = try await store.load(id: id).snapshot.tabManager
        let group = try #require(saved.workspaceGroups?.first)
        let index = try #require(group.anchorMemberIndex)
        #expect(saved.workspaces[index].stableId == header.stableId)
        #expect(group.anchorWorkspaceProvenance == "generated")
    }

    // MARK: While and after it saves

    @Test func laterChangesAreSavedAutomatically() async throws {
        let (manager, id) = try makeGroup(["A"])
        let member = try workspace("A", in: manager)
        member.restoredTerminalScrollbackByPanelId[try #require(member.focusedPanelId)] = "output\r\n"
        _ = try await controller.save(groupId: id, in: manager)
        member.setCustomTitle("Renamed")

        await autosave()

        #expect(try await savedNames(id) == ["Renamed"])
        #expect(try await savedTerminal(id)?.scrollback == "output\r\n")
    }

    /// The group was never noted before, so the save has to do it.
    @Test(arguments: [false, true])
    func workspaceClosedDuringTheWriteLeavesWithTheNextAutomaticSave(ignoresCopy: Bool) async throws {
        let (manager, id) = try makeGroup(["A", "B"])
        if ignoresCopy {
            try await saveCopy(of: id, in: manager)
            manager.workspaceGroups[0].ignoresSavedCopy = true
        }
        let closing = try workspace("B", in: manager)
        host.whileSaving = { manager.closeWorkspace(closing, recordHistory: false) }

        let result = try await controller.save(groupId: id, in: manager)
        await host.saveInterruption?.value

        #expect(result.savedWorkspaceCount == 2)
        #expect(try await savedNames(id) == ["A", "B"])
        #expect(!manager.tabs.contains { $0 === closing })
        await autosave()
        #expect(try await savedNames(id) == ["A"])
    }

    @Test func workspaceClosedDuringTheSearchIsNotSaved() async throws {
        let (manager, id) = try makeGroup(["A", "B"])
        try await saveCopy(of: id, in: manager)
        let closing = try workspace("B", in: manager)
        host.whileLoadingIndexes = { manager.closeWorkspace(closing, recordHistory: false) }

        _ = try await controller.save(groupId: id, in: manager)

        #expect(try await savedNames(id) == ["A"])
    }

    /// It joins during the search, and closes during the write.
    @Test func workspaceThatOnlyTheSaveSawLeavesTheCopy() async throws {
        let (manager, id) = try makeGroup(["A"])
        let loose = manager.tabs[0]
        loose.setCustomTitle("Loose")
        host.whileLoadingIndexes = { manager.addWorkspaceToGroup(workspaceId: loose.id, groupId: id) }
        host.whileSaving = { manager.closeWorkspace(loose, recordHistory: false) }

        _ = try await controller.save(groupId: id, in: manager)
        await host.saveInterruption?.value

        #expect(try await savedNames(id).contains("Loose"))
        await autosave()
        #expect(try await savedNames(id) == ["A"])
    }

    @Test func groupThatEndsDuringTheWriteGetsItsClosingDate() async throws {
        let (manager, id) = try makeGroup(["A"])
        host.whileSaving = { manager.ungroupWorkspaceGroup(groupId: id) }
        let didWrite = controller.saver.queue.didWrite
        var writeCount = 0
        controller.saver.queue.didWrite = {
            didWrite($0)
            writeCount += 1
        }

        _ = try await controller.save(groupId: id, in: manager)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))

        #expect(writeCount == 2)
        #expect(try await savedNames(id) == ["A"])
        #expect(!controller.isSaved(groupId: id, in: manager))
    }

    @Test func otherActionsAreRefusedMeanwhile() async throws {
        let (manager, id) = try makeGroup(["A"])
        var errors: [String] = []
        host.whileSaving = { [self] in
            errors.append(await saveError(id, in: manager).map { "\($0)" } ?? "none")
            do {
                try await controller.delete(id: id)
            } catch {
                errors.append("\(error)")
            }
        }

        _ = try await controller.save(groupId: id, in: manager)
        await host.saveInterruption?.value

        #expect(errors == ["alreadyInProgress", "alreadyInProgress"])
        #expect(try await savedNames(id) == ["A"])
    }

    /// A save that is still waiting must not replace what Save Group writes.
    @Test func savingWaitsForEarlierSaves() async throws {
        let (manager, id) = try makeGroup(["A"])
        try await saveCopy(of: id, in: manager)
        // Knows about the copy from the start, as after a launch.
        let controller = SavedWorkspaceGroupController(store: store, host: host)
        let member = try workspace("A", in: manager)
        for number in 1...20 {
            member.setCustomTitle("\(number)")
            controller.saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)
        }
        member.setCustomTitle("Last")
        var pendingDuringTheSearch: Set<UUID>?
        host.whileLoadingIndexes = { pendingDuringTheSearch = controller.saver.queue.pendingIds }

        _ = try await controller.save(groupId: id, in: manager)

        #expect(pendingDuringTheSearch == [])
        #expect(try await savedNames(id) == ["Last"])
    }

    // MARK: Messages

    @Test func messageNamesWhatCannotBeSaved() async throws {
        let (manager, id) = try makeGroup(["A", "SSH", "Cloud"])
        makeRemote(try workspace("SSH", in: manager))
        makeRemote(try workspace("Cloud", in: manager))
        let prompts = MessageRecorder()

        await SavedWorkspaceGroupSaveFlow(controller: controller, prompts: prompts)
            .run(groupId: id, in: manager, window: nil)

        #expect(prompts.messages == [SavedWorkspaceGroupMessage(
            title: "Some workspaces weren't saved", text: "These can't be saved:\n• SSH\n• Cloud"
        )])
        #expect(controller.isSaved(groupId: id, in: manager))
    }

    @Test func successNeedsNoMessage() async throws {
        let (manager, id) = try makeGroup(["A"])

        #expect(await messages(saving: id, in: manager).isEmpty)
        #expect(controller.isSaved(groupId: id, in: manager))
    }

    /// Nothing closes here, so no text may say that something did or did not.
    @Test(arguments: Failure.allCases)
    func failureSaysWhatHappened(_ failure: Failure) async throws {
        let (manager, groupId) = try makeGroup(["A"])
        var id = groupId
        let member = try workspace("A", in: manager)
        let extra = (0..<512).map { _ in UUID() }
        defer { for panelId in extra { member.panels[panelId] = nil } }
        switch failure {
        case .notFound:
            id = UUID()
        case .onlyRemote:
            makeRemote(member)
        case .emptyOverACopy:
            try await saveCopy(of: id, in: manager)
            manager.workspaceGroups[0].ignoresSavedCopy = true
            try closeLastWorkspace(of: id, in: manager)
        case .tooManyWorkspaces:
            try await saveCopy(of: id, in: manager, neverOpened: (1...128).map { "\($0)" })
        case .tooManyTabs:
            let panel = try #require(member.panels.values.first)
            for panelId in extra { member.panels[panelId] = panel }
        case .damagedCopy:
            try writeCopy("damaged", of: id)
        case .newerCopy:
            try writeCopy(#"{"formatVersion": 99}"#, of: id)
        case .writeFails:
            host.failingSave = 1
        }

        let messages = await messages(saving: id, in: manager)

        #expect(messages.map(\.title) == ["The group wasn't saved"])
        let text = try #require(messages.first?.text)
        #expect(!text.contains("closed"))
        if failure == .writeFails {
            // The system's reason comes last.
            #expect(text.hasPrefix(failure.text) && text.count > failure.text.count)
        } else {
            #expect(text == failure.text)
        }
    }

    @Test func closeAndSaveDuringASaveSaysWhyNothingHappens() async throws {
        let (manager, id) = try makeGroup(["A"])
        let (saves, closes) = (MessageRecorder(), MessageRecorder())
        let save = SavedWorkspaceGroupSaveFlow(controller: controller, prompts: saves)
        let close = SavedWorkspaceGroupCloseFlow(controller: controller, prompts: closes)
        host.whileSaving = {
            await close.run(groupId: id, in: manager, window: nil)
            // A second click on the command that runs.
            await save.run(groupId: id, in: manager, window: nil)
        }

        await save.run(groupId: id, in: manager, window: nil)
        await host.saveInterruption?.value

        #expect(closes.messages == [
            SavedWorkspaceGroupMessage(title: "The group didn't close", text: Self.busyText),
        ])
        #expect(saves.messages.isEmpty)
        #expect(controller.isSaved(groupId: id, in: manager))
        // The first save let go of the group.
        makeRemote(try workspace("A", in: manager))
        await save.run(groupId: id, in: manager, window: nil)
        #expect(saves.messages.count == 1)
    }

    @Test func saveDuringACloseAndSaveSaysWhyNothingHappens() async throws {
        let (manager, id) = try makeGroup(["A"])
        let (saves, closes) = (MessageRecorder(), MessageRecorder())
        let save = SavedWorkspaceGroupSaveFlow(controller: controller, prompts: saves)
        let close = SavedWorkspaceGroupCloseFlow(controller: controller, prompts: closes)
        host.whileSaving = {
            await save.run(groupId: id, in: manager, window: nil)
            await close.run(groupId: id, in: manager, window: nil)
        }

        await close.run(groupId: id, in: manager, window: nil)
        await host.saveInterruption?.value

        #expect(saves.messages == [
            SavedWorkspaceGroupMessage(title: "The group wasn't saved", text: Self.busyText),
        ])
        #expect(closes.messages.isEmpty)
        #expect(manager.workspaceGroups.isEmpty)
    }

    @Test func openAndDeleteSayThatTheGroupIsBusy() {
        let error = SavedWorkspaceGroupError.alreadyInProgress
        #expect(SavedWorkspaceGroupMessage(openError: error).text == Self.busyText)
        #expect(SavedWorkspaceGroupMessage(deleteError: error).text == Self.busyText)
    }

    // MARK: Entries

    /// The copy appears and goes without any change to the sidebar.
    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: [true, false])
    func headerMenuOffersItOnlyForUnsavedGroups(usesAppKitList: Bool) async throws {
        let app = try #require(AppDelegate.shared)
        let saver = app.savedWorkspaceGroupController.saver
        let sidebar = try WorkspaceGroupSortMenuTests.Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["a"])
        defer { sidebar.tearDown() }
        let id = try #require(sidebar.manager.workspaceGroups.first?.id)
        defer { saver.didDeleteCopy(of: id) }

        let unsaved = try await sidebar.headerMenu()
        let save = try #require(unsaved.items.firstIndex { $0.title == "Save Group" })
        #expect(unsaved.items[save].isEnabled)
        #expect(unsaved.items[save + 1].title == "Close and Save Group")

        // Also after its menu was open, the row must not redraw.
        await SidebarLazyLayoutScaleTests.drainMainRunLoop(for: sidebar.window)
        let redraws = sidebar.headerRedrawCount
        #expect((redraws > 0) == !usesAppKitList)
        saver.didWriteCopy(of: id)
        await SidebarLazyLayoutScaleTests.drainMainRunLoop(for: sidebar.window)
        #expect(sidebar.headerRedrawCount == redraws)
        #expect(try await !offersSave(sidebar))
        saver.didDeleteCopy(of: id)
        #expect(try await offersSave(sidebar))
        saver.didWriteCopy(of: id)
        #expect(try await !offersSave(sidebar))
        sidebar.manager.workspaceGroups[0].ignoresSavedCopy = true
        #expect(try await offersSave(sidebar))
    }

    @Test(.exclusiveAppContext, .timeLimit(.minutes(2)), arguments: [true, false])
    func headerMenuSavesTheGroup(usesAppKitList: Bool) async throws {
        let app = try #require(AppDelegate.shared)
        let controller = app.savedWorkspaceGroupController
        let sidebar = try WorkspaceGroupSortMenuTests.Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["a"])
        defer { sidebar.tearDown() }
        let id = try #require(sidebar.manager.workspaceGroups.first?.id)
        let menu = try await sidebar.headerMenu()
        let writes = AsyncStream.makeStream(of: UUID.self)
        let didWrite = controller.saver.queue.didWrite
        controller.saver.queue.didWrite = {
            didWrite($0)
            writes.continuation.yield($0)
        }
        defer { controller.saver.queue.didWrite = didWrite }

        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Save Group" }))
        for await written in writes.stream where written == id { break }

        #expect(controller.isSaved(groupId: id, in: sidebar.manager))
        #expect(sidebar.manager.tabs.filter { $0.groupId == id }.count == 2)
        #expect(await controller.saver.queue.delete(id, revision: nil).value == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func fileMenuFollowsTheSelectedGroup() async throws {
        _ = NSApplication.shared
        let previousAppDelegate = AppDelegate.shared
        let app = AppDelegate()
        defer { AppDelegate.shared = previousAppDelegate }
        let (manager, id) = try makeGroup(["A"])
        let windowId = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 320), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmux.main.\(windowId.uuidString)")
        app.registerMainWindow(
            window, windowId: windowId, tabManager: manager, sidebarState: SidebarState(),
            sidebarSelectionState: SidebarSelectionState(), fileExplorerState: FileExplorerState()
        )
        defer {
            app.unregisterMainWindowContextForTesting(windowId: windowId)
            window.close()
        }
        let saver = app.savedWorkspaceGroupController.saver
        /// Whether the menu offers it before and after a change, and whether it hears of the change.
        func offers(during change: () -> Void) -> [Bool] {
            let changes = ObservedChanges()
            let before = withObservationTracking {
                app.canSaveSelectedWorkspaceGroup(preferredWindow: window)
            } onChange: {
                changes.count += 1
            }
            change()
            return [before, app.canSaveSelectedWorkspaceGroup(preferredWindow: window), changes.count > 0]
        }

        manager.selectWorkspace(manager.tabs[0])
        #expect(!app.saveSelectedWorkspaceGroup(preferredWindow: window))
        let member = try workspace("A", in: manager)
        #expect(offers { manager.selectWorkspace(member) } == [false, true, true])
        #expect(offers { saver.didWriteCopy(of: id) } == [true, false, true])
        #expect(!app.saveSelectedWorkspaceGroup(preferredWindow: window))
        // Later writes of the same copy change nothing for the menu.
        #expect(offers { saver.didWriteCopy(of: id) } == [false, false, false])
        #expect(offers { saver.noteOpenGroups() } == [false, false, false])
        #expect(offers { manager.workspaceGroups[0].ignoresSavedCopy = true } == [false, true, true])
        #expect(offers { manager.workspaceGroups[0].ignoresSavedCopy = false } == [true, false, true])
        #expect(offers { saver.didDeleteCopy(of: id) } == [false, true, true])
        #expect(offers { manager.ungroupWorkspaceGroup(groupId: id) } == [true, false, true])
        #expect(offers {
            _ = manager.createWorkspaceGroup(name: "New", childWorkspaceIds: [member.id])
        } == [false, true, true])

        let newId = try #require(manager.workspaceGroups.first?.id)
        let writes = AsyncStream.makeStream(of: UUID.self)
        let didWrite = saver.queue.didWrite
        saver.queue.didWrite = {
            didWrite($0)
            writes.continuation.yield($0)
        }
        #expect(app.saveSelectedWorkspaceGroup(preferredWindow: window))
        for await written in writes.stream where written == newId { break }
        #expect(app.savedWorkspaceGroupController.isSaved(groupId: newId, in: manager))
        #expect(await saver.queue.delete(newId, revision: nil).value == nil)
    }

    @Test func paletteOffersItOnlyForUnsavedGroups() throws {
        let commands = ContentView.commandPaletteSavedWorkspaceGroupContributions()
        let save = try #require(commands.first { $0.commandId == "palette.saveWorkspaceGroup" })
        var context = CommandPaletteContextSnapshot()
        #expect(!save.when(context))
        context.setBool(ContentView.commandPaletteWorkspaceIsInGroupKey, true)
        #expect(!save.when(context))
        context.setBool(ContentView.commandPaletteWorkspaceGroupCanBeSavedKey, true)
        #expect(save.when(context))
        #expect(save.title(context) == "Save Workspace Group")
    }

    // MARK: Fixtures

    private final class ObservedChanges: @unchecked Sendable {
        // Only the main actor changes what is observed, so only it calls back.
        var count = 0
    }

    /// Opens a window with one loose workspace and a group of these workspaces, which has no copy.
    private func makeGroup(_ names: [String], hasDock: Bool = false) throws -> (manager: TabManager, id: UUID) {
        let manager = makeWindow(names)
        let members = Array(manager.tabs.dropFirst())
        if hasDock {
            for member in members {
                let dock = member.requiredDockSplitForTesting
                let pane = try #require(dock.bonsplitController.allPaneIds.first)
                let panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
                dock.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        let id = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
        try #require(manager.tabs.dropFirst().map(\.customTitle) == names)
        return (manager, id)
    }

    private func makeWindow(_ names: [String]) -> TabManager {
        let suiteName = "cmux.saved-group-save-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        manager.windowId = UUID()
        for name in names {
            manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)?.setCustomTitle(name)
        }
        for workspace in manager.tabs {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        host.openManagers.append(manager)
        return manager
    }

    /// Leaves the group open, empty and pinned.
    private func closeLastWorkspace(of id: UUID, in manager: TabManager) throws {
        manager.setWorkspaceGroupPinned(groupId: id, isPinned: true)
        let last = try #require(manager.tabs.first { $0.groupId == id })
        manager.closeWorkspace(last, recordHistory: false)
        #expect(manager.workspaceGroups.first { $0.id == id }?.isEmpty == true)
    }

    /// Writes a copy of the group behind the saver's back, and tells it.
    private func saveCopy(
        of id: UUID, in manager: TabManager, neverOpened: [String] = [],
        _ edit: (inout SavedSidebarGroup) -> Void = { _ in }
    ) async throws {
        let group = try #require(manager.workspaceGroups.first { $0.id == id })
        let members = manager.tabs.filter { $0.groupId == id }
        let waiting = try neverOpened.map { name in
            var workspace = try #require(members.first).sessionSnapshot(includeScrollback: false)
            workspace.workspaceId = UUID()
            workspace.stableId = UUID()
            workspace.customTitle = name
            return workspace
        }
        var snapshot = StubSavedWorkspaceGroupHost().windowShell(for: manager, keepingFrame: false)
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: group, members: members, keeping: waiting, resumeIndexes: .cached(restorableAgentIndex: .empty)
        )
        var copy = SavedSidebarGroup(
            id: id, name: "Earlier", workspaceCount: members.count + waiting.count,
            savedAt: Date(timeIntervalSince1970: 0), closedItsWindow: false, snapshot: snapshot
        )
        edit(&copy)
        try await store.save(copy)
        controller.saver.didWriteCopy(of: id)
    }

    private func session() -> AppSessionSnapshot {
        AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion,
            createdAt: 1,
            windows: host.openManagers.map { manager in
                // Another host, because this one counts and interrupts saves.
                var window = StubSavedWorkspaceGroupHost().windowShell(for: manager, keepingFrame: true)
                window.windowId = manager.windowId
                window.tabManager = manager.sessionSnapshot(includeScrollback: false)
                return window
            }
        )
    }

    private func autosave() async {
        controller.saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
    }

    private func saveError(_ id: UUID, in manager: TabManager) async -> SavedWorkspaceGroupError? {
        do {
            _ = try await controller.save(groupId: id, in: manager)
            return nil
        } catch {
            return error as? SavedWorkspaceGroupError
        }
    }

    private func offersSave(_ sidebar: WorkspaceGroupSortMenuTests.Sidebar) async throws -> Bool {
        try await sidebar.headerMenu().items.contains { $0.title == "Save Group" }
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

    private func workspace(_ name: String, in manager: TabManager) throws -> Workspace {
        try #require(manager.tabs.first { $0.customTitle == name })
    }

    private func savedNames(_ id: UUID) async throws -> [String?] {
        try await store.load(id: id).snapshot.tabManager.workspaces.map(\.customTitle)
    }

    /// The first terminal of the copy's first workspace.
    private func savedTerminal(_ id: UUID) async throws -> SessionTerminalPanelSnapshot? {
        try await store.load(id: id).snapshot.tabManager.workspaces.first?.panels.first?.terminal
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    private func bytes(_ id: UUID) -> Data? { try? Data(contentsOf: file(id)) }

    /// Puts a file with these contents where the group's copy belongs.
    private func writeCopy(_ contents: String, of id: UUID) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file(id))
        controller.saver.didWriteCopy(of: id)
    }

    /// Saves the group as the menus do.
    private func messages(saving id: UUID, in manager: TabManager) async -> [SavedWorkspaceGroupMessage] {
        let prompts = MessageRecorder()
        await SavedWorkspaceGroupSaveFlow(controller: controller, prompts: prompts)
            .run(groupId: id, in: manager, window: nil)
        return prompts.messages
    }
}
