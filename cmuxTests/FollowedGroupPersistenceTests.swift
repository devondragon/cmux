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

    /// A saved copy as a dmux without following reads it, with the checks of its store.
    private struct OlderCopy: Decodable {
        struct Contents: Decodable {
            struct Window: Decodable {
                struct Member: Decodable {
                    var customTitle: String?
                    var processTitle: String
                    var groupId: UUID?
                }

                var workspaces: [Member]
                var workspaceGroups: [OlderGroup]?
            }

            var tabManager: Window
        }

        var formatVersion: Int
        var id: UUID
        var name: String
        var workspaceCount: Int
        var savedAt: Date
        var closedItsWindow: Bool
        var snapshot: Contents
    }

    /// A way to bring back a window of an earlier time.
    enum EarlierWindow: CaseIterable, Sendable { case recentlyClosed, previousLaunch, otherInstall }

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

    @Test func anOlderAppReadsASavedCopy() async throws {
        _ = try await controller.save(groupId: groupId, in: manager)
        let file = folder.appendingPathComponent("groups/\(groupId.uuidString).json")
        let data = try Data(contentsOf: file)
        #expect(String(decoding: data, as: UTF8.self).contains(record.hostID))

        let copy = try JSONDecoder().decode(OlderCopy.self, from: data)

        // An older store refuses every other version, and a copy whose contents name another group.
        #expect(copy.formatVersion == 1)
        #expect(copy.id == groupId)
        #expect(copy.snapshot.tabManager.workspaceGroups?.map(\.id) == [groupId])
        #expect(copy.name == "Group")
        #expect(copy.workspaceCount == 3)
        #expect(copy.snapshot.tabManager.workspaces.map(\.customTitle) == ["Header", "a", "b"])
        #expect(copy.snapshot.tabManager.workspaceGroups?.first?.anchorMemberIndex == 0)
    }

    @Test func aCopyWithoutTheKeyOpensAsAnOrdinaryGroup() async throws {
        _ = try await controller.save(groupId: groupId, in: manager)
        let file = folder.appendingPathComponent("groups/\(groupId.uuidString).json")
        var copy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var snapshot = try #require(copy["snapshot"] as? [String: Any])
        var window = try #require(snapshot["tabManager"] as? [String: Any])
        var groups = try #require(window["workspaceGroups"] as? [[String: Any]])
        #expect(groups[0].removeValue(forKey: "follows") != nil)
        window["workspaceGroups"] = groups
        snapshot["tabManager"] = window
        copy["snapshot"] = snapshot
        try JSONSerialization.data(withJSONObject: copy).write(to: file)
        manager.finalizeAllWorkspacesForWindowClose()
        host.openManagers = [Self.makeManager()]

        #expect(try await controller.listings().map(\.followedGroup) == [nil])
        let result = try await controller.open(
            ids: [groupId], destination: .window(host.openManagers[0]), activate: false
        )

        #expect(result.openedGroupIds == [groupId])
        #expect(memberTitles(in: host.openManagers[0]) == ["Header", "a", "b"])
        #expect(follows(in: host.openManagers[0]) == nil)
    }

    @Test func aSavedCopySaysWhatItFollows() async throws {
        _ = try await controller.save(groupId: groupId, in: manager)
        #expect(try await controller.listings().map(\.followedGroup) == [record])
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

    /// The window has an earlier version of a group. Another group may follow the same host group by now, in any
    /// window, and only one may.
    @Test(arguments: EarlierWindow.allCases, [true, false])
    func anEarlierWindowBringsNoSecondFollower(_ earlier: EarlierWindow, isFollowed: Bool) throws {
        let session = session()
        let other = Self.makeManager()
        let member = try #require(other.addWorkspaceIfActive(autoWelcomeIfNeeded: false)).id
        let live = try #require(other.createWorkspaceGroup(name: "Live", childWorkspaceIds: [member]))
        var current = record
        // Only the host and the group count.
        current.name = "Shop"
        current.opened = []
        if !isFollowed { current = FollowedGroup(hostID: record.hostID, groupID: "another", name: "Website") }
        other.setFollowedGroup(groupId: live, current)
        host.openManagers = [other]

        let saver = controller.saver
        let window = switch earlier {
        case .recentlyClosed: saver.preparingToReopenClosedWindow(session.windows[0])
        case .previousLaunch: saver.preparingToRestorePreviousLaunch(session).windows[0]
        case .otherInstall: saver.preparingToRestorePreviousLaunch(saver.preparingToImport(session)).windows[0]
        }

        #expect(window.tabManager.workspaceGroups?.map(\.id) == [groupId])
        #expect(window.tabManager.workspaceGroups?.first?.follows == (isFollowed ? nil : record))
        #expect(window.tabManager.workspaces.count == 4)
        #expect(other.workspaceGroups.first?.follows == current)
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
