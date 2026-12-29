import AppKit
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import OSLog

/// Fork: opens groups of paired hosts, and single workspaces that may belong to one.
///
/// Everything for one host runs in turn, because two at once could open a workspace twice. The user can
/// close, move or ungroup anything while a workspace opens, so after every wait the local group is read
/// again, and ``FollowedGroupPlan`` decides again what is missing.
@MainActor
final class RemoteMacGroupFollower {
    /// A group that is being filled. It is made only once its first workspace is open.
    private struct Work {
        let provider: DeviceSurfaceProvider
        /// The window that has the group or will get it.
        var manager: TabManager
        /// The local group, once there is one.
        var group: UUID?
        /// What the group follows, as last stored with it.
        var record: FollowedGroup
        /// The host's last list from a connection that worked, with the names to show.
        var list: HostGroupList
        var names: [String: String]
        /// The workspaces that were tried. None is tried twice.
        var tried: Set<String> = []
        var opened: Set<String> = []
        var failed: [String] = []
        var firstError: (any Error)?
    }

    private static let log = Logger(subsystem: "dev.cmux", category: "remote-mac-groups")

    private let catalog: SurfaceCatalog
    private let managers: @MainActor () -> [TabManager]
    private let windowLimit: Int
    /// The end of each host's queue.
    private var turns: [RemoteMacID: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - managers: All windows.
    ///   - windowLimit: How many workspaces a window can hold.
    init(
        catalog: SurfaceCatalog, managers: @escaping @MainActor () -> [TabManager],
        windowLimit: Int = SessionPersistencePolicy.maxWorkspacesPerWindow
    ) {
        self.catalog = catalog
        self.managers = managers
        self.windowLimit = windowLimit
    }

    // MARK: Opening

    /// Opens the group, or selects it and brings back what was closed or moved out of it here.
    ///
    /// It goes on when the caller is canceled.
    ///
    /// - Parameters:
    ///   - manager: The window for a group that isn't open yet.
    ///   - progress: Hears how many of the workspaces that have to open are done.
    /// - Throws: When no workspace opened. There is no new group then.
    func open(
        groupID: String, on host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager,
        progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void
    ) async throws -> RemoteMacGroupOpening {
        // Whatever the user selects from now on stays selected.
        let selection = (place(ofGroup: groupID, on: host.id)?.manager ?? manager).selectedTabId
        return try await inTurn(for: host.id) { [self] in
            guard var work = await work(on: groupID, of: host, provider: provider, in: manager) else {
                throw DeviceLinkError.notConnected
            }
            guard let group = work.list.group else { throw RemoteMacHosts.Failure.workspaceNotFound }
            bringBackMissing(&work)
            var hasSelected = false
            await fill(&work) { work, waiting in
                if !hasSelected { hasSelected = selectHeader(of: work, insteadOf: selection) }
                let total = work.tried.count + waiting
                if total > 0 { progress(work.tried.count, total) }
            }
            guard let place = place(of: work.group) else {
                // The user closed or ungrouped it, unless it never came to be.
                guard work.group == nil, work.opened.isEmpty else {
                    return RemoteMacGroupOpening(groupID: nil, failed: work.failed)
                }
                throw work.firstError ?? SurfaceCatalogError.nothingToOpen(group.name)
            }
            if !hasSelected, place.manager.selectedTabId == selection {
                place.manager.selectWorkspaceGroupAnchor(for: place.group.id)
                hasSelected = true
            }
            // With failures, the Connect window stays in front and names them.
            if hasSelected, work.failed.isEmpty, !isUserElsewhere,
               let header = place.manager.workspaceGroupAnchor(for: place.group.id),
               place.manager.selectedTabId == header.id {
                focus(header)
            }
            return RemoteMacGroupOpening(groupID: place.group.id, failed: work.failed)
        }
    }

    /// Opens one workspace now, unless it is open. If its group is followed here, it goes into that group,
    /// also after it was closed here.
    ///
    /// - Parameter select: Whether to select it and give it the focus, in whichever window it is.
    /// - Returns: The workspace here.
    func show(
        workspaceID: String, on host: PairedHost, provider: DeviceSurfaceProvider, select: Bool
    ) async throws -> UUID {
        try await inTurn(for: host.id) { [self] in
            guard provider.link.isConnected else { throw DeviceLinkError.notConnected }
            if let open = openView(of: workspaceID, on: host.id, machine: provider.machine) {
                if select { focus(open) }
                return open.id
            }
            if !hasTerminals(workspaceID, provider) {
                // It may be new. An old list would make a second terminal on the host.
                await provider.link.fetchNow()
            }
            guard let workspace = provider.info.remoteWorkspaces?.first(where: { $0.id == workspaceID }) else {
                throw provider.link.isConnected ? RemoteMacHosts.Failure.workspaceNotFound : DeviceLinkError.notConnected
            }
            let groupID = provider.link.mirror.workspaces.orderedRecords.first { $0.id == workspaceID }?.groupID
            guard let groupID, let place = place(ofGroup: groupID, on: host.id) else {
                return try await TerminalController.openExistingRemoteWorkspace(
                    workspace, machine: provider.machine, provider: provider, catalog: catalog, focus: select
                ).workspaceID
            }
            // Without a current list it couldn't join its group.
            guard var work = await work(on: groupID, of: host, provider: provider, in: place.manager) else {
                throw DeviceLinkError.notConnected
            }
            // The user asks for this one, so an empty one gets a terminal, as without a group.
            guard let id = try await openWorkspace(workspace, for: work, focus: select, makesTerminal: true) else {
                throw CancellationError()
            }
            refresh(&work)
            bringBack([workspaceID], &work)
            _ = settle(&work)
            return id
        }
    }

    // MARK: Turns

    /// Runs the work after everything that was asked for this host before.
    private func inTurn<Value: Sendable>(
        for id: RemoteMacID, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let previous = turns[id]
        let turn = Task {
            await previous?.value
            return try await work()
        }
        turns[id] = Task { _ = await turn.result }
        return try await turn.value
    }

    // MARK: Filling a group

    /// Looks up a group on this Mac and what the host has now.
    ///
    /// - Parameter manager: The window for a group that isn't open yet.
    /// - Returns: Nil without a list from this connection.
    private func work(
        on groupID: String, of host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager
    ) async -> Work? {
        if provider.link.terminalList != .current { await provider.link.fetchNow() }
        guard provider.link.isConnected, provider.link.terminalList == .current else { return nil }
        let list = HostGroupList(groupID: groupID, mirror: provider.link.mirror)
        let place = place(ofGroup: groupID, on: host.id)
        var work = Work(
            provider: provider, manager: place?.manager ?? manager, group: place?.group.id,
            record: place?.group.follows
                ?? FollowedGroup(hostID: host.id.hex, groupID: groupID, name: list.group?.name ?? ""),
            list: list, names: [:]
        )
        refresh(&work)
        return work
    }

    /// Takes over the host's list, unless the connection ended. The last list then stays.
    private func refresh(_ work: inout Work) {
        guard work.provider.link.isConnected, work.provider.link.terminalList == .current else { return }
        let mirror = work.provider.link.mirror
        work.list = HostGroupList(groupID: work.record.groupID, mirror: mirror)
        for record in mirror.workspaces.orderedRecords {
            work.names[record.id] = RemoteMacConnectRow.shownName(of: DeviceWorkspaceProjection.remoteWorkspace(record))
        }
    }

    /// Opens what is missing, one after another, and settles each one before the next.
    ///
    /// - Parameter afterEachStep: Runs before each workspace and at the end, with how many still have to open.
    private func fill(_ work: inout Work, afterEachStep: (_ work: Work, _ waiting: Int) -> Void) async {
        while let plan = settle(&work) {
            let waiting = plan.opens.filter { !work.tried.contains($0) }
            afterEachStep(work, waiting.count)
            guard let next = waiting.first else { return }
            work.tried.insert(next)
            await open(next, &work)
            refresh(&work)
        }
    }

    /// Brings the local group in line with the host, as far as that needs no wait and removes nothing.
    ///
    /// A workspace that was opened for the group joins it here, at its place in the order. The first one
    /// makes the group.
    ///
    /// - Returns: What is left to do, or nil when the local group is gone.
    private func settle(_ work: inout Work) -> FollowedGroupPlan? {
        if let group = work.group {
            guard let place = place(of: group), let follows = place.group.follows,
                  follows.hostID == work.record.hostID, follows.groupID == work.record.groupID else { return nil }
            work.manager = place.manager
            work.record = follows
        }
        let machine = work.provider.machine
        let manager = work.manager
        let plan = FollowedGroupPlan(
            record: work.record, list: work.list,
            view: FollowedGroupView(
                of: work.group, following: work.record, in: manager, among: managers(), machine: machine,
                list: work.list, catalog: catalog
            ),
            // Nothing opens without the group in a list from this connection.
            hasSeenGroup: true
        )

        let views = manager.hostViews(of: machine, in: catalog)
        let joining = plan.joins.compactMap { id in
            views.first { $0.workspace.groupId == nil && $0.shows == [id] }?.workspace.id
        }
        if work.group == nil {
            guard !joining.isEmpty else { return plan }
            work.group = manager.createWorkspaceGroup(
                name: work.list.group?.name ?? "", childWorkspaceIds: joining, selectAnchor: false,
                collapseSidebarSelection: false
            )
        }
        guard let group = work.group else { return plan }
        for id in joining { manager.addWorkspaceToGroup(workspaceId: id, groupId: group) }
        if let name = plan.name { manager.renameWorkspaceGroup(groupId: group, name: name) }
        if let icon = plan.icon { manager.setWorkspaceGroupIcon(groupId: group, symbol: icon) }

        // A workspace can be open more than once.
        var members: [String: [UUID]] = [:]
        for view in views where view.workspace.groupId == group {
            if view.shows.count == 1, let id = view.shows.first { members[id, default: []].append(view.workspace.id) }
        }
        if let header = plan.header.flatMap({ members[$0]?.first }) {
            manager.setWorkspaceGroupAnchor(groupId: group, workspaceId: header)
        }
        manager.arrangeMembers(groupId: group, order: plan.order.flatMap { members[$0] ?? [] })

        work.record = plan.record
        work.record.opened.formUnion(plan.joins.filter { members[$0] != nil })
        // Nothing left or closed here yet, and the next plan has to know that.
        work.record.opened.formUnion(plan.leaves + plan.closes)
        manager.setFollowedGroup(groupId: group, work.record)
        return plan
    }

    /// Lets the next plan open what is in the host's group but not in the local one.
    private func bringBackMissing(_ work: inout Work) {
        bringBack(Set(work.list.workspaces.filter { $0.groupID == work.record.groupID }.map(\.id)), &work)
    }

    /// Forgets that these workspaces were closed or moved out here. A member stays what it is.
    private func bringBack(_ ids: Set<String>, _ work: inout Work) {
        guard let group = work.group, let place = place(of: group), var record = place.group.follows else { return }
        let members = place.manager.hostViews(of: work.provider.machine, in: catalog)
            .filter { $0.workspace.groupId == group && $0.shows.count == 1 }
            .reduce(into: Set<String>()) { $0.formUnion($1.shows) }
        let missing = ids.subtracting(members)
        record.dismissed.subtract(missing)
        // One that was closed since the last plan is still among the opened ones.
        record.opened.subtract(missing)
        // Another member took its place when it went. The next plan makes it the header again.
        if let header = record.header, missing.contains(header) { record.header = nil }
        work.record = record
        place.manager.setFollowedGroup(groupId: group, record)
    }

    // MARK: Opening a workspace

    /// Opens one of the group's workspaces in the background, and notes how it went.
    private func open(_ id: String, _ work: inout Work) async {
        do {
            guard work.provider.link.isConnected else { throw DeviceLinkError.notConnected }
            guard work.manager.tabs.count < windowLimit else {
                throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: windowLimit)
            }
            guard let workspace = work.provider.info.remoteWorkspaces?.first(where: { $0.id == id }) else {
                throw RemoteMacHosts.Failure.workspaceNotFound
            }
            if try await openWorkspace(workspace, for: work, focus: false, makesTerminal: false) != nil {
                work.opened.insert(id)
            } else {
                dismiss(id, &work)
            }
        } catch {
            // The user closed or ungrouped the group, so nothing more was made for it.
            if let group = work.group, place(of: group) == nil { return }
            // Its last terminal ended while it was opening, or it closed. That is no failure, and it
            // opens when it has a terminal again. Only a current list can say so.
            if work.provider.link.isConnected, work.provider.link.terminalList == .current,
               !hasTerminals(id, work.provider) { return }
            Self.log.error("a workspace of a followed group didn't open: \(String(describing: type(of: error)), privacy: .public)")
            work.failed.append(work.names[id] ?? "")
            work.firstError = work.firstError ?? error
        }
    }

    /// Whether the host's workspace is open there and has a terminal, as far as this Mac knows.
    private func hasTerminals(_ id: String, _ provider: DeviceSurfaceProvider) -> Bool {
        provider.link.mirror.workspaces.orderedRecords.first { $0.id == id }?.terminals.isEmpty == false
    }

    /// Remembers that the user closed a workspace before it got into the group.
    private func dismiss(_ id: String, _ work: inout Work) {
        work.record.dismissed.insert(id)
        guard let group = work.group, let place = place(of: group), var record = place.group.follows else { return }
        record.dismissed.insert(id)
        place.manager.setFollowedGroup(groupId: group, record)
    }

    /// Opens a workspace of the host as a new one in the group's window. It is in no group yet.
    ///
    /// - Parameter makesTerminal: Whether the host makes a terminal in a workspace without one.
    /// - Returns: Nil when the user closed the new workspace right away.
    private func openWorkspace(
        _ workspace: SurfaceRemoteWorkspace, for work: Work, focus: Bool, makesTerminal: Bool
    ) async throws -> UUID? {
        var made: Workspace?
        var host = SurfaceCatalog.NewWorkspaceHost.app
        host.create = { [weak manager = work.manager, group = work.group] title, focus in
            // The user can close the window or the group while the host answers.
            guard let manager, group == nil || self.place(of: group) != nil,
                  let new = manager.addWorkspaceIfActive(
                      title: title, titleSource: .auto, select: focus, autoWelcomeIfNeeded: false
                  ) else { throw CancellationError() }
            made = new
            return (new.id, new.focusedPanelId)
        }
        do {
            let id = try await TerminalController.openExistingRemoteWorkspace(
                workspace, machine: work.provider.machine, provider: work.provider, catalog: catalog, focus: focus,
                host: host, makesTerminal: makesTerminal
            ).workspaceID
            return isOpen(id) ? id : nil
        } catch {
            guard let made else { throw error }
            guard isOpen(made.id) else { return nil }
            // It has only the shell that every new workspace starts with.
            if made.panels.count <= 1 { made.owningTabManager?.closeWorkspace(made, recordHistory: false) }
            throw error
        }
    }

    private func isOpen(_ id: UUID) -> Bool {
        managers().contains { $0.tabs.contains { $0.id == id } }
    }

    // MARK: Finding and selecting

    private func place(of group: UUID?) -> (manager: TabManager, group: WorkspaceGroup)? {
        firstGroup { $0.id == group }
    }

    /// The local group that follows a host's group.
    private func place(ofGroup groupID: String, on host: RemoteMacID) -> (manager: TabManager, group: WorkspaceGroup)? {
        firstGroup { $0.follows?.hostID == host.hex && $0.follows?.groupID == groupID }
    }

    private func firstGroup(where matches: (WorkspaceGroup) -> Bool) -> (manager: TabManager, group: WorkspaceGroup)? {
        for manager in managers() {
            if let group = manager.workspaceGroups.first(where: matches) { return (manager, group) }
        }
        return nil
    }

    /// Where a workspace of the host is open: in a group that follows the host, or else as itself, or else
    /// among tabs of other workspaces.
    private func openView(of workspaceID: String, on host: RemoteMacID, machine: SurfaceMachineID) -> Workspace? {
        let views = managers().flatMap { manager in
            manager.hostViews(of: machine, in: catalog).filter { $0.shows.contains(workspaceID) }.map { view in
                let group = manager.workspaceGroups.first { $0.id == view.workspace.groupId }
                return (view.workspace, isFollowing: group?.follows?.hostID == host.hex, isAlone: view.shows.count == 1)
            }
        }
        return (views.first { $0.isFollowing && $0.isAlone } ?? views.first { $0.isAlone } ?? views.first)?.0
    }

    /// Selects the group's header if it is the host's, and the user has selected nothing else meanwhile.
    private func selectHeader(of work: Work, insteadOf selection: UUID?) -> Bool {
        guard let header = work.record.header, let group = work.group, work.manager.selectedTabId == selection,
              let anchor = work.manager.workspaceGroupAnchor(for: group),
              work.manager.hostViews(of: work.provider.machine, in: catalog)
                  .contains(where: { $0.workspace === anchor && $0.shows == [header] }) else { return false }
        work.manager.selectWorkspace(anchor)
        return true
    }

    /// Whether the user went on to a terminal window or another app while a group opened. Then no window
    /// comes to the front.
    private var isUserElsewhere: Bool {
        guard NSApp.isActive, let window = NSApp.keyWindow else { return true }
        return AppDelegate.shared?.contextForMainTerminalWindow(window) != nil
    }

    /// Selects a workspace and gives it the focus, also in another window.
    private func focus(_ workspace: Workspace) {
        guard let panel = workspace.focusedPanelId else {
            workspace.owningTabManager?.selectWorkspace(workspace)
            return
        }
        SurfacePaneFactory.focus(panelID: panel, in: workspace.id)
    }
}
