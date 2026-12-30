import AppKit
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

/// Answers the Delete Group question and records it, and the messages, without showing them.
@MainActor
private final class DeletePrompts: SavedWorkspaceGroupPrompting {
    struct Question: Equatable {
        let name: String
        let memberCount: Int
        let deletesSavedCopy: Bool
        var remoteNote: String?
    }

    /// Runs while the question is up. The number counts questions from 1.
    var answer: (Int) -> Bool = { _ in true }
    private(set) var questions: [Question] = []
    private(set) var messages: [SavedWorkspaceGroupMessage] = []

    func confirmDeleteGroup(name: String, memberCount: Int, deletesSavedCopy: Bool, remoteNote: String?) -> Bool {
        questions.append(Question(
            name: name, memberCount: memberCount, deletesSavedCopy: deletesSavedCopy, remoteNote: remoteNote
        ))
        return answer(questions.count)
    }

    func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool {
        Issue.record("Delete Group does not ask this")
        return false
    }

    func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool {
        Issue.record("Delete Group does not ask this")
        return false
    }

    func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async { messages.append(message) }
}

/// Delete Group, which also deletes the group's saved copy.
@MainActor
@Suite(.serialized, .exclusiveAppContext, .cleansRecentlyClosed)
final class SavedWorkspaceGroupDeleteTests {
    enum Shape: CaseIterable, Sendable { case onlyAHeader, withMembers, pinnedAndEmpty }

    enum CopyState: CaseIterable, Sendable { case none, ignored }

    enum Holder: CaseIterable, Sendable { case firstSave, laterSave }

    private static let copyLeftText = "The workspaces are closed, but the saved copy wasn't deleted. To delete it, choose File > Open Saved Workspace Group, select the group, and click Delete."

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-delete-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let prompts = DeletePrompts()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let controller: SavedWorkspaceGroupController

    private var saver: SavedWorkspaceGroupSaver { controller.saver }

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
        controller = SavedWorkspaceGroupController(store: store, host: host)
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A saved group

    @Test(arguments: Shape.allCases)
    func deletingASavedGroupAlwaysAsks(_ shape: Shape) async throws {
        let (manager, id) = try await makeSavedGroup(shape == .withMembers ? ["A", "B", "C"] : ["A"])
        if shape == .pinnedAndEmpty { try closeLastWorkspace(of: id, in: manager) }

        try await deleteGroup(id, in: manager)

        #expect(prompts.questions == [
            .init(name: "Group", memberCount: shape == .withMembers ? 2 : 0, deletesSavedCopy: true),
        ])
        #expect(prompts.messages.isEmpty)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(bytes(id) == nil)
        #expect(saver.groupsInProgress.isEmpty)
    }

    @Test func deletesWorkspacesAndCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let (a, b) = (try workspace("A", in: manager).id, try workspace("B", in: manager).id)
        let other = try await addSavedGroup(["C"], to: manager)
        let confirmation = try confirmation(id, in: manager)
        let recordsBefore = ClosedItemHistoryStore.shared.menuSnapshot().totalItemCount

        let deletion = try controller.deleteGroup(confirmed: confirmation, in: manager)

        #expect(deletion.closedCount == 2)
        #expect(manager.tabs.compactMap(\.customTitle) == ["C"])
        #expect(manager.workspaceGroups.map(\.id) == [other])
        // Nothing may save the group before its copy is gone.
        #expect(saver.groupsInProgress == [id])
        #expect(await deletion.copyDeletion?.value == nil)
        #expect(saver.groupsInProgress.isEmpty)
        #expect(bytes(id) == nil)
        #expect(!saver.savedIds.contains(id))
        #expect(try await controller.listings().map(\.id) == [other])
        #expect(Set(takeClosedWorkspaceIds(after: recordsBefore)) == [a, b])
    }

    /// The window gets a new workspace instead of closing, as before.
    @Test func onlyGroupOfAWindowLeavesTheWindowOpen() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        manager.closeWorkspace(manager.tabs[0], recordHistory: false)
        try #require(manager.tabs.allSatisfy { $0.groupId == id })

        try await deleteGroup(id, in: manager)
        await autosave()

        #expect(manager.tabs.count == 1)
        #expect(manager.tabs.allSatisfy { $0.groupId == nil && $0.customTitle == nil })
        #expect(host.openManagers.count == 1)
        #expect(bytes(id) == nil)
    }

    @Test func cancelDeletesNothing() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let (tabs, before) = (manager.tabs.map(\.id), bytes(id))
        prompts.answer = { _ in false }

        try await deleteGroup(id, in: manager)

        #expect(prompts.questions.count == 1)
        #expect(manager.tabs.map(\.id) == tabs)
        #expect(manager.workspaceGroups.map(\.id) == [id])
        #expect(before != nil && bytes(id) == before)
        #expect(controller.isSaved(groupId: id, in: manager))
        #expect(saver.queue.lastWorkNumbers(for: [id]) == [nil])
        #expect(saver.groupsInProgress.isEmpty)
    }

    @Test func copyThatCannotBeDeletedStaysListedWithAMessage() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        try setFolderMode(0o500)
        let rest = SavedWorkspaceGroupDeleteFlow(controller: controller, prompts: prompts)
            .run(confirmation: try confirmation(id, in: manager), in: manager, window: nil)
        // After the deletion failed and before the closing date is written.
        host.whileListingManagers = { [self] in try? setFolderMode(0o700) }
        await rest?.value

        #expect(prompts.messages.map(\.title) == ["A saved group wasn't deleted"])
        // The system's reason comes last.
        let text = try #require(prompts.messages.first?.text)
        #expect(text.hasPrefix(Self.copyLeftText + "\n\n"))
        #expect(text.count > Self.copyLeftText.count + 2)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
        let listing = try #require(try await controller.listings().first)
        #expect(listing.id == id)
        #expect(listing.workspaces.map(\.name) == ["A", "B"])
        #expect(listing.savedAt.timeIntervalSinceNow > -60)
        #expect(!controller.openGroupIds().contains(id))
        #expect(saver.groupsInProgress.isEmpty)
    }

    /// For the CLI and the iPhone app. The closing is done at once, and only the app says that the copy is left.
    @Test(arguments: [false, true])
    func deletesWithoutAskingForAClient(copyCannotBeDeleted: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        if copyCannotBeDeleted { try setFolderMode(0o500) }

        let (closedCount, rest) = try SavedWorkspaceGroupDeleteFlow(controller: controller, prompts: prompts)
            .runWithoutAsking(confirmation: try confirmation(id, in: manager), in: manager, window: nil)
        #expect(closedCount == 2)
        #expect(manager.workspaceGroups.isEmpty)
        await rest?.value
        try setFolderMode(0o700)

        #expect(prompts.questions.isEmpty)
        #expect(prompts.messages.map(\.title) == (copyCannotBeDeleted ? ["A saved group wasn't deleted"] : []))
        #expect((bytes(id) != nil) == copyCannotBeDeleted)
    }

    /// A copy that something else deleted is as good as deleted.
    @Test func copyThatIsAlreadyGoneNeedsNoMessage() async throws {
        let (manager, id) = try await makeSavedGroup(["A"])
        try FileManager.default.removeItem(at: file(id))

        try await deleteGroup(id, in: manager)

        #expect(prompts.messages.isEmpty)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(!saver.savedIds.contains(id))
    }

    // MARK: A group that is not saved

    @Test(arguments: Shape.allCases, CopyState.allCases)
    func unsavedGroupIsUnchanged(shape: Shape, copy: CopyState) async throws {
        let manager = makeWindow()
        let id = try addGroup(shape == .withMembers ? ["A", "B", "C"] : ["A"], to: manager)
        if copy == .ignored {
            try await saveCopy(of: id, in: manager)
            manager.workspaceGroups[0].ignoresSavedCopy = true
        }
        if shape == .pinnedAndEmpty { try closeLastWorkspace(of: id, in: manager) }
        let before = bytes(id)

        try await deleteGroup(id, in: manager)

        // As before: only a header closes without a question.
        #expect(prompts.questions == (shape == .onlyAHeader ? [] : [
            .init(name: "Group", memberCount: shape == .withMembers ? 2 : 0, deletesSavedCopy: false),
        ]))
        #expect(prompts.messages.isEmpty)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
        #expect((before == nil) == (copy == .none))
        #expect(bytes(id) == before)
        #expect(saver.queue.lastWorkNumbers(for: [id]) == [nil])
        #expect(saver.groupsInProgress.isEmpty)
    }

    // MARK: Changes behind the question

    @Test(arguments: [false, true])
    func groupThatIsSavedBehindTheQuestionIsAskedAboutAgain(confirmsAgain: Bool) async throws {
        let manager = makeWindow()
        let id = try addGroup(["A", "B"], to: manager)
        let late = try addWorkspaces(["Late"], to: manager)[0]
        try await writeCopy(of: id, in: manager)
        prompts.answer = { [self] number in
            guard number == 1 else { return confirmsAgain }
            manager.addWorkspaceToGroup(workspaceId: late.id, groupId: id)
            saver.didWriteCopy(of: id)
            return true
        }

        try await deleteGroup(id, in: manager)

        #expect(prompts.questions == [
            .init(name: "Group", memberCount: 1, deletesSavedCopy: false),
            .init(name: "Group", memberCount: 2, deletesSavedCopy: true),
        ])
        #expect(manager.workspaceGroups.map(\.id) == (confirmsAgain ? [] : [id]))
        #expect(manager.tabs.count == (confirmsAgain ? 1 : 4))
        #expect((bytes(id) == nil) == confirmsAgain)
    }

    @Test func workspaceThatJoinsBehindTheQuestionStaysOpen() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let late = try addWorkspaces(["Late"], to: manager)[0]
        prompts.answer = { _ in
            manager.addWorkspaceToGroup(workspaceId: late.id, groupId: id)
            return true
        }

        try await deleteGroup(id, in: manager)

        #expect(prompts.questions.count == 1)
        #expect(manager.tabs.compactMap(\.customTitle) == ["Late"])
        #expect(manager.workspaceGroups.isEmpty)
        #expect(bytes(id) == nil)
    }

    /// The CLI can ungroup the group. The confirmed workspaces still close, as before.
    @Test(arguments: [false, true])
    func copyKeptBecauseTheGroupEndedBehindTheQuestionIsMentioned(copyIsGoneToo: Bool) async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        prompts.answer = { [self] _ in
            manager.ungroupWorkspaceGroup(groupId: id)
            if copyIsGoneToo { try? FileManager.default.removeItem(at: file(id)) }
            return true
        }

        try await deleteGroup(id, in: manager)
        await finish()

        #expect(prompts.questions.map(\.deletesSavedCopy) == [true])
        #expect(manager.tabs.count == 1)
        #expect(prompts.messages == (copyIsGoneToo ? [] : [
            SavedWorkspaceGroupMessage(title: "A saved group wasn't deleted", text: Self.copyLeftText),
        ]))
        #expect((bytes(id) == nil) == copyIsGoneToo)
    }

    /// The CLI can close the window. Its workspaces are then only in the copy.
    @Test func groupWhoseWindowClosesBehindTheQuestionKeepsItsCopy() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        var history: [SessionWindowSnapshot?] = []
        prompts.answer = { [self] _ in
            close(manager) { history.append($0) }
            return true
        }

        try await deleteGroup(id, in: manager)
        await finish()

        #expect(prompts.messages.isEmpty)
        #expect(try await store.load(id: id).workspaceCount == 2)
        #expect(history.map { $0?.tabManager.workspaces.count } == [1])
    }

    // MARK: Other work on the group

    @Test(arguments: Holder.allCases)
    func groupThatIsBeingSavedIsNotDeleted(_ holder: Holder) async throws {
        let manager = makeWindow()
        let id = try addGroup(["A", "B"], to: manager)
        if holder == .laterSave { try await saveCopy(of: id, in: manager) }
        let tabs = manager.tabs.map(\.id)
        host.whileSaving = { [self] in try? await deleteGroup(id, in: manager) }

        _ = try await controller.save(groupId: id, in: manager)
        await host.saveInterruption?.value

        #expect(prompts.messages == [SavedWorkspaceGroupMessage(
            title: "The group wasn't deleted",
            text: "The group is being saved, opened, closed or deleted right now. Try again in a moment."
        )])
        #expect(manager.tabs.map(\.id) == tabs)
        #expect(controller.isSaved(groupId: id, in: manager))
        #expect(saver.groupsInProgress.isEmpty)
        #expect(bytes(id) != nil)
    }

    /// One save is on its way before, and the window closes and the session is saved meanwhile.
    @Test func noSaveBringsTheCopyBack() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        try workspace("A", in: manager).setCustomTitle("Renamed")
        saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)
        #expect(saver.queue.pendingIds == [id])

        let rest = SavedWorkspaceGroupDeleteFlow(controller: controller, prompts: prompts)
            .run(confirmation: try confirmation(id, in: manager), in: manager, window: nil)
        saver.sessionWasCaptured(session(), source: .quit, hasFreshAgents: true)
        var history: [SessionWindowSnapshot?] = []
        close(manager) { history.append($0) }
        await rest?.value
        await finish()

        #expect(prompts.messages.isEmpty)
        #expect(bytes(id) == nil)
        #expect(history.map { $0?.tabManager.workspaces.count } == [1])
        #expect(history.first??.tabManager.workspaceGroups == nil)
    }

    /// The picker deletes only the copy, so the group is still in the window
    /// that closes. Recently Closed is then the only place for it.
    @Test func windowThatClosesDuringAPickerDeleteGoesToHistoryWhole() async throws {
        let (manager, id) = try await makeSavedGroup(["A", "B"])
        let release = try await holdStore()
        let deletion = Task { try await controller.delete(id: id) }
        while !saver.queue.pendingIds.contains(id) { await Task.yield() }

        var history: [SessionWindowSnapshot?] = []
        close(manager) { history.append($0) }
        #expect(history.isEmpty)
        release()
        try await deletion.value
        await finish()

        #expect(bytes(id) == nil)
        #expect(history.map { $0?.tabManager.workspaces.count } == [3])
        #expect(history.first??.tabManager.workspaceGroups?.map(\.id) == [id])
    }

    // MARK: The list

    /// Something else is saved each time the list is read.
    @Test func listEndsAlthoughTheWorkNeverDoes() async throws {
        let (_, id) = try await makeSavedGroup(["A"])
        var count = 0
        func addWork() {
            count += 1
            saver.queue.markClosed(id, at: Date(timeIntervalSince1970: 0))
            host.whileListingManagers = addWork
        }
        host.whileListingManagers = addWork

        #expect(try await controller.listings().map(\.id) == [id])

        #expect(count > 1)
        host.whileListingManagers = nil
        await finish()
    }

    // MARK: The dialog

    /// Return must not delete a copy, because that can't be undone.
    @Test(arguments: [
        ("", "Its saved copy is deleted too. You can't undo that."),
        ("Close it?", "Close it?\n\nIts saved copy is deleted too. You can't undo that."),
    ])
    func dialogWarnsAboutTheCopy(text: String, expected: String) throws {
        // As Delete Group builds it.
        let alert = NSAlert()
        alert.informativeText = text
        let delete = alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        delete.keyEquivalent = "\r"
        alert.window.defaultButtonCell = delete.cell as? NSButtonCell
        alert.window.initialFirstResponder = delete

        alert.warnThatSavedCopyIsDeleted()

        #expect(alert.informativeText == expected)
        #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
        #expect(alert.window.defaultButtonCell == nil)
        #expect(alert.window.initialFirstResponder === alert.buttons[1])
    }

    /// The dialog as Delete Group shows it. Without a copy it is the one from before.
    @Test(arguments: [false, true], [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn])
    func shownDialogProtectsOnlyACopy(deletesSavedCopy: Bool, answer: NSApplication.ModalResponse) throws {
        var shown: NSAlert?
        let confirmed = confirmDeleteWorkspaceGroup(
            groupName: "Tribe", memberCount: 1, deletesSavedCopy: deletesSavedCopy
        ) {
            shown = $0
            return answer
        }

        let alert = try #require(shown)
        #expect(confirmed == (answer == .alertFirstButtonReturn))
        #expect(alert.messageText == "Delete this group?")
        let question = "Delete the group \u{201C}Tribe\u{201D} and close its workspace?"
        #expect(alert.informativeText == (
            deletesSavedCopy ? question + "\n\nIts saved copy is deleted too. You can't undo that." : question
        ))
        #expect(alert.buttons.map(\.title) == ["Delete", "Cancel"])
        #expect(alert.buttons.map(\.keyEquivalent) == [deletesSavedCopy ? "" : "\r", "\u{1b}"])
        #expect((alert.window.defaultButtonCell == nil) == deletesSavedCopy)
        #expect(alert.window.initialFirstResponder === alert.buttons[deletesSavedCopy ? 1 : 0])
    }

    /// What goes on on another Mac comes between the question and the warning about the copy.
    @Test(arguments: [false, true], [0, 3])
    func shownDialogSaysWhatKeepsRunning(deletesSavedCopy: Bool, memberCount: Int) throws {
        var shown: NSAlert?
        _ = confirmDeleteWorkspaceGroup(
            groupName: "Website", memberCount: memberCount, deletesSavedCopy: deletesSavedCopy,
            remoteNote: "The remote workspaces keep running on Studio."
        ) {
            shown = $0
            return .alertSecondButtonReturn
        }

        let parts = try #require(shown).informativeText.components(separatedBy: "\n\n")
        let question = "Delete the group \u{201C}Website\u{201D} and close its 3 workspaces?"
        #expect(parts == (memberCount == 0 ? [] : [question]) + ["The remote workspaces keep running on Studio."]
            + (deletesSavedCopy ? ["Its saved copy is deleted too. You can't undo that."] : []))
    }

    /// A group with only a header that is not saved closes without a question, so this needs no dialog.
    @Test(.timeLimit(.minutes(2)), arguments: [true, false])
    func headerMenuDeletesTheGroup(usesAppKitList: Bool) async throws {
        let recordsBefore = ClosedItemHistoryStore.shared.menuSnapshot().totalItemCount
        let sidebar = try WorkspaceGroupSortMenuTests.Sidebar(usesAppKitList: usesAppKitList, memberTitles: [])
        defer { sidebar.tearDown() }
        try #require(sidebar.manager.workspaceGroups.count == 1)
        let member = try #require(sidebar.manager.tabs.first { $0.groupId != nil }).id
        let menu = try await sidebar.headerMenu()

        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Delete Group" }))

        #expect(sidebar.manager.workspaceGroups.isEmpty)
        #expect(!sidebar.manager.tabs.contains { $0.id == member })
        #expect(takeClosedWorkspaceIds(after: recordsBefore) == [member])
    }

    // MARK: Fixtures

    /// Deletes the group as its menu does.
    private func deleteGroup(_ id: UUID, in manager: TabManager) async throws {
        await SavedWorkspaceGroupDeleteFlow(controller: controller, prompts: prompts)
            .run(confirmation: try confirmation(id, in: manager), in: manager, window: nil)?.value
    }

    private func confirmation(_ id: UUID, in manager: TabManager) throws -> WorkspaceGroupDeletionConfirmation {
        try #require(manager.workspaceGrouping.deletionConfirmation(groupId: id))
    }

    /// Takes the workspaces that this test added out of Recently Closed.
    private func takeClosedWorkspaceIds(after count: Int) -> [UUID] {
        var ids: [UUID] = []
        while ClosedItemHistoryStore.shared.menuSnapshot().totalItemCount > count,
              let item = ClosedItemHistoryStore.shared.menuSnapshot().items.first,
              let removed = ClosedItemHistoryStore.shared.removeRecord(id: item.id) {
            if case .workspace(let entry) = removed.record.entry { ids.append(entry.workspaceId) }
        }
        return ids
    }

    /// Opens a window with one loose workspace and a group that has a copy.
    private func makeSavedGroup(_ names: [String]) async throws -> (TabManager, UUID) {
        let manager = makeWindow()
        return (manager, try await addSavedGroup(names, to: manager))
    }

    private func addSavedGroup(_ names: [String], to manager: TabManager) async throws -> UUID {
        let id = try addGroup(names, to: manager)
        try await saveCopy(of: id, in: manager)
        return id
    }

    private func addGroup(_ names: [String], to manager: TabManager) throws -> UUID {
        let members = try addWorkspaces(names, to: manager)
        return try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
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

    private func makeWindow() -> TabManager {
        let suiteName = "cmux.saved-group-delete-tests.\(UUID().uuidString)"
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

    /// Leaves the group open, empty and pinned.
    private func closeLastWorkspace(of id: UUID, in manager: TabManager) throws {
        manager.setWorkspaceGroupPinned(groupId: id, isPinned: true)
        let last = try #require(manager.tabs.first { $0.groupId == id })
        manager.closeWorkspace(last, recordHistory: false)
        try #require(manager.workspaceGroups.first { $0.id == id }?.isEmpty == true)
    }

    private func saveCopy(of id: UUID, in manager: TabManager) async throws {
        try await writeCopy(of: id, in: manager)
        saver.didWriteCopy(of: id)
    }

    /// Writes a copy that the app does not know about yet.
    private func writeCopy(of id: UUID, in manager: TabManager) async throws {
        let group = try #require(manager.workspaceGroups.first { $0.id == id })
        let members = manager.tabs.filter { $0.groupId == id }
        // Another host, because this one counts and interrupts saves.
        var snapshot = StubSavedWorkspaceGroupHost().windowShell(for: manager, keepingFrame: false)
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: group, members: members, keeping: [], resumeIndexes: .cached(restorableAgentIndex: .empty)
        )
        try await store.save(SavedSidebarGroup(
            id: id, name: group.name, workspaceCount: members.count, savedAt: Date(timeIntervalSince1970: 0),
            closedItsWindow: false, snapshot: snapshot
        ))
    }

    /// Closes the window as the app does: capture, save, then finalize.
    private func close(_ manager: TabManager, recordHistory: @escaping @MainActor (SessionWindowSnapshot?) -> Void) {
        saver.windowWillClose(
            snapshot(of: manager), manager: manager, agentIndex: .empty, recordHistory: recordHistory
        )
        manager.finalizeAllWorkspacesForWindowClose()
        host.openManagers.removeAll { $0 === manager }
    }

    private func snapshot(of manager: TabManager) -> SessionWindowSnapshot {
        var window = StubSavedWorkspaceGroupHost().windowShell(for: manager, keepingFrame: true)
        window.windowId = manager.windowId
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        return window
    }

    private func session() -> AppSessionSnapshot {
        AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1, windows: host.openManagers.map(snapshot)
        )
    }

    private func autosave() async {
        saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)
        await finish()
    }

    private func finish() async {
        #expect(await saver.queue.waitForAll(within: .seconds(30)))
    }

    /// Keeps the store busy until the returned function is called.
    private func holdStore() async throws -> () -> Void {
        let gate = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let store = store
        Task.detached {
            _ = try? await store.update(id: UUID()) { _ in
                continuation.finish()
                gate.wait()
                return nil
            }
        }
        for await _ in started {}
        return { gate.signal() }
    }

    private func workspace(_ name: String, in manager: TabManager) throws -> Workspace {
        try #require(manager.tabs.first { $0.customTitle == name })
    }

    private func setFolderMode(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    private func bytes(_ id: UUID) -> Data? { try? Data(contentsOf: file(id)) }
}
