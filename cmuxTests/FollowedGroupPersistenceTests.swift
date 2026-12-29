import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The record of a followed group through the session, saved copies and Recently Closed.
@MainActor
@Suite(.serialized)
final class FollowedGroupPersistenceTests {
    /// The group's values as a dmux without following reads them.
    private struct OlderGroup: Decodable {
        var id: UUID
        var name: String
        var isCollapsed: Bool
        var anchorWorkspaceId: UUID?
        var anchorMemberIndex: Int?
        var keepsSortedByName: Bool?
    }

    private struct OlderWindow: Decodable {
        var workspaceGroups: [OlderGroup]?
    }

    enum RecordChange: CaseIterable, Sendable {
        case name, icon, header, order, opened, dismissed, stopped
    }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-followed-group-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let controller: SavedWorkspaceGroupController
    private let manager: TabManager
    private let groupId: UUID
    private let record = FollowedGroup(
        hostID: String(repeating: "ab", count: 32), groupID: "remote-group", name: "Website",
        icon: "globe", header: "w1", order: ["w1", "w3", "w2"], opened: ["w1", "w2", "w3"], dismissed: ["w4", "w5"]
    )

    /// A window with "Above" and the followed group "Header", "a" and "b".
    init() throws {
        store = SavedWorkspaceGroupStore(directory: folder.appendingPathComponent("groups", isDirectory: true))
        controller = SavedWorkspaceGroupController(store: store, host: host)
        manager = Self.makeManager()
        try #require(manager.tabs.first).setCustomTitle("Above")
        let members = try ["Header", "a", "b"].map { [manager] title in
            try #require(manager.addWorkspaceIfActive(
                title: title, placementOverride: .end, autoWelcomeIfNeeded: false
            )).id
        }
        groupId = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members))
        for workspace in manager.tabs {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        host.openManagers = [manager]
        manager.setFollowedGroup(groupId: groupId, record)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Session

    @Test func theRecordSurvivesARelaunch() throws {
        #expect(follows(in: manager) == record)
        let restored = Self.makeManager()
        restored.restoreSessionSnapshot(try JSONDecoder().decode(
            SessionTabManagerSnapshot.self, from: JSONEncoder().encode(manager.sessionSnapshot(includeScrollback: false))
        ))
        #expect(follows(in: restored) == record)
        #expect(memberTitles(in: restored) == ["Header", "a", "b"])
    }

    @Test func anEmptyPinnedGroupKeepsTheRecord() {
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        for workspace in manager.tabs.filter({ $0.groupId == groupId }) {
            manager.closeWorkspace(workspace, recordHistory: false)
        }
        #expect(manager.workspaceGroups.first?.isEmpty == true)
        let restored = Self.makeManager()
        restored.restoreSessionSnapshot(manager.sessionSnapshot(includeScrollback: false))
        #expect(restored.workspaceGroups.first?.isEmpty == true)
        #expect(follows(in: restored) == record)
    }

    @Test func aSessionWithoutTheKeyGivesAnOrdinaryGroup() throws {
        let group = try #require(manager.sessionSnapshot(includeScrollback: false).workspaceGroups?.first)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(group)) as? [String: Any])
        #expect(fields.removeValue(forKey: "follows") != nil)

        let older = try JSONDecoder().decode(
            SessionWorkspaceGroupSnapshot.self, from: JSONSerialization.data(withJSONObject: fields)
        )

        #expect(older.id == groupId)
        #expect(older.follows == nil)
    }

    @Test func anOlderAppReadsTheGroup() throws {
        let data = try JSONEncoder().encode(manager.sessionSnapshot(includeScrollback: false))
        #expect(String(decoding: data, as: UTF8.self).contains(record.hostID))

        let group = try #require(try JSONDecoder().decode(OlderWindow.self, from: data).workspaceGroups?.first)

        #expect(group.id == groupId)
        #expect(group.name == "Group")
        #expect(group.anchorMemberIndex == 0)
    }

    @Test func ungroupingLeavesNoRecord() throws {
        manager.ungroupWorkspaceGroup(groupId: groupId)
        let data = try JSONEncoder().encode(manager.sessionSnapshot(includeScrollback: false))
        #expect(manager.workspaceGroups.isEmpty)
        #expect(!String(decoding: data, as: UTF8.self).contains(record.hostID))

        // The same workspaces in a new group follow nothing.
        let members = manager.tabs.dropFirst().map(\.id)
        let again = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: Array(members)))
        #expect(manager.workspaceGroups.map(\.id) == [again])
        #expect(manager.workspaceGroups.first?.follows == nil)
    }

    @Test(arguments: RecordChange.allCases)
    func autosaveNoticesAChangeOfOnlyTheRecord(_ change: RecordChange) {
        let before = manager.sessionAutosaveFingerprint()
        manager.setFollowedGroup(groupId: groupId, record)
        #expect(manager.sessionAutosaveFingerprint() == before)

        manager.setFollowedGroup(groupId: groupId, changed(by: change))

        #expect(manager.sessionAutosaveFingerprint() != before)
    }

    // MARK: Saved copies

    @Test(arguments: [false, true])
    func theRecordSurvivesASavedCopy(opensInANewWindow: Bool) async throws {
        _ = try await controller.save(groupId: groupId, in: manager)
        let copy = try await store.load(id: groupId).snapshot.tabManager
        let saved = try #require(copy.workspaceGroups?.first)
        #expect(saved.follows == record)

        let window = Self.makeManager()
        if opensInANewWindow {
            window.restoreSessionSnapshot(copy)
        } else {
            window.restoreSavedGroup(
                saved, workspaces: copy.workspaces, selecting: nil,
                excludingStableIdentities: [], excludingWorkspaceIds: []
            )
        }

        #expect(follows(in: window) == record)
        #expect(memberTitles(in: window) == ["Header", "a", "b"])
    }

    @Test func automaticSaveStoresAChangeOfOnlyTheRecord() async throws {
        _ = try await controller.save(groupId: groupId, in: manager)

        manager.setFollowedGroup(groupId: groupId, changed(by: .dismissed))
        await autosave()

        let saved = try await store.load(id: groupId).snapshot.tabManager.workspaceGroups?.first
        #expect(saved?.follows == changed(by: .dismissed))
    }

    /// Two equal sets can list their elements in another order, which must not look like a change.
    @Test func automaticSaveSkipsAnEqualRecord() async throws {
        let ids = (0..<50).map { "workspace-\($0)" }
        var busy = record
        busy.dismissed = Set(ids)
        manager.setFollowedGroup(groupId: groupId, busy)
        _ = try await controller.save(groupId: groupId, in: manager)
        await autosave()
        let savedAt = try await store.load(id: groupId).savedAt

        var roomy = Set<String>(minimumCapacity: 4096)
        for id in ids.reversed() { roomy.insert(id) }
        try #require(Array(roomy) != Array(busy.dismissed))
        busy.dismissed = roomy
        manager.workspaceGroups[0].follows = busy
        await autosave()

        #expect(try await store.load(id: groupId).savedAt == savedAt)
    }

    // MARK: Recently Closed

    @Test func theRecordComesBackFromRecentlyClosed() throws {
        let file = folder.appendingPathComponent("closed.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let closed = ClosedItemHistoryStore(fileURL: file, loadPersisted: false, persistsRecordsSynchronously: true)
        closed.push(.window(ClosedWindowHistoryEntry(snapshot: session().windows[0])))
        manager.finalizeAllWorkspacesForWindowClose()
        host.openManagers = []

        let window = Self.makeManager()
        let reopened = ClosedItemHistoryStore(fileURL: file, loadsPersistedRecordsSynchronously: true)
            .restoreFirstRestorable { entry in
                guard case .window(let entry) = entry else { return false }
                window.restoreSessionSnapshot(
                    controller.saver.preparingToReopenClosedWindow(entry.snapshot).tabManager
                )
                return true
            }

        #expect(reopened)
        #expect(follows(in: window) == record)
        #expect(memberTitles(in: window) == ["Header", "a", "b"])
    }

    // MARK: The window's own methods

    @Test func theWindowArrangesMembersAndHandsOverTheHeader() throws {
        let (header, a, b) = (try member("Header"), try member("a"), try member("b"))

        manager.arrangeMembers(groupId: groupId, order: [b, a])
        #expect(memberTitles(in: manager) == ["Header", "b", "a"])

        #expect(manager.handOverHeader(from: header))
        #expect(manager.workspaceGroups.first?.anchorWorkspaceId == b)
        #expect(follows(in: manager) == record)
    }

    // MARK: Helpers

    private static func makeManager() -> TabManager {
        let suiteName = "cmux.followed-group-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            workspaceCustomizationStore: WorkspaceCustomizationStore(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        manager.windowId = UUID()
        return manager
    }

    private func follows(in manager: TabManager) -> FollowedGroup? {
        manager.workspaceGroups.first { $0.id == groupId }?.follows
    }

    private func memberTitles(in manager: TabManager) -> [String] {
        manager.tabs.filter { $0.groupId == groupId }.map(\.title)
    }

    private func member(_ title: String) throws -> UUID {
        try #require(manager.tabs.first { $0.title == title }).id
    }

    private func changed(by change: RecordChange) -> FollowedGroup? {
        var record = record
        switch change {
        case .name: record.name = "Site"
        case .icon: record.icon = nil
        case .header: record.header = "w2"
        case .order: record.order = ["w1", "w2", "w3"]
        case .opened: record.opened.remove("w3")
        case .dismissed: record.dismissed.insert("w3")
        case .stopped: return nil
        }
        return record
    }

    private func session() -> AppSessionSnapshot {
        var window = host.windowShell(for: manager, keepingFrame: true)
        window.windowId = manager.windowId
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        return AppSessionSnapshot(version: SessionSnapshotSchema.currentVersion, createdAt: 1, windows: [window])
    }

    private func autosave() async {
        controller.saver.sessionWasCaptured(session(), source: .automatic, hasFreshAgents: true)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
    }
}
