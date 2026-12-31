import AppKit
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import OSLog

/// Fork: opens groups of paired hosts, and single workspaces that may belong to one, and keeps the groups in
/// step with the host. `RemoteMacGroupFollower+Following` has the second part.
///
/// Everything for one host runs in turn, because two at once could open a workspace twice. The user can
/// close, move or ungroup anything while a workspace opens, so after every wait the local group is read
/// again, and ``FollowedGroupPlan`` decides again what is missing.
@MainActor
final class RemoteMacGroupFollower {
    typealias Work = RemoteMacGroupWork
    typealias Place = (manager: TabManager, group: WorkspaceGroup)
    private typealias Opened = (id: UUID, panel: UUID?)

    private static let log = Logger(subsystem: "dev.cmux", category: "remote-mac-groups")

    let catalog: SurfaceCatalog
    let managers: @MainActor () -> [TabManager]
    private let windowLimit: Int
    private let savedGroups: @MainActor () -> SavedWorkspaceGroupController?
    private let isUserElsewhere: @MainActor () -> Bool
    let turns: RemoteMacTurnQueue
    /// What is known from each host's current connection.
    var memories: [RemoteMacID: RemoteMacConnectionMemory] = [:]
    /// The hosts for which a pass waits for its turn, with what it will ask. One pass is enough for any number
    /// of changes.
    var waitingPasses: [RemoteMacID: DeviceSurfaceProvider] = [:]

    /// - Parameters:
    ///   - managers: All windows.
    ///   - windowLimit: How many workspaces a window can hold.
    ///   - savedGroups: Opens the closed copy of a group that is saved.
    ///   - isUserElsewhere: See ``RemoteMacWindows/isUserElsewhere``.
    ///   - whenWindowsAreRestored: Returns once the windows are back after a start. Nothing is opened, closed
    ///     or decided before, because a workspace that isn't back yet would count as closed by the user.
    ///     Every later restore is over before anything else can run.
    init(
        catalog: SurfaceCatalog, managers: @escaping @MainActor () -> [TabManager],
        windowLimit: Int = SessionPersistencePolicy.maxWorkspacesPerWindow,
        savedGroups: @escaping @MainActor () -> SavedWorkspaceGroupController? = { nil },
        isUserElsewhere: @escaping @MainActor () -> Bool = { RemoteMacAppWindows().isUserElsewhere },
        whenWindowsAreRestored: @escaping @MainActor () async -> Void = {}
    ) {
        self.catalog = catalog
        self.managers = managers
        self.windowLimit = windowLimit
        self.savedGroups = savedGroups
        self.isUserElsewhere = isUserElsewhere
        turns = RemoteMacTurnQueue(whenReady: whenWindowsAreRestored)
    }

    // MARK: Opening

    /// Opens the group, or selects it and brings back what was closed or moved out of it here. If the group isn't
    /// open but saved, its copy opens.
    ///
    /// It goes on when the caller is canceled.
    ///
    /// - Parameters:
    ///   - manager: The window for a group that isn't open yet.
    ///   - new: The same window, if it was made for this.
    ///   - progress: Hears how many of the workspaces that have to open are done.
    /// - Throws: When no workspace opened, for a reason that isn't one workspace's own. There is no new group then.
    ///   A saved copy that opened is no failure, even if the connection ends right after. Its workspaces wait for
    ///   the host.
    func open(
        groupID: String, on host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager,
        new: RemoteMacNewWindow? = nil,
        progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void
    ) async throws -> RemoteMacGroupOpening {
        // Whatever the user selects from now on stays selected.
        let selection = (place(ofGroup: groupID, on: host.id)?.manager ?? manager).selectedTabId
        return try await turns.add(for: host.id) { [self] in
            let known = place(ofGroup: groupID, on: host.id) != nil
            guard var work = await work(on: groupID, of: host.id, provider: provider, in: manager) else {
                throw DeviceLinkError.notConnected
            }
            // The user closed or ungrouped it during the wait. A new one would undo that.
            if known, work.group == nil { return RemoteMacGroupOpening(groupID: nil, failed: []) }
            guard let group = work.list.group else { throw RemoteMacHosts.Failure.groupNotFound }
            if work.group == nil, try await openSavedCopy(of: groupID, on: host.id, in: manager) {
                let known = place(ofGroup: groupID, on: host.id) != nil
                if let current = await self.work(on: groupID, of: host.id, provider: provider, in: manager) {
                    work = current
                    if known, work.group == nil { return RemoteMacGroupOpening(groupID: nil, failed: []) }
                } else {
                    // The connection has ended. The list from before still says what belongs to the group.
                    work.group = place(ofGroup: groupID, on: host.id)?.group.id
                }
            }
            bringBackMissing(&work)
            var hasSelected = false
            await fill(&work) { work, waiting in
                if !hasSelected { hasSelected = selectHeader(of: work, insteadOf: selection) }
                new?.closeFirstWorkspace()
                let total = work.tried.count + waiting
                if total > 0 { progress(work.tried.count, total) }
            }
            // The user hears about what failed, so it isn't tried again before the host sends something new.
            // What has to leave or close is still to do.
            if let plan = plan(for: &work), !plan.removesAnything { noteSettled(work) }
            followLater(host.id, provider: provider)
            guard let place = place(of: work.group) else {
                // The user closed or ungrouped it, unless it never came to be.
                guard work.group == nil, work.opened.isEmpty else {
                    return RemoteMacGroupOpening(groupID: nil, failed: work.failed, windowLimit: work.windowLimit)
                }
                return try nothingOpened(work, of: group)
            }
            if !hasSelected, place.manager.selectedTabId == selection {
                place.manager.selectWorkspaceGroupAnchor(for: place.group.id)
                hasSelected = true
            }
            // With failures, the Connect window stays in front and names them.
            if hasSelected, work.failed.isEmpty, mayTakeKeyboard,
               let header = place.manager.workspaceGroupAnchor(for: place.group.id),
               place.manager.selectedTabId == header.id {
                new?.closeFirstWorkspace()
                focus(header)
            }
            return RemoteMacGroupOpening(groupID: place.group.id, failed: work.failed, windowLimit: work.windowLimit)
        }.value
    }

    /// Opens the closed copy that follows this group, in the background. With more than one, it is the newest.
    ///
    /// A copy that can't be read stays as it is, and there is a new group then.
    ///
    /// - Returns: Whether there was one that could be read.
    /// - Throws: ``SavedWorkspaceGroupError`` when the window is full, or something else is being done with the copy.
    private func openSavedCopy(of groupID: String, on host: RemoteMacID, in manager: TabManager) async throws -> Bool {
        // Most groups aren't saved, and the list reads all files.
        guard let savedGroups = savedGroups(), !savedGroups.saver.savedIds.isEmpty,
              let (copies, openIds) = try? await savedGroups.listingsWithOpenIds() else { return false }
        for copy in copies where !openIds.contains(copy.id) {
            guard let follows = copy.followedGroup, follows.hostID == host.hex, follows.groupID == groupID else { continue }
            do {
                _ = try await savedGroups.open(
                    ids: [copy.id], destination: .window(manager), activate: false, hostInTurn: host.hex
                )
                return true
            } catch SavedWorkspaceGroupError.storage {
                // It was changed or deleted since the list was made.
            }
        }
        return false
    }

    /// Finds out why no workspace of a group opened.
    ///
    /// - Throws: The reason, if it is the same for all of them.
    private func nothingOpened(_ work: Work, of group: HostGroupList.Group) throws -> RemoteMacGroupOpening {
        guard work.failed.isEmpty else {
            guard work.provider.link.isConnected else { throw DeviceLinkError.notConnected }
            if let limit = work.windowLimit { throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: limit) }
            return RemoteMacGroupOpening(groupID: nil, failed: work.failed)
        }
        // The user closed what came up, and knows why there is no group.
        if work.wasClosedHere { return RemoteMacGroupOpening(groupID: nil, failed: []) }
        let view = view(for: work)
        let isElsewhere = work.list.workspaces.contains {
            $0.groupID == work.record.groupID && (view.elsewhere.contains($0.id) || view.releasing.contains($0.id))
        }
        throw isElsewhere ? RemoteMacGroupError.openElsewhere : SurfaceCatalogError.nothingToOpen(group.name)
    }

    /// Opens one workspace now, unless it is open. If its group is followed here, it goes into that group,
    /// also after it was closed here.
    ///
    /// - Parameters:
    ///   - manager: The window for a workspace that isn't open yet and belongs to no followed group.
    ///   - new: The same window, if it was made for this.
    ///   - group: The local group for which the host has just made it. It then opens only there, and gets no
    ///     terminal of its own, because the host has made one already.
    ///   - select: Whether to select it and give it the focus, in whichever window it is.
    /// - Returns: The workspace here.
    /// - Throws: ``RemoteMacGroupError/closedHere`` when the user closed it, or its window, while it was opening.
    func show(
        workspaceID: String, on host: PairedHost, provider: DeviceSurfaceProvider, in manager: TabManager,
        new: RemoteMacNewWindow? = nil, onlyIn group: UUID? = nil, select: Bool
    ) async throws -> UUID {
        // Whatever the user selects from now on stays selected, also while earlier work goes on.
        let selections = managers().map { (manager: $0, selected: $0.selectedTabId) }
        func hasSelectedNothingElse(in target: TabManager?) -> Bool {
            selections.allSatisfy { window, selected in
                (window !== manager && window !== target) || window.selectedTabId == selected
            }
        }
        return try await turns.add(for: host.id) { [self] in
            guard provider.link.isConnected else { throw DeviceLinkError.notConnected }
            if let open = openView(of: workspaceID, on: host.id, machine: provider.machine) {
                if select, hasSelectedNothingElse(in: open.owningTabManager) { focus(open) }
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
            if let group {
                guard place(of: group)?.group.follows != nil else { throw RemoteMacGroupError.closedHere }
                // The host has taken it out of the group again.
                guard let groupID, place(ofGroup: groupID, on: host.id)?.group.id == group else {
                    throw RemoteMacHosts.Failure.groupNotFound
                }
            }
            guard let groupID, let place = place(ofGroup: groupID, on: host.id) else {
                guard let opened = try await openWorkspace(
                    workspace, from: provider, in: manager, group: nil, makesTerminal: true
                ) else { throw RemoteMacGroupError.closedHere }
                if select, hasSelectedNothingElse(in: manager) { self.select(opened, new: new) }
                return opened.id
            }
            // Without a current list it couldn't join its group.
            guard var work = await work(on: groupID, of: host.id, provider: provider, in: place.manager) else {
                throw DeviceLinkError.notConnected
            }
            // The user closed or ungrouped it during the wait. A new one would undo that.
            guard work.group != nil else { throw RemoteMacGroupError.closedHere }
            // The user asks for this one, so an empty one gets a terminal, as without a group.
            guard let opened = try await openWorkspace(
                workspace, from: provider, in: work.manager, group: work.group, makesTerminal: group == nil
            ) else { throw RemoteMacGroupError.closedHere }
            refresh(&work)
            bringBack([workspaceID], &work)
            _ = settle(&work)
            followLater(host.id, provider: provider)
            if select, hasSelectedNothingElse(in: work.manager) { self.select(opened, new: new) }
            return opened.id
        }.value
    }

    // MARK: Filling a group

    /// Looks up a group on this Mac and what the host has now.
    ///
    /// - Parameter manager: The window for a group that isn't open yet.
    /// - Returns: Nil without a list from this connection.
    func work(
        on groupID: String, of host: RemoteMacID, provider: DeviceSurfaceProvider, in manager: TabManager
    ) async -> Work? {
        if provider.link.terminalList != .current { await provider.link.fetchNow() }
        guard isCurrent(provider.link) else { return nil }
        let list = list(of: groupID, provider)
        let place = place(ofGroup: groupID, on: host)
        var work = Work(
            host: host, provider: provider, manager: place?.manager ?? manager, group: place?.group.id,
            record: place?.group.follows ?? FollowedGroup(hostID: host.hex, groupID: groupID, name: list.group?.name ?? ""),
            list: list
        )
        refresh(&work)
        return work
    }

    /// Takes over the host's list, unless the connection ended. The last list then stays.
    func refresh(_ work: inout Work) {
        let link = work.provider.link
        guard isCurrent(link) else { return }
        work.list = list(of: work.record.groupID, work.provider)
        work.isWhole = work.fetched == link.listPosition
        noteSeen(work.record, in: work.list, from: work.host)
        for record in link.mirror.workspaces.orderedRecords {
            work.names[record.id] = RemoteMacConnectRow.shownName(of: DeviceWorkspaceProjection.remoteWorkspace(record))
        }
    }

    /// Whether the host sent its list on this connection.
    func isCurrent(_ link: DeviceLink) -> Bool { link.isConnected && link.terminalList == .current }

    func list(of groupID: String, _ provider: DeviceSurfaceProvider) -> HostGroupList {
        HostGroupList(groupID: groupID, mirror: provider.link.mirror)
    }

    /// Opens what is missing, one after another, and settles each one before the next.
    ///
    /// Once the window is full or the host's list isn't current any more, all that is left has failed. A host can
    /// list thousands and hang up, and looking at each one would block this Mac. With a current list, every
    /// workspace of the plan is in it.
    ///
    /// - Parameter afterEachStep: Runs before each workspace and at the end, with how many still have to open.
    func fill(_ work: inout Work, afterEachStep: (_ work: Work, _ waiting: Int) -> Void) async {
        // The user can have made room since the last time.
        work.windowLimit = nil
        while let plan = settle(&work) {
            let waiting = plan.opens.filter { !work.tried.contains($0) }
            // The user closed the window before the group was there, and knows why nothing more opens.
            if !waiting.isEmpty, !hasWindow(work) {
                work.wasClosedHere = true
                return
            }
            if work.windowLimit != nil || !isCurrent(work.provider.link) {
                work.tried.formUnion(waiting)
                work.failed += waiting.map { work.names[$0] ?? "" }
                return afterEachStep(work, 0)
            }
            afterEachStep(work, waiting.count)
            guard let next = waiting.first else { return }
            work.tried.insert(next)
            await open(next, &work)
            refresh(&work)
        }
    }

    /// Works out what is left to do for the local group as it is now.
    ///
    /// - Returns: Nil when the local group is gone or doesn't follow the host's any more.
    func plan(for work: inout Work) -> FollowedGroupPlan? {
        // One can have come back with a window while the first workspace opened. There must be no second one.
        if work.group == nil { work.group = place(ofGroup: work.record.groupID, on: work.host)?.group.id }
        if let group = work.group {
            guard let place = place(of: group), let follows = place.group.follows,
                  follows.hostID == work.record.hostID, follows.groupID == work.record.groupID else { return nil }
            work.manager = place.manager
            work.record = follows
        }
        return FollowedGroupPlan(
            record: work.record, list: work.list, view: view(for: work),
            hasSeenGroup: memories[work.host]?.seenGroups.contains(work.record.groupID) == true
        )
    }

    private func view(for work: Work) -> FollowedGroupView {
        FollowedGroupView(
            of: work.group, following: work.record, in: work.manager, among: managers(),
            machine: work.provider.machine, list: work.list, catalog: catalog
        )
    }

    /// Brings the local group in line with the host, as far as that needs no wait and removes nothing.
    ///
    /// A workspace that was opened for the group joins it here, at its place in the order. The first one
    /// makes the group.
    ///
    /// - Returns: What is left to do, or nil when the local group is gone.
    func settle(_ work: inout Work) -> FollowedGroupPlan? {
        guard let plan = plan(for: &work) else { return nil }
        let machine = work.provider.machine
        let manager = work.manager
        let views = manager.hostViews(of: machine, in: catalog)
        let joining = plan.joins.compactMap { id in
            views.first { $0.workspace.groupId == nil && $0.contents.view == id }?.workspace.id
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
            guard let id = view.contents.view else { continue }
            members[id, default: []].append(view.workspace.id)
            // It is the group's view of it from now on, also once the user adds a tab of this Mac.
            view.workspace.cloudBindingState.viewedHostWorkspace = HostWorkspaceReference(
                hostID: work.record.hostID, workspaceID: id
            )
        }
        if let header = plan.header.flatMap({ members[$0]?.first }) {
            manager.setWorkspaceGroupAnchor(groupId: group, workspaceId: header)
        }
        manager.arrangeMembers(groupId: group, order: plan.order.flatMap { members[$0] ?? [] })

        work.record = plan.record
        work.record.opened.formUnion(plan.joins.filter { members[$0] != nil })
        // Nothing left or closed here yet, and whoever plans next has to know that, also after a crash.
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
            .filter { $0.workspace.groupId == group }.compactMap(\.contents.view)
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
        guard hasWindow(work) else {
            work.wasClosedHere = true
            return
        }
        do {
            guard work.provider.link.isConnected else { throw DeviceLinkError.notConnected }
            guard work.manager.tabs.count < windowLimit else {
                work.windowLimit = windowLimit
                throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: windowLimit)
            }
            guard let workspace = work.provider.info.remoteWorkspaces?.first(where: { $0.id == id }) else {
                throw RemoteMacHosts.Failure.workspaceNotFound
            }
            if try await openWorkspace(
                workspace, from: work.provider, in: work.manager, group: work.group, makesTerminal: false
            ) != nil {
                work.opened.insert(id)
            } else {
                work.wasClosedHere = true
                dismiss(id, &work)
            }
        } catch {
            // The user closed or ungrouped the group, so nothing more was made for it.
            if let group = work.group, place(of: group) == nil { return }
            // The user closed the window before the group was there.
            guard hasWindow(work) else {
                work.wasClosedHere = true
                return
            }
            // Its last terminal ended while it was opening, or it closed. That is no failure, and it
            // opens when it has a terminal again. Only a current list can say so.
            if isCurrent(work.provider.link), !hasTerminals(id, work.provider) { return }
            Self.log.error("a workspace of a followed group didn't open: \(String(describing: type(of: error)), privacy: .public)")
            work.failed.append(work.names[id] ?? "")
        }
    }

    private func hasWindow(_ work: Work) -> Bool {
        managers().contains { $0 === work.manager }
    }

    /// Whether the host's workspace is open there and has a terminal, as far as this Mac knows.
    private func hasTerminals(_ id: String, _ provider: DeviceSurfaceProvider) -> Bool {
        provider.link.mirror.workspaces.orderedRecords.first { $0.id == id }?.terminals.isEmpty == false
    }

    /// Remembers that the user closed a workspace before it got into the group.
    ///
    /// This needs no check of the record's size. The plan that opened the workspace counted it already.
    private func dismiss(_ id: String, _ work: inout Work) {
        work.record.dismissed.insert(id)
        guard let group = work.group, let place = place(of: group), var record = place.group.follows else { return }
        record.dismissed.insert(id)
        place.manager.setFollowedGroup(groupId: group, record)
    }

    /// Opens a workspace of the host as a new one, in the background. It is in no group yet.
    ///
    /// - Parameters:
    ///   - group: The local group that it is for. Without it, nothing is made any more once the group is gone.
    ///   - makesTerminal: Whether the host makes a terminal in a workspace without one.
    /// - Returns: The workspace here and its first tab, or nil when the user closed it right away.
    /// - Throws: ``RemoteMacGroupError/closedHere`` when the user closed the window or the group before.
    private func openWorkspace(
        _ workspace: SurfaceRemoteWorkspace, from provider: DeviceSurfaceProvider, in manager: TabManager,
        group: UUID?, makesTerminal: Bool
    ) async throws -> Opened? {
        var made: Workspace?
        var host = SurfaceCatalog.NewWorkspaceHost.app
        host.create = { [weak manager] title, focus in
            // The user can close the window or the group while the host answers.
            guard let manager, group == nil || self.place(of: group) != nil,
                  let new = manager.addWorkspaceIfActive(
                      title: title, titleSource: .auto, select: focus, autoWelcomeIfNeeded: false
                  ) else { throw RemoteMacGroupError.closedHere }
            made = new
            return (new.id, new.focusedPanelId)
        }
        do {
            // Selecting it now would leave another selection behind if it fails, and would take the keyboard
            // from whatever has it by the time the host has answered.
            let opened = try await TerminalController.openExistingRemoteWorkspace(
                workspace, machine: provider.machine, provider: provider, catalog: catalog, focus: false, host: host,
                makesTerminal: makesTerminal
            )
            return isOpen(opened.workspaceID) ? (opened.workspaceID, opened.projections.first?.panelID) : nil
        } catch {
            // A turn is never canceled itself. A request is, when the connection ends.
            let error = error is CancellationError ? DeviceLinkError.notConnected : error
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

    func place(of group: UUID?) -> Place? {
        firstGroup { $0.id == group }
    }

    /// The local group that follows a host's group.
    func place(ofGroup groupID: String, on host: RemoteMacID) -> Place? {
        firstGroup { $0.follows?.hostID == host.hex && $0.follows?.groupID == groupID }
    }

    private func firstGroup(where matches: (WorkspaceGroup) -> Bool) -> Place? {
        for manager in managers() {
            if let group = manager.workspaceGroups.first(where: matches) { return (manager, group) }
        }
        return nil
    }

    /// Where a workspace of the host is open: in a group that follows the host, or else as itself, or else as itself
    /// with tabs of other workspaces that the user moved there. A single tab of it somewhere else doesn't count.
    private func openView(of workspaceID: String, on host: RemoteMacID, machine: SurfaceMachineID) -> Workspace? {
        let views = managers().flatMap { manager in
            manager.hostViews(of: machine, in: catalog).filter {
                $0.contents.view == workspaceID || $0.contents.origin == workspaceID
            }.map { view in
                let group = manager.workspaceGroups.first { $0.id == view.workspace.groupId }
                return (view.workspace, isFollowing: group?.follows?.hostID == host.hex, isView: view.contents.view != nil)
            }
        }
        return (views.first { $0.isFollowing && $0.isView } ?? views.first { $0.isView } ?? views.first)?.0
    }

    /// Selects a workspace that opened in the background and gives it the focus.
    private func select(_ opened: Opened, new: RemoteMacNewWindow?) {
        guard let workspace = Workspace.liveWorkspace(id: opened.id), let manager = workspace.owningTabManager else { return }
        manager.selectWorkspace(workspace)
        new?.closeFirstWorkspace()
        focus(workspace, panel: opened.panel)
    }

    /// Selects the group's header if it is the host's, and the user has selected nothing else meanwhile.
    private func selectHeader(of work: Work, insteadOf selection: UUID?) -> Bool {
        guard let header = work.record.header, let group = work.group, work.manager.selectedTabId == selection,
              let anchor = work.manager.workspaceGroupAnchor(for: group),
              work.manager.hostViews(of: work.provider.machine, in: catalog)
                  .contains(where: { $0.workspace === anchor && $0.contents.view == header }) else { return false }
        work.manager.selectWorkspace(anchor)
        return true
    }

    /// Whether a window may come to the front, and its terminal get the keyboard. Not if the user went on to a
    /// terminal window, a form of the Connect window or another app in the meantime.
    private var mayTakeKeyboard: Bool { !isFormOpen && !isUserElsewhere() }

    /// Whether the Connect window has a form or a question open. What the user types belongs there, and could
    /// be a pairing code.
    private var isFormOpen: Bool {
        NSApp.windows.contains {
            $0.identifier == RemoteMacConnectWindowController.identifier && $0.attachedSheet != nil
        }
    }

    /// Selects a workspace, and gives it the focus unless the user went on to something else. It can be in any window.
    private func focus(_ workspace: Workspace, panel: UUID? = nil) {
        guard mayTakeKeyboard, let panel = panel ?? workspace.focusedPanelId else {
            workspace.owningTabManager?.selectWorkspace(workspace)
            return
        }
        SurfacePaneFactory.focus(panelID: panel, in: workspace.id)
    }
}
