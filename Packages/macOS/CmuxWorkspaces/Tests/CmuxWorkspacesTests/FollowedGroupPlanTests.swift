import Testing
@testable import CmuxWorkspaces

/// What a followed group has to change after its host sent a list.
///
/// Unless a test says otherwise, `a`, `b` and `c` were opened from the host in
/// that order, `a` is the header, and the host's list has not changed since.
struct FollowedGroupPlanTests {
    // MARK: Helpers

    private func record(
        header: String? = "a",
        order: [String] = ["a", "b", "c"],
        opened: Set<String> = ["a", "b", "c"],
        dismissed: Set<String> = []
    ) -> FollowedGroup {
        FollowedGroup(
            hostID: "host", groupID: "G", name: "Website", icon: "globe", header: header,
            order: order, opened: opened, dismissed: dismissed
        )
    }

    private func group(name: String = "Website", icon: String? = "globe", header: String? = "a") -> HostGroupList.Group {
        .init(name: name, icon: icon, header: header)
    }

    /// A list with the group. `loose` workspaces are in no group, and `empty` ones have no terminal.
    private func list(
        _ members: [String],
        loose: [String] = [],
        empty: Set<String> = [],
        group: HostGroupList.Group? = .init(name: "Website", icon: "globe", header: "a")
    ) -> HostGroupList {
        HostGroupList(
            group: group,
            workspaces: members.map { .init(id: $0, groupID: "G", hasTerminals: !empty.contains($0)) }
                + loose.map { .init(id: $0, groupID: nil, hasTerminals: !empty.contains($0)) }
        )
    }

    /// The plan for this record.
    private func plan(
        _ record: FollowedGroup,
        _ list: HostGroupList,
        members: [String] = ["a", "b", "c"],
        joinable: Set<String> = [],
        elsewhere: Set<String> = [],
        releasing: Set<String> = [],
        hasSeenGroup: Bool = true
    ) -> FollowedGroupPlan {
        FollowedGroupPlan(
            record: record,
            list: list,
            view: FollowedGroupView(
                members: members, joinable: joinable, elsewhere: elsewhere, releasing: releasing
            ),
            hasSeenGroup: hasSeenGroup
        )
    }

    /// The plan for the usual record.
    private func plan(
        _ list: HostGroupList,
        members: [String] = ["a", "b", "c"],
        joinable: Set<String> = [],
        elsewhere: Set<String> = [],
        releasing: Set<String> = [],
        hasSeenGroup: Bool = true
    ) -> FollowedGroupPlan {
        plan(
            record(), list, members: members, joinable: joinable, elsewhere: elsewhere,
            releasing: releasing, hasSeenGroup: hasSeenGroup
        )
    }

    /// Expects a plan that does nothing and keeps the record and the local order.
    private func expectNothing(
        _ plan: FollowedGroupPlan,
        keeping record: FollowedGroup? = nil,
        order: [String] = ["a", "b", "c"],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(plan.record == record ?? self.record(), sourceLocation: sourceLocation)
        #expect(plan.name == nil, sourceLocation: sourceLocation)
        #expect(plan.icon == .none, sourceLocation: sourceLocation)
        #expect(plan.header == nil, sourceLocation: sourceLocation)
        #expect(plan.opens == [], sourceLocation: sourceLocation)
        #expect(plan.joins == [], sourceLocation: sourceLocation)
        #expect(plan.leaves == [], sourceLocation: sourceLocation)
        #expect(plan.closes == [], sourceLocation: sourceLocation)
        #expect(plan.order == order, sourceLocation: sourceLocation)
        #expect(!plan.removesAnything, sourceLocation: sourceLocation)
    }

    // MARK: Nothing to do

    @Test func anUnchangedListChangesNothing() {
        expectNothing(plan(list(["a", "b", "c"], loose: ["z"])))
    }

    // MARK: New workspaces

    @Test func aNewWorkspaceOpensAtItsPlace() {
        let plan = plan(list(["a", "d", "b", "c"]))
        #expect(plan.opens == ["d"])
        #expect(plan.joins == [])
        #expect(plan.order == ["a", "d", "b", "c"])
        #expect(plan.record.opened == ["a", "b", "c"])
        #expect(plan.record.dismissed == [])
        #expect(!plan.removesAnything)
    }

    @Test func newWorkspacesOpenInTheHostsOrder() {
        let plan = plan(list(["e", "a", "g", "f", "b", "c", "d"]))
        #expect(plan.opens == ["e", "g", "f", "d"])
        #expect(plan.order == ["e", "a", "g", "f", "b", "c", "d"])
    }

    @Test func aNewWorkspaceFollowsItsNeighborInAnOrderChangedHere() {
        #expect(plan(list(["a", "d", "b", "c"]), members: ["c", "a", "b"]).order == ["c", "a", "d", "b"])
        #expect(plan(list(["d", "a", "b", "c"]), members: ["c", "a", "b"]).order == ["c", "d", "a", "b"])
    }

    @Test func aWorkspaceThatCouldNotOpenIsTriedAgain() {
        let first = plan(list(["a", "d", "b", "c"]))
        let second = plan(first.record, list(["a", "d", "b", "c"]))
        #expect(second.opens == ["d"])
        #expect(second.order == ["a", "d", "b", "c"])
    }

    @Test func aWorkspaceWithoutATerminalOpensOnceItHasOne() {
        let first = plan(list(["a", "d", "b", "c"], empty: ["d"]))
        #expect(first.opens == [])
        #expect(first.order == ["a", "b", "c"])
        let second = plan(first.record, list(["a", "d", "b", "c"]))
        #expect(second.opens == ["d"])
        #expect(second.order == ["a", "d", "b", "c"])
    }

    @Test func aMemberThatLostItsTerminalsStays() {
        expectNothing(plan(list(["a", "b", "c"], empty: ["b"])))
    }

    @Test func aWorkspaceThatIsOpenInNoGroupJoins() {
        let plan = plan(list(["a", "d", "b", "c"]), joinable: ["d", "z"])
        #expect(plan.joins == ["d"])
        #expect(plan.opens == [])
        #expect(plan.order == ["a", "d", "b", "c"])
        #expect(plan.record.opened == ["a", "b", "c"])
    }

    @Test func aWorkspaceThatIsOpenElsewhereStaysThere() {
        for joinable in [Set<String>(), ["d"]] {
            let plan = plan(list(["a", "d", "b", "c"]), joinable: joinable, elsewhere: ["d"])
            #expect(plan.opens == [])
            #expect(plan.joins == [])
            #expect(plan.order == ["a", "b", "c"])
        }
    }

    @Test func aWorkspaceThatWasOpenElsewhereStaysClosedAfterTheUserClosesIt() {
        let hostList = list(["a", "b", "d"])
        let start = record(order: ["a", "b"], opened: ["a", "b"])
        let kept = record(order: ["a", "b", "d"], opened: ["a", "b"], dismissed: ["d"])
        let open = plan(start, hostList, members: ["a", "b"], elsewhere: ["d"])
        expectNothing(open, keeping: kept, order: ["a", "b"])
        let closed = plan(open.record, hostList, members: ["a", "b"])
        expectNothing(closed, keeping: kept, order: ["a", "b"])
    }

    @Test(arguments: [Set<String>(), ["d"]])
    func aWorkspaceThatTheHostMovesBetweenFollowedGroupsJoinsOnceReleased(elsewhere: Set<String>) {
        let hostList = list(["a", "d", "b", "c"])
        let before = plan(hostList, elsewhere: elsewhere, releasing: ["d"])
        expectNothing(before, keeping: record(order: ["a", "d", "b", "c"]))
        let after = plan(before.record, hostList, joinable: ["d"])
        #expect(after.joins == ["d"])
        #expect(after.opens == [])
        #expect(after.order == ["a", "d", "b", "c"])
        #expect(after.record == before.record)
    }

    /// The host moved `b` away and back before this group was planned again.
    @Test func aWorkspaceThatIsBeingReleasedWasNotClosedHere() {
        let plan = plan(list(["a", "b", "c"]), members: ["a", "c"], releasing: ["b"])
        expectNothing(plan, keeping: record(opened: ["a", "c"]), order: ["a", "c"])
    }

    @Test func aWorkspaceThatIsListedTwiceOpensOnce() {
        let plan = plan(list(["a", "d", "b", "d", "c"]))
        #expect(plan.opens == ["d"])
        #expect(plan.order == ["a", "d", "b", "c"])
        #expect(plan.record.order == ["a", "d", "b", "c"])
    }

    // MARK: Closed or moved out here

    @Test(arguments: [Set<String>(), ["b"]])
    func aWorkspaceClosedOrMovedOutHereStaysOut(joinable: Set<String>) {
        let first = plan(list(["a", "b", "c"]), members: ["a", "c"], joinable: joinable)
        expectNothing(first, keeping: record(opened: ["a", "c"], dismissed: ["b"]), order: ["a", "c"])
        let second = plan(first.record, list(["a", "b", "c"]), members: ["a", "c"], joinable: joinable)
        expectNothing(second, keeping: first.record, order: ["a", "c"])
    }

    @Test func closingHereCountsWhileTheGroupIsAwayOrWithoutTheWorkspace() {
        let expected = record(opened: ["a", "c"], dismissed: ["b"])
        expectNothing(
            plan(list([], loose: ["a", "b", "c"], group: nil), members: ["a", "c"]),
            keeping: expected, order: ["a", "c"]
        )
        let movedOut = plan(list(["a", "c"], loose: ["b"]), members: ["a", "c"])
        #expect(movedOut.record.dismissed == ["b"])
        #expect(!movedOut.removesAnything)
        #expect(plan(movedOut.record, list(["a", "b", "c"]), members: ["a", "c"]).opens == [])
    }

    @Test func aWorkspaceClosedHereStaysOutAfterTheHostStoppedListingIt() {
        let closedHere = record(opened: ["a", "c"], dismissed: ["b"])
        let gone = plan(closedHere, list(["a", "c"]), members: ["a", "c"])
        #expect(gone.record.dismissed == ["b"])
        #expect(!gone.removesAnything)
        #expect(plan(gone.record, list(["a", "b", "c"]), members: ["a", "c"]).opens == [])
    }

    @Test func aWorkspaceThatIsBackInTheGroupIsFollowedAgain() {
        let plan = plan(record(opened: ["a", "c"], dismissed: ["b"]), list(["a", "b", "c"]))
        expectNothing(plan, keeping: record())
    }

    @Test func aWorkspaceBroughtBackHereCountsAsOpenEvenIfItLeavesOrCloses() {
        let both = record(dismissed: ["b"])
        let left = plan(both, list(["a", "c"], loose: ["b"]))
        #expect(left.leaves == ["b"])
        #expect(left.record.dismissed == [])
        let closed = plan(record(opened: ["a", "c"], dismissed: ["b"]), list(["a", "c"]))
        #expect(closed.closes == ["b"])
        #expect(closed.record.dismissed == [])
        #expect(plan(closed.record, list(["a", "b", "c"]), members: ["a", "c"]).opens == ["b"])
    }

    // MARK: Workspaces the user added here

    @Test func aWorkspaceTheUserAddedHereStaysWhileTheHostHasItInNoGroup() {
        let members = ["a", "x", "b", "c"]
        expectNothing(plan(list(["a", "b", "c"], loose: ["x"]), members: members), order: members)
        let dismissed = record(dismissed: ["x"])
        expectNothing(
            plan(dismissed, list(["a", "b", "c"], loose: ["x"]), members: members),
            keeping: dismissed, order: members
        )
        #expect(plan(list(["c", "b", "a"], loose: ["x"]), members: members).order == ["c", "x", "b", "a"])
    }

    @Test func aWorkspaceTheUserAddedHereIsNotClosedByThePlan() {
        let plan = plan(list(["a", "b", "c"]), members: ["a", "x", "b", "c"])
        expectNothing(plan, order: ["a", "x", "b", "c"])
    }

    @Test func aWorkspaceTheUserAddedHereIsFollowedOnceTheHostAddsItToo() {
        let plan = plan(list(["a", "b", "c", "x"]), members: ["a", "x", "b", "c"])
        #expect(plan.record.opened == ["a", "b", "c", "x"])
        #expect(plan.opens == [])
        #expect(plan.joins == [])
        #expect(plan.order == ["a", "x", "b", "c"])
    }

    // MARK: Leaving and closing on the host

    @Test func aWorkspaceThatLeftTheGroupLeavesAndCanJoinAgain() {
        let left = plan(list(["a", "c"], loose: ["b"]))
        #expect(left.leaves == ["b"])
        #expect(left.closes == [])
        #expect(left.removesAnything)
        #expect(left.order == ["a", "c"])
        #expect(left.record == record(order: ["a", "c"], opened: ["a", "c"]))
        let back = plan(left.record, list(["b", "a", "c"]), members: ["a", "c"], joinable: ["b"])
        #expect(back.joins == ["b"])
        #expect(back.order == ["b", "a", "c"])
    }

    /// Moving it back into the group is a new action on the host.
    @Test func aWorkspaceThatLeftAndWasClosedHereOpensWhenTheHostMovesItBack() {
        let left = plan(list(["a", "c"], loose: ["b"]))
        #expect(left.leaves == ["b"])
        let closed = plan(left.record, list(["a", "c"], loose: ["b"]), members: ["a", "c"])
        expectNothing(closed, keeping: left.record, order: ["a", "c"])
        #expect(plan(closed.record, list(["a", "b", "c"]), members: ["a", "c"]).opens == ["b"])
    }

    @Test func aWorkspaceThatMovedToAnotherGroupLeaves() {
        let list = HostGroupList(group: group(), workspaces: [
            .init(id: "a", groupID: "G", hasTerminals: true),
            .init(id: "b", groupID: "other", hasTerminals: true),
            .init(id: "c", groupID: "G", hasTerminals: true),
        ])
        #expect(plan(list).leaves == ["b"])
        #expect(plan(list).closes == [])
    }

    @Test func aWorkspaceThatClosedClosesAndOpensAgainWhenItComesBack() {
        let closed = plan(list(["a", "c"]))
        #expect(closed.closes == ["b"])
        #expect(closed.leaves == [])
        #expect(closed.removesAnything)
        #expect(closed.order == ["a", "c"])
        #expect(closed.record == record(order: ["a", "c"], opened: ["a", "c"]))
        let back = plan(closed.record, list(["a", "b", "c"]), members: ["a", "c"])
        #expect(back.opens == ["b"])
        #expect(back.order == ["a", "b", "c"])
    }

    /// A view doesn't close by itself. If the host closed the workspace too before the plan is made, and it
    /// comes back there under the same ID, it stays closed here.
    @Test(arguments: [true, false])
    func aViewThatIsGoneWasClosedHereEvenIfTheHostClosedTheWorkspaceToo(isGroupListed: Bool) {
        let without = isGroupListed ? list(["a", "c"]) : list([], loose: ["a", "c"], group: nil)
        let gone = plan(without, members: ["a", "c"])
        #expect(!gone.removesAnything)
        #expect(gone.record.opened == ["a", "c"])
        #expect(gone.record.dismissed == ["b"])
        #expect(plan(gone.record, list(["a", "b", "c"]), members: ["a", "c"]).opens == [])
    }

    // MARK: Name, icon and header

    @Test func aNewNameAndIconApplyOnce() {
        let changed = plan(list(["a", "b", "c"], group: group(name: "Shop", icon: "cart")))
        #expect(changed.name == "Shop")
        #expect(changed.icon == .some("cart"))
        #expect(changed.record.name == "Shop")
        #expect(changed.record.icon == "cart")
        let after = plan(changed.record, list(["a", "b", "c"], group: group(name: "Shop", icon: "cart")))
        #expect(after.name == nil)
        #expect(after.icon == .none)
    }

    @Test func anIconThatWasRemovedGivesTheDefaultIcon() {
        let plan = plan(list(["a", "b", "c"], group: group(icon: nil)))
        #expect(plan.icon == .some(.none))
        #expect(plan.record.icon == nil)
    }

    @Test func aNewHeaderAppliesOnce() {
        let changed = plan(list(["a", "b", "c"], group: group(header: "b")))
        #expect(changed.header == "b")
        #expect(changed.record.header == "b")
        #expect(plan(changed.record, list(["a", "b", "c"], group: group(header: "b"))).header == nil)
    }

    @Test func aHeaderThatJoinsApplies() {
        let plan = plan(list(["d", "a", "b", "c"], group: group(header: "d")), joinable: ["d"])
        #expect(plan.header == "d")
        #expect(plan.record.header == "d")
    }

    @Test func aHeaderThatIsNotOpenHereAppliesOnceItIs() {
        let list = list(["d", "a", "b", "c"], group: group(header: "d"))
        let first = plan(list)
        #expect(first.opens == ["d"])
        #expect(first.header == nil)
        #expect(first.record.header == "a")
        let second = plan(first.record, list, members: ["d", "a", "b", "c"])
        #expect(second.header == "d")
        #expect(second.record.header == "d")
    }

    @Test(arguments: [nil, "x", "z"])
    func aHeaderThatIsNotInTheGroupIsIgnored(header: String?) {
        let plan = plan(list(["a", "b", "c"], loose: ["x"], group: group(header: header)), members: ["a", "x", "b", "c"])
        #expect(plan.header == nil)
        #expect(plan.record.header == "a")
    }

    // MARK: Order

    @Test func aNewOrderOnTheHostApplies() {
        let plan = plan(list(["c", "a", "b"]), members: ["b", "a", "c"])
        #expect(plan.order == ["c", "a", "b"])
        #expect(plan.record.order == ["c", "a", "b"])
    }

    @Test func anOrderChangedHereStaysUntilTheHostChangesIts() {
        expectNothing(plan(list(["a", "b", "c"]), members: ["c", "a", "b"]), order: ["c", "a", "b"])
    }

    @Test func movingAWorkspaceThatIsNotOpenHereKeepsTheOrder() {
        let closedHere = record(opened: ["a", "c"], dismissed: ["b"])
        let plan = plan(closedHere, list(["b", "a", "c"]), members: ["c", "a"])
        #expect(plan.order == ["c", "a"])
        #expect(plan.record.order == ["b", "a", "c"])
    }

    @Test func aNewOrderTogetherWithANewWorkspaceApplies() {
        #expect(plan(list(["c", "d", "b", "a"])).order == ["c", "d", "b", "a"])
    }

    @Test func aMemberThatIsOpenTwiceCountsOnce() {
        let members = ["a", "b", "b", "c"]
        #expect(plan(list(["c", "b", "a"]), members: members).order == ["c", "b", "a"])
        #expect(plan(list(["a", "c"], loose: ["b"]), members: members).leaves == ["b"])
        #expect(plan(list(["a", "c"]), members: members).closes == ["b"])
        expectNothing(plan(list(["a", "b", "c"]), members: members))
    }

    // MARK: The group is missing

    @Test func ungroupingOnTheHostKeepsTheMembers() {
        expectNothing(plan(list([], loose: ["a", "b", "c"], group: nil)))
    }

    @Test func onlyWorkspacesThatAreMissingTooClose() {
        let plan = plan(list([], loose: ["a", "c"], group: nil))
        #expect(plan.closes == ["b"])
        #expect(plan.leaves == [])
        #expect(plan.removesAnything)
        #expect(plan.order == ["a", "c"])
        #expect(plan.record == record(opened: ["a", "c"]))
    }

    @Test func deletingTheGroupOnTheHostClosesItsWorkspaces() {
        let plan = plan(list([], loose: ["z"], group: nil))
        #expect(plan.closes == ["a", "b", "c"])
        #expect(plan.order == [])
        #expect(plan.record.opened == [])
    }

    @Test func aWorkspaceWhoseGroupIsNotKnownYetChangesNothing() {
        expectNothing(plan(list(["a", "b", "c", "d"], group: nil), joinable: ["d"]))
        expectNothing(
            plan(list(["a", "b", "c", "x"], group: nil), members: ["a", "x", "b", "c"]),
            order: ["a", "x", "b", "c"]
        )
    }

    @Test func aGroupThatComesBackKeepsTheOrderFromHere() {
        let away = plan(list([], loose: ["c", "b", "a"], group: nil), members: ["c", "a", "b"])
        let back = plan(away.record, list(["a", "b", "c"]), members: ["c", "a", "b"])
        expectNothing(back, order: ["c", "a", "b"])
    }

    @Test func aGroupThatComesBackInANewOrderIsReordered() {
        let away = plan(list([], loose: ["b", "c", "a"], group: nil))
        #expect(plan(away.record, list(["b", "c", "a"])).order == ["b", "c", "a"])
    }

    // MARK: A host without its session

    @Test(arguments: [[], ["y", "z"]])
    func aListWithNothingOfTheGroupChangesNothingUntilOneHadIt(others: [String]) {
        let list = list([], loose: others, group: nil)
        expectNothing(plan(list, hasSeenGroup: false))
        expectNothing(plan(list, members: ["a", "c"], hasSeenGroup: false), order: ["a", "c"])
        #expect(plan(list, hasSeenGroup: true).closes == ["a", "b", "c"])
    }

    @Test func theFirstListWithTheGroupOrOneOfItsWorkspacesApplies() {
        #expect(plan(list(["a", "b"]), hasSeenGroup: false).closes == ["c"])
        #expect(plan(list([]), hasSeenGroup: false).closes == ["a", "b", "c"])
        #expect(plan(list([], loose: ["b"], group: nil), hasSeenGroup: false).closes == ["a", "c"])
    }

    /// Whoever reads the lists has to notice one that had the group, also when no plan is made from it.
    @Test func aListKnowsARecordByItsGroupOrAnyOfItsWorkspaces() {
        let away = record(header: "a", order: ["a"], opened: ["b"], dismissed: ["c"])
        #expect(list([]).knows(away))
        for id in ["a", "b", "c"] {
            #expect(list([], loose: [id], group: nil).knows(away))
        }
        #expect(!list([], loose: ["y"], group: nil).knows(away))
        // A workspace that names the group doesn't make up for the group itself.
        #expect(!list(["y"], group: nil).knows(away))
        #expect(!list([], group: nil).knows(away))
    }

    /// `d` was closed here, or never had a terminal, so it never was open here.
    @Test func aWorkspaceThatOnlyTheRecordKnowsCountsAsSeen() {
        let list = list([], loose: ["d"], group: nil)
        #expect(plan(record(dismissed: ["d"]), list, hasSeenGroup: false).closes == ["a", "b", "c"])
        #expect(plan(record(order: ["a", "b", "c", "d"]), list, hasSeenGroup: false).closes == ["a", "b", "c"])
    }

    // MARK: More than a record takes

    /// The host closed `b`, took `c` out, renamed the group and has `d` now. A list that would make the record too
    /// large changes nothing at all, because a part of it could close, reopen or lose a workspace.
    ///
    /// Each of the host's two workspaces counts twice, in the order and as open here, although `d` isn't open yet.
    @Test(arguments: [0, 1])
    func aListThatIsTooLongChangesNothing(tooMany: Int) {
        let closed = Set((0..<(FollowedGroup.maximumIDCount - 7 + tooMany)).map { "closed-\($0)" })
        let old = record(dismissed: closed)
        let plan = plan(old, list(["a", "d"], loose: ["c"], group: group(name: "Shop")))
        guard tooMany == 0 else {
            expectNothing(plan, keeping: old)
            return
        }
        #expect(plan.closes == ["b"])
        #expect(plan.leaves == ["c"])
        #expect(plan.opens == ["d"])
        #expect(plan.name == "Shop")
        #expect(plan.record.dismissed == closed)
        // Also once `d` is open, or the user closed it before it was in the group.
        var stored = plan.record
        stored.opened.insert("d")
        #expect(stored.fitsLimits)
    }

    /// Nothing is there yet, so there must be no group either.
    @Test func aGroupThatIsTooLargeOpensNothing() {
        let new = FollowedGroup(hostID: "host", groupID: "G", name: "Website")
        let list = list((0...(FollowedGroup.maximumIDCount / 2)).map { "w\($0)" })
        let plan = plan(new, list, members: [], joinable: ["w1"], elsewhere: ["w2"])
        expectNothing(plan, keeping: new, order: [])
    }

    @Test(arguments: [0, 1])
    func anIDThatIsTooLongChangesNothing(tooMany: Int) {
        let long = String(repeating: "x", count: FollowedGroup.maximumIDLength + tooMany)
        let member = plan(list(["a", "b", long])), header = plan(list(["a", "b"], group: group(header: long)))
        guard tooMany == 0 else {
            expectNothing(member)
            expectNothing(header)
            return
        }
        #expect(member.closes == ["c"])
        #expect(member.opens == [long])
        #expect(header.closes == ["c"])
        // Outside the group, it is never stored.
        #expect(plan(list(["a", "b"], loose: [long + "x"])).closes == ["c"])
    }

    @Test func aRecordFitsUnlessItHasTooManyIDsOrALongOne() {
        #expect(record(dismissed: ["d"]).fitsLimits)
        let long = String(repeating: "x", count: FollowedGroup.maximumIDLength + 1)
        #expect(!record(header: long).fitsLimits)
        #expect(!record(order: [long]).fitsLimits)
        #expect(!record(opened: [long]).fitsLimits)
        #expect(!record(dismissed: [long]).fitsLimits)
        let many = Set((0..<(FollowedGroup.maximumIDCount - 6)).map(String.init))
        #expect(record(dismissed: many).fitsLimits)
        #expect(!record(dismissed: many.union(["d"])).fitsLimits)
    }
}
