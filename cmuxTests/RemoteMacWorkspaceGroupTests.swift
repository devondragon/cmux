import CMUXMobileCore
import CmuxCloud
import CmuxRemoteMac
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: how a host's workspaces and groups, as it sends them, become the lines of the Connect window.
@MainActor
@Suite struct RemoteMacWorkspaceGroupTests {
    /// The lines below a host: `[name]` for a heading, and `- name` for a workspace below one.
    private func lines(
        _ workspaces: [(name: String, group: String?)], _ groups: [GroupSyncRecord], phase: DeviceLink.Phase = .connected
    ) -> [String] {
        let records = workspaces.enumerated().map { index, workspace in
            WorkspaceSyncRecord(
                id: "workspace-\(index)", windowID: nil, title: workspace.name, currentDirectory: nil,
                isSelected: false, isPinned: false, groupID: workspace.group, preview: nil, previewAt: nil,
                lastActivityAt: 0, hasUnread: false, sortIndex: index, terminals: []
            )
        }
        let row = RemoteMacConnectRow(entry: RemoteMacHosts.Entry(
            host: PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            ),
            phase: phase, failure: nil, workspaces: records.map(DeviceWorkspaceProjection.remoteWorkspace),
            groups: RemoteMacWorkspaceGroup.byWorkspace(records, groups: groups)
        ))
        #expect(row.workspaces.count == (phase == .connected ? workspaces.count : 0))
        return row.sections.flatMap { section in
            (section.group.map { ["[\($0.name)]"] } ?? []) + section.workspaces.map {
                (section.group == nil ? "" : "- ") + $0.name
            }
        }
    }

    private func group(
        _ id: String, _ name: String, anchor: String? = "workspace-0", isCollapsed: Bool = false
    ) -> GroupSyncRecord {
        GroupSyncRecord(
            id: id, name: name, isCollapsed: isCollapsed, isPinned: false, anchorWorkspaceID: anchor, sortIndex: 0
        )
    }

    @Test func withoutGroupsThereAreNoHeadings() {
        #expect(lines([("api server", nil), ("docs", nil)], []) == ["api server", "docs"])
        #expect(lines([], [group("a", "Website")]) == [])
    }

    @Test func aGroupStandsBetweenOtherWorkspaces() {
        // The group's own workspace often has the group's name.
        #expect(
            lines(
                [("api server", nil), ("Website", "a"), ("docs", "a"), ("release notes", nil)],
                [group("a", "Website", anchor: "workspace-1")]
            ) == ["api server", "[Website]", "- Website", "- docs", "release notes"]
        )
        #expect(lines([("docs", "a")], [group("a", "Website")]) == ["[Website]", "- docs"])
    }

    @Test func membersSentApartShareOneHeading() {
        #expect(
            lines(
                [("one", "a"), ("two", nil), ("three", "b"), ("four", "a"), ("five", nil), ("six", "b")],
                [group("b", "Shop"), group("a", "Website")]
            ) == ["[Website]", "- one", "- four", "two", "[Shop]", "- three", "- six", "five"]
        )
    }

    @Test func groupsWithTheSameNameStayApart() {
        #expect(
            lines([("one", "a"), ("two", "b"), ("three", "a")], [group("a", "Website"), group("b", "Website")])
                == ["[Website]", "- one", "- three", "[Website]", "- two"]
        )
    }

    @Test func anUnknownGroupHasNoHeading() {
        let workspaces: [(String, String?)] = [("one", "a"), ("two", "b"), ("three", "a")]
        #expect(lines(workspaces, [group("b", "Shop")]) == ["one", "[Shop]", "- two", "three"])
        #expect(lines(workspaces, []) == ["one", "two", "three"])
    }

    @Test func aGroupWithoutListedWorkspacesHasNoHeading() {
        #expect(lines([("one", nil)], [group("a", "Website", anchor: nil), group("b", "Shop")]) == ["one"])
    }

    @Test func aCollapsedGroupIsListedInFull() {
        #expect(
            lines([("one", "a"), ("two", "a")], [group("a", "Website", isCollapsed: true)])
                == ["[Website]", "- one", "- two"]
        )
    }

    /// The last one has only characters that can't be seen.
    @Test(arguments: ["", " \n", "\u{200B}\u{202E}"])
    func aNameWithNothingToSeeIsNoHeading(_ name: String) {
        #expect(
            lines([("one", "a"), ("two", nil), ("three", "a")], [group("a", name)]) == ["one", "two", "three"]
        )
    }

    @Test func aNameStartsWithItsText() {
        #expect(lines([("one", "a")], [group("a", "\n Website ")]) == ["[Website]", "- one"])
    }

    @Test func aGroupSentTwiceHasOneHeading() {
        #expect(
            lines([("one", "a"), ("two", "a")], [group("a", "Website"), group("a", "Shop")])
                == ["[Shop]", "- one", "- two"]
        )
    }

    @Test(arguments: [DeviceLink.Phase.idle, .connecting(attempt: 1)])
    func aHostThatIsNotConnectedListsNothing(_ phase: DeviceLink.Phase) {
        #expect(lines([("one", "a"), ("two", nil)], [group("a", "Website")], phase: phase) == [])
    }
}
