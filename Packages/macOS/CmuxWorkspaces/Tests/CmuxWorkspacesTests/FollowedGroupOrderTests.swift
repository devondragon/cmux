import Foundation
import Testing
@testable import CmuxWorkspaces

/// The record of a followed group, and the changes that following makes to its members.
@MainActor
struct FollowedGroupOrderTests {
    private let model = WorkspacesModel<CoordinatorStubTab>()
    private let host: StubGroupHost
    private let groups: WorkspaceGroupCoordinator<CoordinatorStubTab>
    private let groupId = UUID()

    init() {
        host = StubGroupHost(model: model)
        groups = WorkspaceGroupCoordinator(model: model)
        groups.attach(host: host)
    }

    // MARK: Helpers

    /// Lays out "Above", the group with its header "H" and these members, and "Below".
    private func open(_ members: [String], pinned: Set<String> = []) {
        model.tabs = (["Above", "H"] + members + ["Below"]).map { title in
            let tab = CoordinatorStubTab(isPinned: pinned.contains(title))
            tab.title = title
            tab.groupId = ["Above", "Below"].contains(title) ? nil : groupId
            return tab
        }
        model.workspaceGroups = [WorkspaceGroup(
            id: groupId, name: "Group", isCollapsed: false, isPinned: false,
            anchorWorkspaceId: id("H"), customColor: nil, iconSymbol: nil
        )]
    }

    private var titles: [String] { model.tabs.map(\.title) }
    private var group: WorkspaceGroup? { model.workspaceGroups.first { $0.id == groupId } }

    private func id(_ title: String) -> UUID { model.tabs.first { $0.title == title }!.id }

    private func arrange(_ order: [String]) {
        groups.arrangeMembers(groupId: groupId, order: order.map(id))
    }

    private func record(dismissed: Set<String> = []) -> FollowedGroup {
        FollowedGroup(hostID: "host", groupID: "remote", name: "Website", dismissed: dismissed)
    }

    // MARK: Order

    @Test func membersTakeTheOrderInTheirOwnPlaces() {
        open(["a", "L", "b", "c"])
        arrange(["c", "a", "b"])
        #expect(titles == ["Above", "H", "c", "L", "a", "b", "Below"])
        #expect(host.orderChanges == [[id("c"), id("a"), id("b")]])
    }

    @Test func theHeaderStaysFirstWhereverTheOrderHasIt() {
        open(["a", "L", "b"])
        arrange(["b", "H", "a"])
        #expect(titles == ["Above", "H", "b", "L", "a", "Below"])
        #expect(group?.anchorWorkspaceId == id("H"))
    }

    @Test func idsThatAreNotMembersAreIgnored() {
        open(["a", "L", "b", "c"])
        groups.arrangeMembers(
            groupId: groupId, order: [UUID(), id("Below"), id("c"), id("Above"), id("a"), id("c"), id("b")]
        )
        #expect(titles == ["Above", "H", "c", "L", "a", "b", "Below"])
    }

    /// Any later change in the window puts pinned workspaces first, so the order must allow for it now.
    @Test func pinnedMembersStayAheadOfTheOthers() {
        open(["a", "b", "L", "c", "d"], pinned: ["a", "b"])
        arrange(["d", "b", "c", "a"])
        let arranged = ["Above", "H", "b", "a", "L", "d", "c", "Below"]
        #expect(titles == arranged)
        model.normalizeWorkspaceGroupContiguity()
        #expect(titles == arranged)
    }

    @Test func anOrderThatIsAlreadyThereIsNotPublished() {
        open(["a", "L", "b"])
        arrange(["a", "b"])
        arrange([])
        groups.arrangeMembers(groupId: UUID(), order: [id("b"), id("a")])
        #expect(titles == ["Above", "H", "a", "L", "b", "Below"])
        #expect(host.orderChanges.isEmpty)
    }

    @Test func aGroupThatKeepsItselfSortedIgnoresTheOrder() {
        open(["a", "b", "c"])
        groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        arrange(["c", "a", "b"])
        model.normalizeWorkspaceGroupContiguity()
        #expect(titles == ["Above", "H", "a", "b", "c", "Below"])
        #expect(group?.keepsSortedByName == true)
        #expect(host.orderChanges.isEmpty)
    }

    // MARK: Header

    @Test func theNextMemberTakesOverFromTheHeader() {
        open(["a", "L", "b"])
        let next = id("a")
        #expect(groups.handOverHeader(from: id("H")))
        #expect(group?.anchorWorkspaceId == next)
        #expect(titles == ["Above", "a", "H", "L", "b", "Below"])

        // The old header can leave now without ending the group.
        groups.removeWorkspaceFromGroup(workspaceId: id("H"))
        #expect(model.tabs.filter { $0.groupId == groupId }.map(\.title) == ["a", "L", "b"])
        #expect(group != nil)
    }

    @Test func aLoneHeaderHasNobodyToHandOverTo() {
        open([])
        #expect(!groups.handOverHeader(from: id("H")))
        #expect(group?.anchorWorkspaceId == id("H"))
        #expect(host.orderChanges.isEmpty)
    }

    @Test func anotherMemberLeavesTheHeaderAlone() {
        open(["a", "b"])
        #expect(groups.handOverHeader(from: id("a")))
        #expect(!groups.handOverHeader(from: id("Above")))
        #expect(!groups.handOverHeader(from: UUID()))
        #expect(group?.anchorWorkspaceId == id("H"))
        #expect(titles == ["Above", "H", "a", "b", "Below"])
        #expect(host.orderChanges.isEmpty)
    }

    // MARK: Record

    @Test func theRecordIsSetChangedAndCleared() {
        open(["a"])
        #expect(group?.follows == nil)
        groups.setFollowedGroup(groupId: groupId, record())
        #expect(group?.follows == record())
        groups.setFollowedGroup(groupId: groupId, record(dismissed: ["w1"]))
        #expect(group?.follows?.dismissed == ["w1"])
        groups.setFollowedGroup(groupId: UUID(), record())
        #expect(model.workspaceGroups.count == 1)
        groups.setFollowedGroup(groupId: groupId, nil)
        #expect(group?.follows == nil)
        #expect(host.orderChanges.isEmpty)
    }

    /// A saved copy counts as changed when its bytes differ, and a set has no order of its own.
    @Test func equalRecordsGiveTheSameData() throws {
        let ids = (0..<50).map { "workspace-\($0)" }
        var roomy = Set<String>(minimumCapacity: 4096)
        for id in ids.reversed() { roomy.insert(id) }
        let compact = Set(ids)
        try #require(Array(roomy) != Array(compact))
        let first = FollowedGroup(
            hostID: "host", groupID: "remote", name: "Website", icon: "globe", header: "workspace-1",
            order: ids.reversed(), opened: compact, dismissed: roomy
        )
        var second = first
        second.opened = roomy
        second.dismissed = compact
        #expect(first == second)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(first)
        #expect(try encoder.encode(second) == data)
        #expect(try JSONDecoder().decode(FollowedGroup.self, from: data) == first)
    }
}
