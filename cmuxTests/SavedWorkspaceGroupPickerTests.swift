import AppKit
import CmuxCommandPalette
import CmuxFoundation
import CmuxSettings
import CmuxWorkspaces
import Foundation
import SwiftUI
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Stands in for the app delegate. Its windows are plain tab managers.
@MainActor
private final class StubSavedWorkspaceGroupPickerHost: SavedWorkspaceGroupHosting {
    var managers: [TabManager] = []
    /// Runs while a close looks for agents, so before anything is saved.
    var whileLoadingIndexes: (() async -> Void)?
    /// The hook records that a fresh look for agents finds.
    var agentIndex = RestorableAgentSessionIndex.empty
    /// The look for agents took too long, so `agentIndex` is what was known before.
    var lookupTimesOut = false
    var refusesWindows = false
    private(set) var openedWindows: [SessionWindowSnapshot] = []
    private(set) var activated: [TabManager] = []
    /// How often the managers were listed.
    private(set) var listCount = 0

    func addManager() -> TabManager {
        let suiteName = "cmux.saved-group-picker-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        managers.append(manager)
        return manager
    }

    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        await whileLoadingIndexes?()
        if lookupTimesOut { return ProcessDetectedResumeIndexes.cached(restorableAgentIndex: agentIndex) }
        return ProcessDetectedResumeIndexes(restorableAgentIndex: agentIndex, surfaceResumeBindingIndex: .empty)
    }

    func canCloseWindow(owning manager: TabManager) -> Bool { managers.count > 1 }

    func closeWindow(owning manager: TabManager) -> Bool {
        manager.finalizeAllWorkspacesForWindowClose()
        managers.removeAll { $0 === manager }
        return true
    }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        SessionWindowSnapshot(
            windowId: UUID(),
            frame: nil,
            display: nil,
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: 240)
        )
    }

    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async -> AppSessionSnapshot? {
        AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion,
            createdAt: 1,
            windows: managers.map { manager in
                var window = windowShell(for: manager, keepingFrame: false)
                window.tabManager = manager.sessionSnapshot(includeScrollback: false)
                return window
            }
        )
    }

    func liveManagers() -> [TabManager] {
        listCount += 1
        return managers
    }

    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])? {
        if refusesWindows { return nil }
        openedWindows.append(snapshot)
        let manager = addManager()
        let panelIds = manager.restoreSessionSnapshot(
            snapshot.tabManager,
            remapClosedPanelHistory: false,
            excludingStableIdentities: [],
            excludingWorkspaceIds: [],
            deferBrowserPanels: true
        )
        return (manager, panelIds)
    }

    func activate(_ manager: TabManager) { activated.append(manager) }
}

/// A list selects what is clicked only in the key window, and a test app that
/// is not in front has none.
private final class KeyTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// Answers dialogs without showing them.
@MainActor
private final class StubSavedWorkspaceGroupPrompts: SavedWorkspaceGroupPrompting {
    /// Every model retains its prompts, so the host outlives it, as the app
    /// delegate does. A closed picker can still reload for a moment.
    var host: StubSavedWorkspaceGroupPickerHost?
    var confirmsDelete = true
    /// Runs while a delete dialog is open. The number counts dialogs from 1.
    var whileConfirmingDelete: (Int) async -> Void = { _ in }
    /// Answers a close dialog. The number counts dialogs from 1.
    var answerClose: (Int) async -> Bool = { _ in true }
    private(set) var closeReviews: [SavedWorkspaceGroupCloseReview] = []
    private(set) var deletedRows: [[SavedWorkspaceGroupPickerRow]] = []
    private(set) var messages: [SavedWorkspaceGroupMessage] = []

    func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool {
        closeReviews.append(review)
        return await answerClose(closeReviews.count)
    }

    func confirmDeleteGroup(name: String, memberCount: Int, deletesSavedCopy: Bool) -> Bool {
        Issue.record("The picker does not ask this")
        return false
    }

    func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool {
        deletedRows.append(rows)
        await whileConfirmingDelete(deletedRows.count)
        return confirmsDelete
    }

    func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async {
        messages.append(message)
    }
}

@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupPickerTests {
    private static let day: TimeInterval = 86_400
    /// Tuesday, December 22, 2026, 12:00 UTC.
    private nonisolated static let now = Date(timeIntervalSince1970: 1_797_940_800)

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-picker-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupPickerHost()
    private let prompts = StubSavedWorkspaceGroupPrompts()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let controller: SavedWorkspaceGroupController

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
        controller = SavedWorkspaceGroupController(store: store, host: host)
        prompts.host = host
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Listing

    @Test func newestReadableGroupStartsSelected() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1, workspaces: 2)
        let damaged = try damagedFile(daysAgo: 0)
        let model = makeModel()

        await model.reload()

        #expect(model.rows.map(\.id) == [damaged, newer, older])
        #expect(model.rows.map(\.name) == [nil, "Newer", "Older"])
        #expect(model.rows.map(\.isReadable) == [false, true, true])
        #expect(model.rows.map(\.workspaceCount) == [nil, 2, 1])
        #expect(model.selection == [newer])
        #expect(model.canOpen)
        #expect(model.canDelete)
        #expect(model.loadError == nil)
    }

    @Test func emptyFolderShowsNoGroups() async {
        let model = makeModel()
        #expect(!model.hasLoaded)

        await model.reload()

        #expect(model.hasLoaded)
        #expect(model.rows.isEmpty)
        #expect(model.loadError == nil)
        #expect(model.selection.isEmpty)
        #expect(!model.canOpen)
        #expect(!model.canDelete)
    }

    @Test func unreadableFolderShowsTheErrorInsteadOfNoGroups() async throws {
        _ = try await save("Group", daysAgo: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        let model = makeModel()

        await model.reload()

        #expect(model.hasLoaded)
        #expect(model.rows.isEmpty)
        #expect(model.loadError?.isEmpty == false)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await model.reload()
        #expect(model.loadError == nil)
        #expect(model.rows.map(\.name) == ["Group"])
    }

    @Test func reloadKeepsASelectionThatStillExists() async throws {
        let older = try await save("Older", daysAgo: 3)
        _ = try await save("Newer", daysAgo: 1)
        let model = makeModel()
        await model.reload()
        model.selection = [older]

        await model.reload()
        #expect(model.selection == [older])
    }

    @Test func everyReloadReadsTheDateTimeZoneAndLocale() async throws {
        let savedAt = Date(timeIntervalSince1970: 1_797_972_300) // December 22, 2026, 20:45 GMT
        _ = try await save("Group", savedAt: savedAt)
        var now = savedAt.addingTimeInterval(60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var locale = Locale(identifier: "en_US")
        let model = SavedWorkspaceGroupPickerModel(
            controller: controller, prompts: prompts, now: { now }, calendar: { calendar }, locale: { locale }
        )
        func closedText() async -> String? {
            await model.reload()
            return model.rows.first?.closedText?.replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(await closedText() == "Closed today at 8:45 PM")

        now = savedAt.addingTimeInterval(24 * 60 * 60)
        #expect(await closedText() == "Closed yesterday at 8:45 PM")

        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(await closedText() == "Closed yesterday at 3:45 PM")

        locale = Locale(identifier: "en_GB")
        #expect(await closedText() == "Closed yesterday at 15:45")
    }

    @Test func groupsStartCollapsedAndStayExpandedThroughAReload() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1)
        let model = makeModel()
        await model.reload()
        #expect(model.expandedGroups.isEmpty)
        model.expandedGroups = [older, newer]

        try await store.delete(id: newer)
        let newest = try await save("Newest", daysAgo: 0)
        await model.reload()

        #expect(model.rows.map(\.id) == [newest, older])
        #expect(model.expandedGroups == [older])
        #expect(model.selection == [newest])
    }

    // MARK: Open groups

    @Test func openGroupsAreMarkedAndLast() async throws {
        let openOld = try await save("Open old", daysAgo: 4)
        let closedOld = try await save("Closed old", daysAgo: 3)
        let openNew = try await save("Open new", daysAgo: 2)
        let closedNew = try await save("Closed new", daysAgo: 1)
        _ = try await openWindow(openOld)
        let ignoring = try await openWindow(openNew)
        // It is open too, although the copy is not of this version.
        ignoring.workspaceGroups[0].ignoresSavedCopy = true
        let model = makeModel()

        await model.reload()

        #expect(model.rows.map(\.id) == [closedNew, closedOld, openNew, openOld])
        #expect(model.rows.map(\.isOpen) == [false, false, true, true])
        #expect(model.rows.map { SavedWorkspaceGroupPickerRowView(row: $0).stateText?.hasPrefix("Closed ") } == [
            true, true, false, false,
        ])
        #expect(model.rows.suffix(2).map { SavedWorkspaceGroupPickerRowView(row: $0).stateText } == ["Open", "Open"])
        #expect(controller.openGroupIds() == [openOld, openNew])
    }

    @Test func newestClosedGroupIsSelected() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1)
        let model = makeModel()
        _ = try await openWindow(newer)
        await model.reload()
        #expect(model.selection == [older])

        // With no closed group, the newest open one is.
        _ = try await openWindow(older)
        model.selection = []
        await model.reload()
        #expect(model.rows.map(\.id) == [newer, older])
        #expect(model.selection == [newer])
    }

    /// The date is still being written when the list is asked for.
    @Test func groupThatJustClosedIsListedWithThatDate() async throws {
        let id = try await save("Group", daysAgo: 5)
        let window = try await openWindow(id)
        window.ungroupWorkspaceGroup(groupId: id)

        let listing = try #require(try await controller.listings().first)

        #expect(listing.savedAt.timeIntervalSinceNow > -60)
        #expect(listing.revision == (await store.revision(of: id)))
        #expect(controller.saver.queue.pendingIds.isEmpty)
    }

    /// The folder is being read when the group ends. Its copy then gets a new date and revision.
    @Test(.timeLimit(.minutes(1)))
    func groupThatEndsDuringTheReadingIsDeletedWithOneQuestion() async throws {
        let id = try await save("Group", daysAgo: 1)
        let window = try await openWindow(id)
        let model = makeModel()
        let release = try await holdStore()
        let count = host.listCount
        let reload = Task { await model.reload() }
        while host.listCount == count { await Task.yield() }
        window.ungroupWorkspaceGroup(groupId: id)
        release()
        await reload.value
        #expect(model.rows.map(\.isOpen) == [false])
        #expect(model.selection == [id])

        await model.deleteSelection()

        #expect(prompts.deletedRows.map { $0.map(\.id) } == [[id]])
        #expect(await !store.contains(id: id))
        #expect(prompts.messages.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func choosingAnOpenGroupSwitchesToIt(inCurrentWindow: Bool, ignoresCopy: Bool) async throws {
        let id = try await save("Group", daysAgo: 1, workspaces: 2)
        let window = try await openWindow(id)
        window.workspaceGroups[0].ignoresSavedCopy = ignoresCopy
        let loose = try #require(window.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
        window.selectWorkspace(loose)
        let current = makeWindow(workspaces: 1)
        let (windows, tabs) = (host.openedWindows.count, window.tabs.map(\.id))
        let model = makeModel()
        await model.reload()
        #expect(model.rows.map(\.isOpen) == [true])
        #expect(model.canOpen)

        await model.open(in: inCurrentWindow ? .window(current) : .newWindow)

        #expect(host.openedWindows.count == windows)
        #expect(current.tabs.count == 1 && current.workspaceGroups.isEmpty)
        #expect(window.tabs.map(\.id) == tabs)
        #expect(window.selectedWorkspace?.groupId == id)
        #expect(host.activated.last === window)
        #expect(prompts.messages.isEmpty)
    }

    @Test func openAndClosedTogether() async throws {
        let open = try await save("Open", daysAgo: 1)
        let closed = try await save("Closed", daysAgo: 2)
        let window = try await openWindow(open)
        let current = makeWindow(workspaces: 1)
        let tabs = window.tabs.map(\.id)
        let model = makeModel()
        await model.reload()
        model.selection = [open, closed]

        await model.open(in: .window(current))

        #expect(window.tabs.map(\.id) == tabs)
        #expect(current.workspaceGroups.map(\.id) == [closed])
        #expect(prompts.messages.isEmpty)
        await model.reload()
        #expect(model.rows.map(\.isOpen) == [true, true])
    }

    // MARK: Opening

    @Test func severalGroupsOpenInListOrder() async throws {
        let oldest = try await save("Oldest", daysAgo: 5)
        let middle = try await save("Middle", daysAgo: 3)
        let newest = try await save("Newest", daysAgo: 1)
        let model = makeModel()
        var finished = 0
        model.onOpened = { finished += 1 }
        await model.reload()
        model.selection = [oldest, newest, middle]

        await model.open(in: .newWindow)

        #expect(host.openedWindows.count == 1)
        #expect(host.openedWindows.first?.tabManager.workspaceGroups?.map(\.id) == [newest, middle, oldest])
        #expect(finished == 1)
        #expect(prompts.messages.isEmpty)
        #expect(try await controller.listings().map(\.id) == [newest, middle, oldest])
    }

    @Test func groupOpensInTheChosenWindow() async throws {
        let id = try await save("Group", daysAgo: 1)
        let window = host.addManager()
        let model = makeModel()
        await model.reload()

        await model.open(in: .window(window))

        #expect(host.openedWindows.isEmpty)
        #expect(window.workspaceGroups.map(\.id) == [id])
    }

    @Test func unreadableGroupCanBeDeletedButNotOpened() async throws {
        let readable = try await save("Group", daysAgo: 1)
        let damaged = try damagedFile(daysAgo: 0)
        let model = makeModel()
        await model.reload()

        for selection in [[damaged], [damaged, readable]] as [Set<UUID>] {
            model.selection = selection
            #expect(!model.canOpen)
            #expect(model.canDelete)
            await model.open(in: .newWindow)
            #expect(host.openedWindows.isEmpty)
        }

        model.selection = [damaged]
        await model.deleteSelection()
        #expect(model.rows.map(\.id) == [readable])
    }

    @Test func failedOpenKeepsThePickerOpenAndReloads() async throws {
        let id = try await save("Group", daysAgo: 1)
        let other = try await save("Other", daysAgo: 2)
        let model = makeModel()
        var finished = 0
        model.onOpened = { finished += 1 }
        await model.reload()
        try await store.delete(id: id)

        await model.open(in: .newWindow)

        #expect(finished == 0)
        #expect(prompts.messages.count == 1)
        #expect(model.rows.map(\.id) == [other])
        #expect(!model.isBusy)
    }

    @Test func groupWhoseWorkspacesAreOpenOnTheirOwnIsExplained() async throws {
        let id = try await save("Group", daysAgo: 1)
        let model = makeModel()
        await model.reload()
        let copy = try await store.load(id: id)
        await model.open(in: .newWindow)
        let window = try #require(host.managers.last)
        window.ungroupWorkspaceGroup(groupId: id)
        try await store.save(copy)
        await model.reload()

        await model.open(in: .newWindow)

        #expect(host.openedWindows.count == 1)
        #expect(prompts.messages.map(\.title) == ["\"Group\" didn't open"])
        #expect(try await controller.listings().map(\.id) == [id])
    }

    /// An empty saved group has no workspaces that could be open somewhere else.
    @Test func emptyGroupThatDoesNotOpenIsExplained() async throws {
        let id = try await save("Group", daysAgo: 1)
        var copy = try await store.load(id: id)
        copy.snapshot.tabManager.workspaces = []
        copy.workspaceCount = 0
        try await store.save(copy)
        host.refusesWindows = true
        let model = makeModel()
        await model.reload()

        await model.open(in: .newWindow)

        let message = try #require(prompts.messages.first)
        #expect(message.title == "\"Group\" didn't open")
        #expect(!message.text.contains("already open"))
        #expect(message.text.contains("still saved"))
        #expect(try await controller.listings().map(\.id) == [id])
    }

    /// The other group's missing workspaces do not explain it.
    @Test func groupWithoutMissingWorkspacesIsNamedBesideOneThatHasSome() async throws {
        _ = try await save("Full", daysAgo: 1)
        let empty = try await save("Empty", daysAgo: 2)
        var copy = try await store.load(id: empty)
        copy.snapshot.tabManager.workspaces = []
        copy.workspaceCount = 0
        try await store.save(copy)
        host.refusesWindows = true
        let model = makeModel()
        await model.reload()
        model.selection = Set(model.rows.map(\.id))

        await model.open(in: .newWindow)

        let message = try #require(prompts.messages.first)
        #expect(message.title == "Some workspaces didn't open")
        #expect(message.text.contains("\"Empty\" didn't open. It is still saved."))
        #expect(!message.text.contains("\"Full\""))
    }

    // MARK: Open result message

    @Test func openResultNeedsNoMessageWhenEverythingOpened() {
        let (first, second) = (UUID(), UUID())
        let names = [(id: first, name: "One"), (id: second, name: "Two")]
        #expect(SavedWorkspaceGroupMessage(
            openResult: .init(
                openedGroupIds: [first, second], missingWorkspaceTitles: [], groupIdsWithMissingWorkspaces: [],
                openOutsideGroupIds: []
            ),
            requested: names
        ) == nil)
    }

    @Test func openResultNamesOnlyTheGroupsThatDidNotOpen() throws {
        let (first, second) = (UUID(), UUID())
        let names = [(id: first, name: "One"), (id: second, name: "Two")]
        let one = try #require(SavedWorkspaceGroupMessage(
            openResult: .init(
                openedGroupIds: [first], missingWorkspaceTitles: [], groupIdsWithMissingWorkspaces: [],
                openOutsideGroupIds: [second]
            ),
            requested: names
        ))
        #expect(one.title == "\"Two\" didn't open")
        #expect(one.text.contains("\"Two\" are already open outside the group"))
        #expect(!one.text.contains("One"))

        let both = try #require(SavedWorkspaceGroupMessage(
            openResult: .init(
                openedGroupIds: [], missingWorkspaceTitles: [], groupIdsWithMissingWorkspaces: [],
                openOutsideGroupIds: [second]
            ),
            requested: names
        ))
        #expect(both.title == "Some saved groups didn't open")
        #expect(both.text.contains("\"One\" didn't open. It is still saved."))
        #expect(both.text.contains("\"Two\" are already open outside the group"))
    }

    @Test func openResultNamesEverythingThatDidNotOpenInOneMessage() throws {
        let (first, second, third) = (UUID(), UUID(), UUID())
        let message = try #require(SavedWorkspaceGroupMessage(
            openResult: .init(
                openedGroupIds: [first], missingWorkspaceTitles: ["API", "Docs"],
                groupIdsWithMissingWorkspaces: [third], openOutsideGroupIds: [second]
            ),
            requested: [(id: first, name: "One"), (id: second, name: "Two"), (id: third, name: "Three")]
        ))
        #expect(message.title == "Some workspaces didn't open")
        #expect(message.text.contains("• API\n• Docs"))
        #expect(message.text.contains("\"Two\""))
        #expect(!message.text.contains("One"))
        #expect(!message.text.contains("Three"))
    }

    // MARK: Deleting

    @Test func deleteReloadsTheList() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1)
        let model = makeModel()
        await model.reload()

        prompts.confirmsDelete = false
        await model.deleteSelection()
        #expect(model.rows.map(\.id) == [newer, older])

        prompts.confirmsDelete = true
        // Already gone is as good as deleted.
        try await store.delete(id: newer)
        await model.deleteSelection()
        #expect(prompts.deletedRows.map { $0.map(\.id) } == [[newer], [newer]])
        #expect(model.rows.map(\.id) == [older])
        #expect(model.selection == [older])
        #expect(prompts.messages.isEmpty)
    }

    /// Reopening and closing a group replaces its file under the same id.
    @Test(arguments: [false, true])
    func aCopyReplacedSinceItWasListedNeedsAnotherConfirmation(confirmsAgain: Bool) async throws {
        let id = try await save("Old", daysAgo: 3)
        let other = try await save("Other", daysAgo: 4)
        let model = makeModel()
        await model.reload()
        model.selection = [id, other]
        prompts.whileConfirmingDelete = { [self] dialog in
            if dialog == 1 {
                guard var copy = try? await store.load(id: id) else { return }
                copy.name = "New"
                try? await store.save(copy)
            } else {
                prompts.confirmsDelete = confirmsAgain
            }
        }

        await model.deleteSelection()

        #expect(prompts.deletedRows.map { $0.map(\.name) } == [["Old", "Other"], ["New"]])
        #expect(prompts.messages.isEmpty)
        #expect(try await store.list().map(\.name) == (confirmsAgain ? [] : ["New"]))
        #expect(model.rows.map(\.name) == (confirmsAgain ? [] : ["New"]))
        #expect(!model.isBusy)
    }

    /// An automatic save behind the question must not cause a second one.
    @Test func deletingAnOpenGroupInThePickerKeepsItOpen() async throws {
        let id = try await save("Group", daysAgo: 1)
        let window = try await openWindow(id)
        let member = try #require(window.tabs.first { $0.groupId == id })
        let tabs = window.tabs.map(\.id)
        let model = makeModel()
        await model.reload()
        let listed = await store.revision(of: id)
        prompts.whileConfirmingDelete = { [self] _ in
            member.setCustomTitle("Renamed")
            await autosave()
            #expect(await store.revision(of: id) != listed)
        }

        await model.deleteSelection()

        #expect(prompts.deletedRows.map { $0.map(\.isOpen) } == [[true]])
        #expect(prompts.messages.isEmpty)
        #expect(model.rows.isEmpty)
        #expect(window.tabs.map(\.id) == tabs)
        #expect(window.workspaceGroups.map(\.id) == [id])
        #expect(!controller.isSaved(groupId: id, in: window))

        member.setCustomTitle("Renamed again")
        await autosave()
        #expect(await !store.contains(id: id))
        // It can be saved again.
        _ = try await controller.save(groupId: id, in: window)
        #expect(controller.isSaved(groupId: id, in: window))
    }

    /// Its copy can then be the only place that has its workspaces.
    @Test(arguments: [false, true])
    func openGroupThatClosesBehindTheQuestionIsAskedAboutAgain(confirmsAgain: Bool) async throws {
        let id = try await save("Group", daysAgo: 1)
        let window = try await openWindow(id)
        let model = makeModel()
        await model.reload()
        prompts.whileConfirmingDelete = { [self] dialog in
            if dialog == 1 {
                closeWindow(window)
            } else {
                prompts.confirmsDelete = confirmsAgain
            }
        }

        await model.deleteSelection()

        #expect(prompts.deletedRows.map { $0.map(\.isOpen) } == [[true], [false]])
        #expect(prompts.messages.isEmpty)
        #expect(await store.contains(id: id) == !confirmsAgain)
        #expect(model.rows.map(\.isOpen) == (confirmsAgain ? [] : [false]))
    }

    /// The open version is another one, so the listed copy is what the question was about.
    @Test func copyOfAGroupThatIgnoresItKeepsItsRevision() async throws {
        let id = try await save("Group", daysAgo: 1)
        let window = try await openWindow(id)
        window.workspaceGroups[0].ignoresSavedCopy = true
        let model = makeModel()
        await model.reload()
        prompts.whileConfirmingDelete = { [self] dialog in
            guard dialog == 1, var copy = try? await store.load(id: id) else { return }
            copy.name = "New"
            try? await store.save(copy)
        }

        await model.deleteSelection()

        #expect(prompts.deletedRows.map { $0.map(\.name) } == [["Group"], ["New"]])
        #expect(await !store.contains(id: id))
        #expect(window.workspaceGroups.map(\.id) == [id])
    }

    @Test func deleteDialogSaysWhatStaysOpen() {
        func row(isOpen: Bool) -> SavedWorkspaceGroupPickerRow {
            .init(id: UUID(), name: "Group", workspaces: [], closedText: nil, isOpen: isOpen)
        }
        let dialogs = SavedWorkspaceGroupDialogs()
        let closedText = "You can't undo this. Workspaces that are open stay open."
        let openText = "You can't undo this. Groups that are open stay open and are no longer saved."
        #expect(dialogs.deleteDetails(for: [row(isOpen: false)]) == closedText)
        #expect(dialogs.deleteDetails(for: [row(isOpen: true)]) == openText)
        #expect(dialogs.deleteDetails(for: [row(isOpen: false), row(isOpen: true)]) == openText)
    }

    // MARK: Closing

    @Test func idleGroupClosesWithoutADialog() async throws {
        let (manager, groupId, _) = try makeOpenGroup()

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.isEmpty)
        #expect(prompts.messages.isEmpty)
        #expect(manager.tabs.count == 1)
        #expect(try await controller.listings().map(\.id) == [groupId])
    }

    /// A resumed Claude session reports `unknown` to the app and `idle` in its hook
    /// record. The record is newer than the app's cached index, which has no entry for it.
    @Test(arguments: [false, true], [nil, .idle, .running] as [AgentHibernationLifecycleState?])
    func resumedAgentAtItsPromptClosesWithoutADialog(
        inDock: Bool, record: AgentHibernationLifecycleState?
    ) async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        let panelId: UUID
        if inDock {
            let dock = workspace.requiredDockSplitForTesting
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        } else {
            panelId = try #require(workspace.focusedPanelId)
        }
        track("claude_code", in: workspace, panelId: panelId, inDock: inDock)
        if let record {
            host.agentIndex = try claudeIndex(record, workspaceId: workspace.id, panelId: panelId)
            #expect(host.agentIndex.lifecycle(workspaceId: workspace.id, panelId: panelId) == record)
        }
        #expect(SharedLiveAgentIndex.shared.index?.lifecycle(workspaceId: workspace.id, panelId: panelId) == nil)

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.map { $0.busy.map(\.panelId) } == (record == .idle ? [] : [[panelId]]))
        #expect(prompts.messages.isEmpty)
        #expect(manager.tabs.count == 1)
        #expect(try await controller.listings().map(\.id) == [groupId])
    }

    enum OtherEvidence: CaseIterable, Sendable { case lookupTimedOut, otherAgent, otherProcess }

    /// An idle record counts only when a fresh look ties it to the agent that runs now.
    @Test(arguments: [false, true], OtherEvidence.allCases)
    func anIdleRecordOfAnotherSessionDoesNotCloseTheGroup(
        inDock: Bool, evidence: OtherEvidence
    ) async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        var panelId = try #require(workspace.focusedPanelId)
        if inDock {
            let dock = workspace.requiredDockSplitForTesting
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        }
        host.lookupTimesOut = evidence == .lookupTimedOut
        host.agentIndex = try claudeIndex(.idle, workspaceId: workspace.id, panelId: panelId)
        track(
            evidence == .otherAgent ? "codex.new-session" : "claude_code",
            pid: evidence == .lookupTimedOut ? getpid() : getppid(),
            in: workspace, panelId: panelId, inDock: inDock
        )
        prompts.answerClose = { _ in false }

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.map { $0.busy.map(\.panelId) } == [[panelId]])
        #expect(manager.tabs.count == 2)
        #expect(try await controller.listings().isEmpty)
    }

    /// Reports an agent that has not had a turn yet, as its hooks do.
    private func track(
        _ key: String, pid: pid_t = getpid(), in workspace: Workspace, panelId: UUID, inDock: Bool
    ) {
        let statusKey = key.split(separator: ".").first.map(String.init) ?? key
        if inDock {
            let dock = workspace.requiredDockSplitForTesting
            dock.recordAgentPID(key: key, pid: pid, panelId: panelId)
            dock.setAgentLifecycle(key: statusKey, panelId: panelId, lifecycle: .unknown)
            dock.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        } else {
            workspace.recordAgentPID(key: key, pid: pid, panelId: panelId, refreshPorts: false)
            workspace.setAgentLifecycle(key: statusKey, panelId: panelId, lifecycle: .unknown)
            workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        }
    }

    @Test func busyGroupStaysOpenWhenTheDialogIsCanceled() async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        try startWork(in: workspace)
        prompts.answerClose = { _ in false }

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.count == 1)
        #expect(prompts.messages.isEmpty)
        #expect(manager.tabs.count == 2)
        #expect(try await controller.listings().isEmpty)
    }

    @Test func workThatStartsBehindTheDialogIsShownBeforeClosing() async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        try startWork(in: workspace)
        let late = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
        prompts.answerClose = { number in
            guard number == 1 else { return true }
            manager.addWorkspaceToGroup(workspaceId: late.id, groupId: groupId)
            try? self.startWork(in: late)
            return true
        }

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.map { $0.busy.map(\.workspaceId) } == [
            [workspace.id], [workspace.id, late.id],
        ])
        #expect(manager.workspaceGroups.isEmpty)
        #expect(try await controller.listings().map(\.workspaceCount) == [2])
    }

    @Test func secondCloseDoesNothingWhileTheFirstRuns() async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        try startWork(in: workspace)
        let flow = makeCloseFlow()
        // Once behind the dialog and once during the save.
        prompts.answerClose = { _ in
            await flow.run(groupId: groupId, in: manager, window: nil)
            return true
        }
        host.whileLoadingIndexes = { await flow.run(groupId: groupId, in: manager, window: nil) }

        await flow.run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.count == 1)
        #expect(prompts.messages.isEmpty)
        #expect(try await controller.listings().count == 1)
    }

    /// Confirming would lead nowhere, because the group can't be saved at all.
    @Test func groupThatCannotBeSavedIsExplainedWithoutADialog() async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        workspace.cloudVMBinding = WorkspaceCloudVMBinding(vmID: "saved-group-test", isBase: false)

        await makeCloseFlow().run(groupId: groupId, in: manager, window: nil)

        #expect(prompts.closeReviews.isEmpty)
        #expect(prompts.messages.map(\.title) == ["The group didn't close"])
        #expect(manager.tabs.count == 2)
    }

    @Test func failedCloseIsExplained() async throws {
        let (manager, _, _) = try makeOpenGroup()
        await makeCloseFlow().run(groupId: UUID(), in: manager, window: nil)
        #expect(prompts.messages.count == 1)
        #expect(manager.tabs.count == 2)
    }

    @Test func closeDialogListsTabsByWorkspace() {
        let (api, web) = (UUID(), UUID())
        let review = SavedWorkspaceGroupCloseReview(
            groupId: UUID(), groupName: "Tribe", workspaceCount: 3,
            busy: [
                .init(workspaceId: api, panelId: UUID(), workspaceTitle: "API", tabTitle: "Claude Code"),
                .init(workspaceId: web, panelId: UUID(), workspaceTitle: "Web", tabTitle: "Web"),
                .init(workspaceId: api, panelId: UUID(), workspaceTitle: "API", tabTitle: "make run"),
            ],
            unsavable: [.init(workspaceId: UUID(), title: "Build box")]
        )
        let alert = SavedWorkspaceGroupDialogs().closeAlert(for: review)
        #expect(alert.messageText == "Close and save \"Tribe\"?")
        #expect(alert.buttons.map(\.title) == ["Close and Save", "Cancel"])
        #expect(alert.buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"])
        #expect(SavedWorkspaceGroupDialogs().closeDetails(for: review) == """
        These will stop:
        • API: Claude Code, make run
        • Web

        These will close without being saved:
        • Build box
        """)
    }

    // MARK: Window

    @Test func pickerWindowWorksFromTheKeyboard() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: nil).value
        let window = try #require(picker.window)
        defer { window.close() }
        #expect(window.title == "Open Saved Workspace Group")
        #expect(picker.model?.selection == [newer])
        #expect(await eventually { window.firstResponder is NSTableView })

        try press("\u{F701}", keyCode: 125, in: window)
        #expect(await eventually { picker.model?.selection == [older] })

        // Asking again brings the same window forward with a current list.
        let newest = try await save("Newest", daysAgo: 0)
        await picker.show(target: nil).value
        #expect(picker.window === window)
        #expect(picker.model?.rows.map(\.id) == [newest, newer, older])
        #expect(picker.model?.selection == [older])

        try press("\r", keyCode: 36, in: window)
        #expect(await eventually { picker.window == nil })
        #expect(host.openedWindows.map { $0.tabManager.workspaceGroups?.map(\.id) } == [[older]])

        await picker.show(target: nil).value
        let second = try #require(picker.window)
        try press("\u{1b}", keyCode: 53, in: second)
        #expect(await eventually { picker.window == nil })
        #expect(host.openedWindows.count == 1)
    }

    @Test func groupsExpandFromTheKeyboardWithoutSelectingWorkspaces() async throws {
        let older = try await save("Older", daysAgo: 3, workspaces: 3)
        let damaged = try damagedFile(daysAgo: 2)
        let newer = try await save("Newer", daysAgo: 1, workspaces: 2)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: nil).value
        let window = try #require(picker.window)
        defer { window.close() }
        #expect(await eventually { window.firstResponder is NSOutlineView })
        let list = try #require(window.firstResponder as? NSOutlineView)
        let (left, right, down) = ("\u{F702}", "\u{F703}", "\u{F701}")
        #expect(await eventually { list.numberOfRows == 3 && picker.model?.selection == [newer] })

        try press(right, keyCode: 124, in: window)
        #expect(await eventually { list.numberOfRows == 5 })
        #expect(picker.model?.selection == [newer])

        // Down skips the workspaces. A file that can't be read does not expand.
        try press(down, keyCode: 125, in: window)
        #expect(await eventually { picker.model?.selection == [damaged] })
        try press(right, keyCode: 124, in: window)
        try press(down, keyCode: 125, in: window)
        #expect(await eventually { picker.model?.selection == [older] })
        #expect(list.numberOfRows == 5)
        try press(right, keyCode: 124, in: window)
        #expect(await eventually { list.numberOfRows == 8 })

        await picker.show(target: nil).value
        #expect(picker.model?.expandedGroups == [newer, older])
        #expect(list.numberOfRows == 8)

        try press(left, keyCode: 123, in: window)
        #expect(await eventually { list.numberOfRows == 5 })
        #expect(picker.model?.selection == [older])
    }

    @Test func onlyGroupsCanBeSelectedAndDeleted() async throws {
        let older = try await save("Older", daysAgo: 3, workspaces: 2)
        let newer = try await save("Newer", daysAgo: 1)
        let model = makeModel()
        await model.reload()
        let window = KeyTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 340), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: SavedWorkspaceGroupPickerRootView(
            model: model, onCancel: {}, currentWindow: { .newWindow }
        ))
        window.contentView = content
        window.orderFront(nil)
        defer { window.close() }
        #expect(await eventually { outline(in: content)?.numberOfRows == 2 })
        let list = try #require(outline(in: content))

        // The triangle of a group that is not selected leaves the selection alone.
        let triangle = list.frameOfOutlineCell(atRow: 1)
        try post(clicks: 1, at: NSPoint(x: triangle.midX, y: triangle.midY), of: list)
        #expect(await eventually { list.numberOfRows == 4 })
        #expect(model.expandedGroups == [older])
        #expect(model.selection == [newer])

        // The rows are now Newer, Older and Older's two workspaces.
        try click(row: 1, of: list)
        #expect(await eventually { model.selection == [older] })
        try click(row: 2, of: list)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.selection == [older])
        #expect(list.selectedRowIndexes == [1])

        list.selectAll(nil)
        #expect(await eventually { model.selection == [newer, older] })
        #expect(list.selectedRowIndexes == [0, 1])
        await model.deleteSelection()
        #expect(prompts.deletedRows.map { $0.map(\.id) } == [[newer, older]])
        #expect(try await controller.listings().isEmpty)
    }

    @Test func returnOpensAnExpandedGroup() async throws {
        _ = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1, workspaces: 2)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: nil).value
        let window = try #require(picker.window)
        defer { window.close() }
        #expect(await eventually { window.firstResponder is NSOutlineView })
        let list = try #require(window.firstResponder as? NSOutlineView)
        try press("\u{F703}", keyCode: 124, in: window)
        #expect(await eventually { list.numberOfRows == 4 })

        try press("\r", keyCode: 36, in: window)

        #expect(await eventually { picker.window == nil })
        #expect(host.openedWindows.map { $0.tabManager.workspaceGroups?.map(\.id) } == [[newer]])
        #expect(host.openedWindows.first?.tabManager.workspaces.count == 2)
    }

    @Test func doubleClickingOpensAGroupButNotAWorkspace() async throws {
        let older = try await save("Older", daysAgo: 3)
        let newer = try await save("Newer", daysAgo: 1)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: nil).value
        let window = try #require(picker.window)
        defer { window.close() }
        #expect(await eventually { window.firstResponder is NSOutlineView })
        let list = try #require(window.firstResponder as? NSOutlineView)
        picker.model?.expandedGroups = [newer]
        #expect(await eventually { list.numberOfRows == 3 })

        try doubleClick(row: 1, of: list)
        // Long enough for a click on a group to open it, as the next one shows.
        try await Task.sleep(for: .seconds(1))
        #expect(host.openedWindows.isEmpty)
        #expect(picker.model?.selection == [newer])

        try doubleClick(row: 2, of: list)
        #expect(await eventually { picker.window == nil })
        #expect(host.openedWindows.map { $0.tabManager.workspaceGroups?.map(\.id) } == [[older]])
    }

    /// The closing times depend on the day, the time zone and the 12 or 24 hour setting.
    @Test(arguments: [
        .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification,
    ] as [Notification.Name])
    func openPickerReloadsWhenItsTimesChange(notification: Notification.Name) async throws {
        let older = try await save("Older", daysAgo: 3)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: nil).value
        defer { picker.window?.close() }
        #expect(picker.model?.rows.map(\.id) == [older])
        let newer = try await save("Newer", daysAgo: 1)

        #expect(await eventually {
            NotificationCenter.default.post(name: notification, object: nil)
            return picker.model?.rows.map(\.id) == [newer, older]
        })
    }

    @Test func currentWindowOpensANewWindowWhenThatWindowHasClosed() async throws {
        let id = try await save("Group", daysAgo: 1)
        let target = makeWindow(workspaces: 1)
        let picker = SavedWorkspaceGroupPickerWindowController(controller: controller, prompts: prompts)
        await picker.show(target: target).value
        defer { picker.window?.close() }
        let model = try #require(picker.model)
        // Another window stays, so this one can go.
        _ = host.addManager()
        #expect(host.closeWindow(owning: target))

        await model.open(in: picker.currentWindow)

        #expect(host.openedWindows.map { $0.tabManager.workspaceGroups?.map(\.id) } == [[id]])
        #expect(!target.workspaceGroups.contains { $0.id == id })
        #expect(prompts.messages.isEmpty)
        #expect(picker.window == nil)
    }

    @Test func dialogAnswersFromItsSheet() async throws {
        let window = makeSheetHost()
        defer { window.close() }
        var answer: Bool?
        Task { answer = await SavedWorkspaceGroupDialogs().confirmClose(busyReview(), in: window) }
        #expect(await eventually { window.attachedSheet != nil })
        window.endSheet(try #require(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        #expect(await eventually { answer == true })
    }

    /// The socket and the CLI can close a window while its sheet is up.
    @Test func dialogIsCanceledWhenItsWindowCloses() async throws {
        let (manager, groupId, workspace) = try makeOpenGroup()
        try startWork(in: workspace)
        let flow = SavedWorkspaceGroupCloseFlow(controller: controller, prompts: SavedWorkspaceGroupDialogs())
        var finished = 0
        for round in 1...2 {
            let window = makeSheetHost()
            Task {
                await flow.run(groupId: groupId, in: manager, window: window)
                finished += 1
            }
            // The second round only gets a sheet if the first one let go of the group.
            #expect(await eventually { window.attachedSheet != nil })
            window.close()
            #expect(await eventually { finished == round })
            #expect(window.attachedSheet == nil)
        }
        #expect(manager.tabs.count == 2)
        #expect(try await controller.listings().isEmpty)
    }

    // MARK: Entries

    /// Settings, the picker and other auxiliary windows can be key while the menu is open.
    @Test func fileMenuChecksTheWindowItActsOn() throws {
        _ = NSApplication.shared
        let previousAppDelegate = AppDelegate.shared
        let app = AppDelegate()
        defer { AppDelegate.shared = previousAppDelegate }
        let (manager, groupId, workspace) = try makeOpenGroup()
        manager.selectWorkspace(workspace)
        let id = UUID()
        let window = makeSheetHost()
        window.identifier = NSUserInterfaceItemIdentifier("cmux.main.\(id.uuidString)")
        app.registerMainWindow(
            window, windowId: id, tabManager: manager, sidebarState: SidebarState(),
            sidebarSelectionState: SidebarSelectionState(), fileExplorerState: FileExplorerState()
        )
        let auxiliary = makeSheetHost()
        defer {
            app.unregisterMainWindowContextForTesting(windowId: id)
            window.close()
            auxiliary.close()
        }

        #expect(app.canCloseAndSaveSelectedWorkspaceGroup(preferredWindow: window))
        #expect(app.canCloseAndSaveSelectedWorkspaceGroup(preferredWindow: auxiliary))

        manager.ungroupWorkspaceGroup(groupId: groupId)
        #expect(!app.canCloseAndSaveSelectedWorkspaceGroup(preferredWindow: auxiliary))
        #expect(!app.closeAndSaveSelectedWorkspaceGroup(preferredWindow: auxiliary))
    }

    @Test func shortcutHasNoDefaultKeyAndIsListedInSettings() throws {
        let action = KeyboardShortcutSettings.Action.openSavedWorkspaceGroup
        let settingsAction = try #require(ShortcutAction(rawValue: action.rawValue))
        #expect(action.defaultShortcut.isUnbound)
        #expect(settingsAction.defaultStroke == nil)
        #expect(settingsAction.group == .workspace)
        #expect(settingsAction.displayName == action.label)
        #expect(ShortcutAction.settingsVisibleActions.contains(settingsAction))
        #expect(KeyboardShortcutSettings.settingsVisibleActions.contains(action))
        #expect(
            ContentView.commandPaletteShortcutAction(forCommandID: "palette.openSavedWorkspaceGroup") == action
        )
    }

    @Test func paletteOffersClosingOnlyInsideAGroup() throws {
        let commands = ContentView.commandPaletteSavedWorkspaceGroupContributions()
        let close = try #require(commands.first { $0.commandId == "palette.closeAndSaveWorkspaceGroup" })
        let open = try #require(commands.first { $0.commandId == "palette.openSavedWorkspaceGroup" })
        var context = CommandPaletteContextSnapshot()
        #expect(!close.when(context))
        #expect(open.when(context))
        context.setBool(ContentView.commandPaletteWorkspaceIsInGroupKey, true)
        #expect(close.when(context))
        #expect(close.title(context) == "Close and Save Workspace Group")
        #expect(open.title(context) == "Open Saved Workspace Group…")
    }

    // MARK: Fixtures

    private func makeModel(now: Date = SavedWorkspaceGroupPickerTests.now) -> SavedWorkspaceGroupPickerModel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return SavedWorkspaceGroupPickerModel(
            controller: controller, prompts: prompts,
            now: { now }, calendar: { calendar }, locale: { Locale(identifier: "en_US") }
        )
    }

    private func makeSheetHost() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 320),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        return window
    }

    private func busyReview() -> SavedWorkspaceGroupCloseReview {
        SavedWorkspaceGroupCloseReview(
            groupId: UUID(), groupName: "Group", workspaceCount: 1,
            busy: [.init(workspaceId: UUID(), panelId: UUID(), workspaceTitle: "API", tabTitle: "make run")],
            unsavable: []
        )
    }

    private func makeCloseFlow() -> SavedWorkspaceGroupCloseFlow {
        SavedWorkspaceGroupCloseFlow(controller: controller, prompts: prompts)
    }

    /// A window with one workspace on its own and one in a group.
    private func makeOpenGroup() throws -> (TabManager, UUID, Workspace) {
        let manager = makeWindow(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: [workspace.id]))
        return (manager, groupId, workspace)
    }

    private func makeWindow(workspaces count: Int) -> TabManager {
        let manager = host.addManager()
        while manager.tabs.count < count {
            manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)
        }
        for workspace in manager.tabs {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        return manager
    }

    /// The index that a hook record with this state gives for a resumed Claude session.
    /// This process stands in for Claude. Such a session has a transcript. The index skips a Claude record without one.
    private func claudeIndex(
        _ lifecycle: AgentHibernationLifecycleState, workspaceId: UUID, panelId: UUID
    ) throws -> RestorableAgentSessionIndex {
        let home = folder.appendingPathComponent("home", isDirectory: true)
        let file = RestorableAgentKind.claude.hookStoreFileURL(homeDirectory: home.path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: home) }
        let identity = try #require(AgentPIDProcessIdentity(pid: getpid()))
        let transcript = home.appendingPathComponent("saved-group-claude.jsonl")
        try Data(#"{"type":"user","sessionId":"saved-group-claude","cwd":"/tmp"}"#.utf8).write(to: transcript)
        let session: [String: Any] = [
            "sessionId": "saved-group-claude",
            "workspaceId": workspaceId.uuidString,
            "surfaceId": panelId.uuidString,
            "cwd": "/tmp",
            "transcriptPath": transcript.path,
            "agentLifecycle": lifecycle.rawValue,
            "pid": Int(getpid()),
            "pidStartSeconds": identity.startSeconds,
            "pidStartMicroseconds": identity.startMicroseconds,
            "updatedAt": Date().timeIntervalSince1970,
            "launchCommand": [
                "launcher": "claude",
                "executablePath": "/usr/local/bin/claude",
                "arguments": ["/usr/local/bin/claude"],
                "workingDirectory": "/tmp",
            ],
        ]
        try JSONSerialization.data(withJSONObject: ["version": 1, "sessions": ["saved-group-claude": session]])
            .write(to: file)
        let index = RestorableAgentSessionIndex.load(
            homeDirectory: home.path,
            fileManager: .default,
            registry: CmuxVaultAgentRegistry(registrations: []),
            detectedSnapshots: [:],
            processArgumentsProvider: { pid in
                pid != Int(getpid()) ? nil : CmuxTopProcessArguments(
                    arguments: ["/usr/local/bin/claude"],
                    environment: [
                        "CMUX_WORKSPACE_ID": workspaceId.uuidString,
                        "CMUX_SURFACE_ID": panelId.uuidString,
                        "CMUX_AGENT_LAUNCH_KIND": "claude",
                    ]
                )
            }
        )
        #expect(index.hasLiveProcess(workspaceId: workspaceId, panelId: panelId))
        return index
    }

    private func startWork(in workspace: Workspace) throws {
        let panelId = try #require(workspace.focusedPanelId)
        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        workspace.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
    }

    private func save(_ name: String, daysAgo: Int, workspaces: Int = 1) async throws -> UUID {
        try await save(
            name, savedAt: Self.now.addingTimeInterval(-Double(daysAgo) * Self.day), workspaces: workspaces
        )
    }

    /// Closes a new group into a saved copy and returns its id.
    private func save(_ name: String, savedAt: Date, workspaces: Int = 1) async throws -> UUID {
        let manager = makeWindow(workspaces: workspaces + 1)
        let groupId = try #require(
            manager.createWorkspaceGroup(name: name, childWorkspaceIds: manager.tabs.dropFirst().map(\.id))
        )
        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)
        host.managers.removeAll { $0 === manager }
        var copy = try await store.load(id: groupId)
        copy.savedAt = savedAt
        try await store.save(copy)
        return groupId
    }

    /// Opens a saved group in a window of its own.
    private func openWindow(_ id: UUID) async throws -> TabManager {
        _ = try await controller.open(ids: [id], destination: .newWindow, activate: false)
        let manager = try #require(host.managers.last)
        try #require(manager.workspaceGroups.map(\.id) == [id])
        manager.windowId = UUID()
        return manager
    }

    private func autosave() async {
        let session = AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1, windows: host.managers.map(snapshot)
        )
        controller.saver.sessionWasCaptured(session, source: .automatic, hasFreshAgents: true)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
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

    /// Closes a window as the app does by hand, which saves its groups.
    private func closeWindow(_ manager: TabManager) {
        controller.saver.windowWillClose(snapshot(of: manager), manager: manager, agentIndex: .empty) { _ in }
        manager.finalizeAllWorkspacesForWindowClose()
        host.managers.removeAll { $0 === manager }
    }

    private func snapshot(of manager: TabManager) -> SessionWindowSnapshot {
        var window = host.windowShell(for: manager, keepingFrame: false)
        window.windowId = manager.windowId
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        return window
    }

    private func damagedFile(daysAgo: Int) throws -> UUID {
        let id = UUID()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(id.uuidString).json")
        try Data("not json".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Self.now.addingTimeInterval(-Double(daysAgo) * Self.day)], ofItemAtPath: file.path
        )
        return id
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    private func outline(in view: NSView) -> NSOutlineView? {
        view as? NSOutlineView ?? view.subviews.lazy.compactMap { self.outline(in: $0) }.first
    }

    /// Presses the mouse on a row, as the list handles it. The list waits for
    /// the release, so that has to be in the queue first.
    private func click(row: Int, of list: NSTableView) throws {
        let rect = list.rect(ofRow: row)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: point, of: list), atStart: false)
        list.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, of: list))
    }

    private func doubleClick(row: Int, of list: NSTableView) throws {
        let rect = list.rect(ofRow: row)
        try post(clicks: 2, at: NSPoint(x: rect.midX, y: rect.midY), of: list)
    }

    /// Sends clicks through the event queue, as the system does.
    private func post(clicks: Int, at point: NSPoint, of list: NSTableView) throws {
        for count in 1...clicks {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(try mouseEvent(type, at: point, of: list, count: count), atStart: false)
            }
        }
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at point: NSPoint, of list: NSTableView, count: Int = 1
    ) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: list.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: list.window?.windowNumber ?? 0, context: nil,
            eventNumber: count, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
        ))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
