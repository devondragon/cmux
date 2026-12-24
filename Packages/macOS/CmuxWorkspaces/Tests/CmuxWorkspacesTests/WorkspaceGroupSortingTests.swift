import CmuxSettings
import Foundation
import Testing
@testable import CmuxWorkspaces

/// Sorting a group's workspaces by name, once and while "Keep Sorted by Name" is on.
@MainActor
struct WorkspaceGroupSortingTests {
    /// Counts how often the model publishes a workspace order.
    @MainActor
    private final class PublicationCounter: WorkspacesHosting {
        typealias Tab = CoordinatorStubTab
        var tabPublications = 0
        func workspaceTabsWillChange(to newValue: [CoordinatorStubTab]) { tabPublications += 1 }
        func workspaceGroupsWillChange(to newValue: [WorkspaceGroup]) {}
        func selectedWorkspaceIdWillChange(to newValue: UUID?) {}
        func selectedWorkspaceIdDidChange(from oldValue: UUID?) {}
    }

    private let model = WorkspacesModel<CoordinatorStubTab>()
    private let host: StubGroupHost
    private let counter = PublicationCounter()
    private let groups: WorkspaceGroupCoordinator<CoordinatorStubTab>
    private let reorder: WorkspaceReorderCoordinator<CoordinatorStubTab>
    private let groupId = UUID()

    init() {
        host = StubGroupHost(model: model)
        groups = WorkspaceGroupCoordinator(model: model)
        reorder = WorkspaceReorderCoordinator(model: model)
        model.attach(host: counter)
        groups.attach(host: host)
        reorder.attach(host: host)
    }

    // MARK: Helpers

    private func workspace(_ title: String, isPinned: Bool = false, isNamed: Bool = true) -> CoordinatorStubTab {
        let tab = CoordinatorStubTab(isPinned: isPinned)
        tab.title = title
        tab.customTitle = isNamed ? title : nil
        return tab
    }

    /// Lays out "Above", the group with its header "Header", and "Below".
    private func open(_ members: [CoordinatorStubTab], keepsSorted: Bool = false) {
        let header = workspace("Header")
        for tab in [header] + members { tab.groupId = groupId }
        model.tabs = [workspace("Above"), header] + members + [workspace("Below")]
        model.workspaceGroups = [WorkspaceGroup(
            id: groupId, name: "Group", isCollapsed: false, isPinned: false,
            anchorWorkspaceId: header.id, customColor: nil, iconSymbol: nil
        )]
        if keepsSorted {
            groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
            #expect(self.keepsSorted == true)
        }
    }

    private var titles: [String] { model.tabs.map(\.title) }
    private var memberTitles: [String] { model.tabs.filter { $0.groupId == groupId }.map(\.title) }
    private var keepsSorted: Bool? { model.workspaceGroups.first { $0.id == groupId }?.keepsSortedByName }
    private var header: CoordinatorStubTab { model.tabs.first { $0.title == "Header" }! }

    private func tab(_ title: String) -> CoordinatorStubTab { model.tabs.first { $0.title == title }! }

    private func setCustomName(_ name: String?, of tab: CoordinatorStubTab, automatic: String = "zsh") {
        tab.customTitle = name
        tab.title = name ?? automatic
        groups.workspaceCustomNameDidChange(workspaceId: tab.id)
    }

    // MARK: Order

    /// Moving a tab to a new workspace can leave that workspace, which is in no
    /// group, between the members until something else normalizes the order.
    private func openWithAStray(keepsSorted: Bool = false) {
        open([workspace("c"), workspace("a"), workspace("b")], keepsSorted: keepsSorted)
        let index = model.tabs.firstIndex { $0.id == header.id }! + 2
        model.tabs.insert(workspace("Stray"), at: index)
    }

    @Test func sortsAroundAStrayWorkspace() {
        openWithAStray()
        groups.sortWorkspaceGroupByName(groupId: groupId)
        #expect(titles == ["Above", "Header", "a", "Stray", "b", "c", "Below"])
        #expect(host.orderChanges.count == 1)
    }

    @Test func turningTheOptionOnSortsAroundAStrayWorkspace() {
        openWithAStray()
        groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        #expect(titles == ["Above", "Header", "a", "Stray", "b", "c", "Below"])
        #expect(keepsSorted == true)
    }

    @Test func aNameChangeSortsAroundAStrayWorkspace() {
        openWithAStray(keepsSorted: true)
        setCustomName("z", of: tab("a"))
        #expect(titles == ["Above", "Header", "b", "Stray", "c", "z", "Below"])
        #expect(keepsSorted == true)
    }

    /// A workspace that is being restored can be above its group's header.
    /// Sorting then would put the header there and take the group along.
    @Test func aNameChangeWaitsWhileAMemberIsAboveTheHeader() {
        open([workspace("a"), workspace("c")], keepsSorted: true)
        let joining = workspace("zsh")
        joining.groupId = groupId
        model.tabs.insert(joining, at: 0)
        let events = host.orderChanges.count
        let publications = counter.tabPublications

        setCustomName("b", of: joining)
        #expect(titles == ["b", "Above", "Header", "a", "c", "Below"])
        #expect(counter.tabPublications == publications)
        #expect(host.orderChanges.count == events)

        model.tabs.append(model.tabs.removeFirst())
        model.normalizeWorkspaceGroupContiguity()
        #expect(titles == ["Above", "Header", "a", "b", "c", "Below"])
        #expect(keepsSorted == true)
    }

    @Test func sortsLikeFinderAndLeavesTheRestOfTheSidebarAlone() {
        open(["Task 10", "beta", "Task 2", "Alpha"].map { workspace($0) })
        model.selectedTabId = tab("Task 2").id
        let selected = model.selectedTabId

        groups.sortWorkspaceGroupByName(groupId: groupId)

        #expect(titles == ["Above", "Header", "Alpha", "beta", "Task 2", "Task 10", "Below"])
        #expect(model.selectedTabId == selected)
        #expect(keepsSorted == false)
        #expect(host.orderChanges.count == 1)
    }

    @Test func pinnedMembersAreSortedAheadOfTheOthers() {
        open([
            workspace("P2", isPinned: true), workspace("P1", isPinned: true),
            workspace("b"), workspace("a"),
        ])
        groups.sortWorkspaceGroupByName(groupId: groupId)
        #expect(memberTitles == ["Header", "P1", "P2", "a", "b"])
    }

    @Test func equalNamesKeepTheirOrder() {
        let twins = (0..<4).map { _ in workspace("Same") }
        open([workspace("Zed")] + twins)
        groups.sortWorkspaceGroupByName(groupId: groupId)
        #expect(model.tabs.filter { $0.title == "Same" }.map(\.id) == twins.map(\.id))
        #expect(memberTitles.last == "Zed")
    }

    @Test func otherGroupsStayAsTheyAre() {
        open([workspace("b"), workspace("a")])
        let other = [workspace("Other header"), workspace("y"), workspace("x")]
        let otherId = UUID()
        for tab in other { tab.groupId = otherId }
        model.tabs += other
        model.workspaceGroups.append(WorkspaceGroup(
            id: otherId, name: "Other", isCollapsed: false, isPinned: false,
            anchorWorkspaceId: other[0].id, customColor: nil, iconSymbol: nil
        ))
        groups.sortWorkspaceGroupByName(groupId: groupId)
        #expect(titles == ["Above", "Header", "a", "b", "Below", "Other header", "y", "x"])
        #expect(model.workspaceGroups.map(\.id) == [groupId, otherId])
    }

    @Test func nothingIsPublishedWhenTheOrderIsAlreadyRight() {
        open([workspace("a"), workspace("b")])
        groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        #expect(keepsSorted == true)
        let publications = counter.tabPublications

        groups.sortWorkspaceGroupByName(groupId: groupId)
        setCustomName("a2", of: tab("a"))
        groups.workspaceCustomNameDidChange(workspaceId: tab("b").id)

        #expect(counter.tabPublications == publications)
        #expect(host.orderChanges.isEmpty)
        #expect(keepsSorted == true)
    }

    // MARK: Turning the option on and off

    @Test func turningOnSortsOnceAndTurningOffLeavesTheOrder() {
        open([workspace("c"), workspace("a"), workspace("b")])
        let publications = counter.tabPublications

        groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        #expect(keepsSorted == true)
        #expect(counter.tabPublications == publications + 1)
        #expect(host.orderChanges.count == 1)

        groups.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: false)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        #expect(keepsSorted == false)
        setCustomName("z", of: tab("a"))
        #expect(memberTitles == ["Header", "z", "b", "c"])
        #expect(host.orderChanges.count == 1)
    }

    @Test func sortingOnceKeepsTheOptionOn() {
        open([workspace("a", isNamed: false), workspace("b")], keepsSorted: true)
        tab("a").title = "z"
        groups.sortWorkspaceGroupByName(groupId: groupId)
        #expect(memberTitles == ["Header", "b", "z"])
        #expect(keepsSorted == true)
    }

    // MARK: What sorts again

    @Test func aNewWorkspaceTakesItsPlace() throws {
        open([workspace("a"), workspace("zz")], keepsSorted: true)
        let created = try #require(groups.createWorkspaceInGroup(groupId: groupId, placement: .end))
        #expect(memberTitles == ["Header", "a", "Workspace", "zz"])
        #expect(model.tabs[3] === created)
        #expect(keepsSorted == true)
    }

    @Test(arguments: [nil, .top, .end, .afterCurrent] as [WorkspaceGroupNewPlacement?])
    func aWorkspaceThatIsAddedTakesItsPlace(placement: WorkspaceGroupNewPlacement?) {
        open([workspace("A"), workspace("C")], keepsSorted: true)
        groups.addWorkspaceToGroup(workspaceId: tab("Below").id, groupId: groupId, placement: placement)
        #expect(memberTitles == ["Header", "A", "Below", "C"])
        #expect(keepsSorted == true)
    }

    @Test func aWorkspaceThatIsDraggedInTakesItsPlace() {
        open([workspace("A"), workspace("C")], keepsSorted: true)
        reorder.reorderSidebarWorkspace(
            tabId: tab("Below").id, toIndex: 4, isDragOperation: true, explicitGroupId: groupId
        )
        #expect(memberTitles == ["Header", "A", "Below", "C"])
        #expect(keepsSorted == true)
    }

    @Test func severalWorkspacesThatAreDraggedInTakeTheirPlaces() {
        open([workspace("A"), workspace("C")], keepsSorted: true)
        let moving = [tab("Above").id, tab("Below").id]
        reorder.reorderSidebarWorkspaces(
            tabIds: moving, draggedTabId: moving[1], toIndex: 4,
            isDragOperation: true, explicitGroupId: groupId
        )
        #expect(memberTitles == ["Header", "A", "Above", "Below", "C"])
        #expect(keepsSorted == true)
    }

    @Test func aWorkspaceThatLeftAndCameBackUnderTheSameIdTakesItsPlace() {
        open([workspace("a"), workspace("b"), workspace("c")], keepsSorted: true)
        let returning = tab("a")
        model.tabs.removeAll { $0 === returning }
        model.tabs.append(returning)
        model.normalizeWorkspaceGroupContiguity()
        #expect(memberTitles == ["Header", "a", "b", "c"])
    }

    @Test func settingAndClearingACustomNameSortsAgain() {
        open([workspace("a"), workspace("b"), workspace("c")], keepsSorted: true)
        setCustomName("bb", of: tab("a"))
        #expect(memberTitles == ["Header", "b", "bb", "c"])
        #expect(host.orderChanges.count == 1)
        setCustomName(nil, of: tab("b"))
        #expect(memberTitles == ["Header", "bb", "c", "zsh"])
        #expect(host.orderChanges.count == 2)
        #expect(keepsSorted == true)
    }

    @Test func pinningAndUnpinningSortsAgain() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        reorder.setPinned(tab("c"), pinned: true)
        #expect(memberTitles == ["Header", "c", "a", "b"])
        reorder.setPinned(workspaceIds: [tab("b").id, tab("a").id], pinned: true)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        reorder.togglePin(tabId: tab("a").id)
        #expect(memberTitles == ["Header", "b", "c", "a"])
        reorder.setPinned(workspaceIds: [tab("b").id, tab("c").id], pinned: false)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        #expect(keepsSorted == true)
    }

    @Test func theOldHeaderTakesItsSortedPlace() {
        open(["a", "k", "z"].map { workspace($0) }, keepsSorted: true)
        groups.setWorkspaceGroupAnchor(groupId: groupId, workspaceId: tab("z").id)
        #expect(memberTitles == ["z", "a", "Header", "k"])
        #expect(keepsSorted == true)
    }

    @Test func closingTheHeaderKeepsTheRestSorted() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        let closed = header
        model.tabs.removeAll { $0 === closed }
        model.promoteAnchorOrRemoveGroupsAnchoredBy(closedWorkspaceId: closed.id)
        #expect(memberTitles == ["a", "b", "c"])
        #expect(model.workspaceGroups.first?.anchorWorkspaceId == tab("a").id)
        #expect(keepsSorted == true)
    }

    // MARK: What does not sort again

    @Test func aLiveTitleDoesNotMoveAnything() {
        open([workspace("a", isNamed: false), workspace("b"), workspace("c")], keepsSorted: true)
        tab("a").title = "zsh"
        groups.workspaceCustomNameDidChange(workspaceId: tab("zsh").id)
        model.normalizeWorkspaceGroupContiguity()
        groups.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        groups.removeWorkspaceFromGroup(workspaceId: tab("c").id)
        #expect(memberTitles == ["Header", "zsh", "b"])
        #expect(keepsSorted == true)
    }

    @Test func aNotificationMovesTheGroupButNoMember() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        reorder.moveTabToTopForNotification(tab("c").id)
        #expect(titles == ["Header", "a", "b", "c", "Above", "Below"])
        #expect(keepsSorted == true)
        #expect(host.orderChanges == [[tab("c").id]])
        #expect(reorder.isAtTopOfUnpinnedTier(tab("c").id))

        reorder.moveTabToTopForNotification(tab("b").id)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        #expect(host.orderChanges.count == 1)
    }

    @Test func activityMovesTheGroupButNoMember() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        reorder.moveTabToTopForActivity(tab("c").id)
        #expect(titles == ["Header", "a", "b", "c", "Above", "Below"])
        #expect(keepsSorted == true)
        #expect(host.orderChanges == [[tab("c").id]])
    }

    @Test func aNotificationStillMovesAMemberWhenTheOptionIsOff() {
        open(["a", "b", "c"].map { workspace($0) })
        reorder.moveTabToTopForNotification(tab("c").id)
        #expect(memberTitles == ["Header", "c", "a", "b"])
        reorder.moveTabToTopForActivity(tab("b").id)
        #expect(memberTitles == ["Header", "b", "c", "a"])
    }

    // MARK: Changing the order by hand

    enum ManualMove: CaseIterable, Sendable { case toIndex, before, drag, block, batch, toTop, manyToTop }

    @Test(arguments: ManualMove.allCases)
    func changingTheOrderByHandTurnsTheOptionOff(move: ManualMove) {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        let (b, c) = (tab("b").id, tab("c").id)
        let expected: [String]
        switch move {
        case .toIndex:
            reorder.reorderWorkspace(tabId: c, toIndex: 2)
            expected = ["c", "a", "b"]
        case .before:
            reorder.reorderWorkspace(tabId: c, before: b)
            expected = ["a", "c", "b"]
        case .drag:
            reorder.reorderSidebarWorkspace(tabId: c, toIndex: 2, isDragOperation: true, explicitGroupId: groupId)
            expected = ["c", "a", "b"]
        case .block:
            reorder.reorderSidebarWorkspaces(
                tabIds: [b, c], draggedTabId: b, toIndex: 2, isDragOperation: true, explicitGroupId: groupId
            )
            expected = ["b", "c", "a"]
        case .batch:
            _ = reorder.reorderWorkspaces(orderedWorkspaceIds: [c, b])
            expected = ["c", "b", "a"]
        case .toTop:
            reorder.moveTabToTop(c)
            expected = ["c", "a", "b"]
        case .manyToTop:
            reorder.moveTabsToTop([b, c])
            expected = ["b", "c", "a"]
        }
        #expect(memberTitles == ["Header"] + expected)
        #expect(keepsSorted == false)

        // The order sticks through what would have sorted the group before.
        setCustomName("0", of: tab("a"))
        #expect(memberTitles == ["Header"] + expected.map { $0 == "a" ? "0" : $0 })
    }

    @Test func aMoveThatChangesNothingKeepsTheOptionOn() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        reorder.moveTabToTop(tab("a").id)
        reorder.reorderWorkspace(tabId: tab("a").id, toIndex: 0)
        reorder.reorderWorkspace(tabId: tab("c").id, toIndex: 99)
        _ = reorder.reorderWorkspaces(orderedWorkspaceIds: [tab("b").id, tab("a").id], dryRun: true)
        #expect(memberTitles == ["Header", "a", "b", "c"])
        #expect(keepsSorted == true)
    }

    @Test func draggingOutKeepsTheOptionOn() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        reorder.reorderSidebarWorkspace(
            tabId: tab("b").id, toIndex: 0, isDragOperation: true, usesTopLevelRows: true
        )
        #expect(titles == ["b", "Above", "Header", "a", "c", "Below"])
        #expect(keepsSorted == true)
    }

    @Test func movingTheWholeGroupKeepsTheOptionOn() {
        open(["a", "b"].map { workspace($0) }, keepsSorted: true)
        reorder.reorderSidebarWorkspace(tabId: header.id, toIndex: 0, isDragOperation: true, usesTopLevelRows: true)
        #expect(titles == ["Header", "a", "b", "Above", "Below"])
        reorder.moveTabToTop(tab("Below").id)
        reorder.moveTabToTop(header.id)
        groups.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        groups.moveWorkspaceGroup(groupId: groupId, toIndex: 0)
        #expect(memberTitles == ["Header", "a", "b"])
        #expect(keepsSorted == true)
    }

    @Test func aDragThatMovesMembersAndBringsInAnotherTurnsTheOptionOff() {
        open(["a", "b", "c"].map { workspace($0) }, keepsSorted: true)
        let moving = [tab("Above").id, tab("c").id]
        reorder.reorderSidebarWorkspaces(
            tabIds: moving, draggedTabId: tab("c").id, toIndex: 2,
            isDragOperation: true, explicitGroupId: groupId
        )
        #expect(memberTitles == ["Header", "Above", "c", "a", "b"])
        #expect(keepsSorted == false)
    }

    @Test func aHandMadeMoveInAnotherGroupKeepsTheOptionOn() {
        open(["a", "b"].map { workspace($0) }, keepsSorted: true)
        reorder.reorderWorkspace(tabId: tab("Below").id, toIndex: 0)
        #expect(titles == ["Below", "Above", "Header", "a", "b"])
        #expect(keepsSorted == true)
    }

    // MARK: Restored windows

    @Test func aRestoredGroupKeepsItsOrderUntilSomethingChanges() {
        open([workspace("z", isNamed: false), workspace("b"), workspace("c")])
        model.workspaceGroups[0].keepsSortedByName = true
        model.acceptRestoredWorkspaceGroupOrder()
        model.normalizeWorkspaceGroupContiguity()
        #expect(memberTitles == ["Header", "z", "b", "c"])
        setCustomName("d", of: tab("b"))
        #expect(memberTitles == ["Header", "c", "d", "z"])
    }

    @Test func aGroupThatWasSavedOnItsOwnIsSortedWhenItOpens() {
        open([workspace("z"), workspace("b")])
        model.workspaceGroups[0].keepsSortedByName = true
        model.acceptRestoredWorkspaceGroupOrder()
        model.sortKeptWorkspaceGroupsOnNextNormalization()
        model.normalizeWorkspaceGroupContiguity()
        #expect(memberTitles == ["Header", "b", "z"])
    }
}
