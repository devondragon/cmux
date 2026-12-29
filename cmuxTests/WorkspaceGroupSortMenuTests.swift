import AppKit
import CmuxNotifications
import CmuxSettings
import CmuxSidebar
import CmuxUpdater
import CmuxWorkspaces
import SwiftUI
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The two sort items in the group header's menu, in the real sidebar with
/// either workspace list.
@MainActor
@Suite("Workspace group sort menu", .serialized)
struct WorkspaceGroupSortMenuTests {
    private static let sortTitle = String(
        localized: "workspaceGroup.contextMenu.sortByName", defaultValue: "Sort Workspaces by Name"
    )
    private static let keepSortedTitle = String(
        localized: "workspaceGroup.contextMenu.keepSortedByName", defaultValue: "Keep Sorted by Name"
    )

    /// Also used by the tests of other items in this menu.
    @MainActor
    final class Sidebar {
        let manager: TabManager
        let window: NSWindow
        /// The row that a Shift-click extends the selection from.
        var lastSelectionIndex: Int? {
            get { lastSelection.index }
            set { lastSelection.index = newValue }
        }
        /// How often SwiftUI built the group header. The AppKit list does not count.
        var headerRedrawCount: Int { redraws.count }
        private let redraws: Redraws
        private let lastSelection: LastSelection
        private let defaults: UserDefaults
        private let suiteName: String
        private let windowId = UUID()

        init(usesAppKitList: Bool, memberTitles: [String]) throws {
            _ = NSApplication.shared
            let suiteName = "WorkspaceGroupSortMenuTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.set(
                CmuxExtensionSidebarSelection.defaultProviderId,
                forKey: CmuxExtensionSidebarSelection.defaultsKey
            )
            let featureFlags = CmuxFeatureFlags(defaults: defaults, remoteFlagValueProvider: { _ in nil })
            featureFlags.setOverride(usesAppKitList, for: CmuxFeatureFlags.appKitSidebarListFlag)
            let manager = TabManager(
                autoWelcomeIfNeeded: false,
                settings: UserDefaultsSettingsClient(defaults: defaults),
                closeTabWarningDefaults: defaults
            )
            var memberIds: [UUID] = []
            for title in ["Header"] + memberTitles {
                let member = try #require(manager.addWorkspaceIfActive(
                    title: title, placementOverride: .end, autoWelcomeIfNeeded: false
                ))
                memberIds.append(member.id)
            }
            _ = manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: memberIds)
            let lastSelection = LastSelection()
            let redraws = Redraws()
            let root = VerticalTabsSidebar(
                updateViewModel: UpdateStateModel(),
                fileExplorerState: FileExplorerState(),
                sessionIndexStore: SessionIndexStore(),
                featureFlags: featureFlags,
                sidebarUnread: SidebarUnreadModel(),
                titlebarControlsLayoutModel: TitlebarControlsLayoutModel(),
                windowId: windowId,
                onSendFeedback: {},
                onToggleSidebar: {},
                onNewTab: {},
                observedWindowReference: WeakWindowReference(),
                chromeBackgroundColor: .black,
                selection: .constant(.tabs),
                selectedTabIds: .constant([]),
                lastSidebarSelectionIndex: Binding(
                    get: { lastSelection.index }, set: { lastSelection.index = $0 }
                ),
                sidebarRenderWorkerClient: .constant(nil)
            )
            .frame(width: 280)
            .environmentObject(manager)
            .environmentObject(CmuxConfigStore())
            .environmentObject(TerminalNotificationStore.shared)
            .environmentObject(SidebarState())
            .environmentObject(SidebarSelectionState())
            .environment(
                \.sidebarLazyContractProbe,
                SidebarLazyContractProbe(groupHeaderRowBody: { redraws.count += 1 })
            )
            .defaultAppStorage(defaults)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 640),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.makeKeyAndOrderFront(nil)
            window.displayIfNeeded()
            self.manager = manager
            self.lastSelection = lastSelection
            self.redraws = redraws
            self.window = window
            self.defaults = defaults
            self.suiteName = suiteName
        }

        func tearDown() {
            window.contentView = nil
            window.close()
            defaults.removePersistentDomain(forName: suiteName)
        }

        var memberTitles: [String] { manager.tabs.filter { $0.groupId != nil }.map(\.title) }

        /// The header's menu as a right click on it opens it, once `isReady` accepts it.
        func headerMenu(where isReady: (NSMenu) -> Bool = { _ in true }) async throws -> NSMenu {
            var latest: NSMenu?
            for _ in 0..<200 {
                SidebarLazyLayoutScaleTests.turnMainRunLoopOnce(layingOut: window)
                await Task.yield()
                if let menu = menuOnTheHeader() {
                    latest = menu
                    if isReady(menu) { return menu }
                }
            }
            return try #require(latest, "No header menu was found")
        }

        /// Drags a workspace's row onto the lower half of another one through the
        /// sidebar's own drop view.
        func drag(_ title: String, below targetTitle: String) async throws {
            let dragged = try #require(manager.tabs.first { $0.title == title })
            let target = try #require(manager.tabs.first { $0.title == targetTitle })
            let dragState = try #require(AppDelegate.shared?.sidebarDragStateRegistry.state(forWindowId: windowId))
            let session = dragState.beginDragging(tabId: dragged.id)
            let pasteboard = NSPasteboard(name: .drag)
            pasteboard.clearContents()
            pasteboard.writeObjects([
                SidebarTabDragPayload(tabId: dragged.id, sessionId: session.id).pasteboardItem()
            ])
            defer {
                pasteboard.clearContents()
                dragState.finishDrag()
            }
            var located: (view: SidebarWorkspaceReorderDropView, point: CGPoint)?
            for _ in 0..<200 where located == nil {
                SidebarLazyLayoutScaleTests.turnMainRunLoopOnce(layingOut: window)
                await Task.yield()
                for view in dropViews(in: window.contentView) {
                    _ = view.draggingEntered(draggingInfo(at: .zero, in: view, pasteboard: pasteboard))
                    guard let frame = view.targets.first(where: {
                        $0.workspaceId == target.id && !$0.isGroupHeader
                    })?.frame else { continue }
                    located = (view, CGPoint(x: frame.midX, y: frame.maxY - 3))
                }
            }
            let (view, point) = try #require(located, "No drop view knows the row \(targetTitle)")
            let sender = draggingInfo(at: point, in: view, pasteboard: pasteboard)
            #expect(view.draggingUpdated(sender) == .move)
            #expect(view.performDragOperation(sender))
            view.concludeDragOperation(sender)
        }

        private func draggingInfo(
            at point: CGPoint, in view: SidebarWorkspaceReorderDropView, pasteboard: NSPasteboard
        ) -> DraggingInfo {
            let local = CGPoint(x: point.x - view.pointOffset.width, y: point.y - view.pointOffset.height)
            return DraggingInfo(window: window, location: view.convert(local, to: nil), pasteboard: pasteboard)
        }

        private func dropViews(in view: NSView?) -> [SidebarWorkspaceReorderDropView] {
            guard let view else { return [] }
            if let dropView = view as? SidebarWorkspaceReorderDropView { return [dropView] }
            return view.subviews.flatMap { dropViews(in: $0) }
        }

        private func menuOnTheHeader() -> NSMenu? {
            guard let content = window.contentView else { return nil }
            let ungroupTitle = String(localized: "workspaceGroup.contextMenu.ungroup", defaultValue: "Ungroup Workspaces")
            for y in stride(from: content.bounds.maxY - 4, to: 0, by: -8) {
                let point = NSPoint(x: 90, y: y)
                guard let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ) else { continue }
                var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
                while let current = view {
                    if let menu = current.menu(for: event) {
                        menu.delegate?.menuNeedsUpdate?(menu)
                        if menu.items.contains(where: { $0.title == ungroupTitle }) { return menu }
                        break
                    }
                    view = current.superview
                }
            }
            return nil
        }
    }

    @MainActor
    private final class LastSelection {
        var index: Int?
    }

    @MainActor
    private final class Redraws {
        var count = 0
    }

    private final class DraggingInfo: NSObject, NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation = .move
        let draggingLocation: NSPoint
        let draggedImageLocation: NSPoint
        let draggedImage: NSImage? = nil
        nonisolated(unsafe) let draggingPasteboard: NSPasteboard
        nonisolated(unsafe) let draggingSource: Any? = nil
        let draggingSequenceNumber = 1
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight: NSSpringLoadingHighlight = .none

        init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
            draggingDestinationWindow = window
            draggingLocation = location
            draggedImageLocation = location
            draggingPasteboard = pasteboard
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions = [],
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try #require(menu.items.first { $0.title == title }, "\(menu.items.map(\.title))")
    }

    /// The caller has to hold on to the menu, because an item does not.
    private func choose(_ item: NSMenuItem) {
        guard let menu = item.menu else {
            Issue.record("The menu of \(item.title) is gone")
            return
        }
        menu.performActionForItem(at: menu.index(of: item))
    }

    /// Turns the option on through the menu and waits for the checkmark.
    private func keepSorted(in sidebar: Sidebar) async throws {
        let menu = try await sidebar.headerMenu()
        choose(try item(Self.keepSortedTitle, in: menu))
        let checked = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.keepSortedTitle && $0.state == .on }
        }
        try #require(try item(Self.keepSortedTitle, in: checked).state == .on)
    }

    @Test(arguments: [true, false])
    func theItemsAreTogetherAndTheCheckmarkFollowsTheOption(usesAppKitList: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["c", "a", "b"])
        defer { sidebar.tearDown() }
        let menu = try await sidebar.headerMenu()
        let sort = try item(Self.sortTitle, in: menu)
        let keepSorted = try item(Self.keepSortedTitle, in: menu)
        #expect(menu.index(of: keepSorted) == menu.index(of: sort) + 1)
        #expect(sort.isEnabled)
        #expect(keepSorted.isEnabled)
        #expect(keepSorted.state == .off)

        choose(sort)
        #expect(sidebar.memberTitles == ["Header", "a", "b", "c"])
        #expect(sidebar.manager.workspaceGroups.first?.keepsSortedByName == false)

        choose(keepSorted)
        #expect(sidebar.manager.workspaceGroups.first?.keepsSortedByName == true)
        let checked = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.keepSortedTitle && $0.state == .on }
        }
        #expect(try item(Self.keepSortedTitle, in: checked).state == .on)

        choose(try item(Self.keepSortedTitle, in: checked))
        #expect(sidebar.manager.workspaceGroups.first?.keepsSortedByName == false)
        let unchecked = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.keepSortedTitle && $0.state == .off }
        }
        #expect(try item(Self.keepSortedTitle, in: unchecked).state == .off)
    }

    /// Fork: `+` and this menu item share one closure. In a group of another Mac it must not make a shell here.
    /// That Mac isn't paired, so all that happens is a message.
    @Test(arguments: [true, false], [true, false])
    func newWorkspaceInGroupAsksTheHostOfAFollowedGroup(usesAppKitList: Bool, isFollowed: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["a"])
        defer { sidebar.tearDown() }
        let manager = sidebar.manager
        let group = try #require(manager.workspaceGroups.first?.id)
        if isFollowed {
            manager.setFollowedGroup(groupId: group, FollowedGroup(
                hostID: String(repeating: "ab", count: 32), groupID: "remote-group", name: "Group"
            ))
        }
        let selected = try #require(manager.selectedWorkspace), count = manager.tabs.count
        let menu = try await sidebar.headerMenu()
        choose(try item(String(
            localized: "workspaceGroup.plus.contextMenu.newWorkspace", defaultValue: "New Workspace in Group"
        ), in: menu))
        #expect(manager.tabs.count == count + (isFollowed ? 0 : 1))
        guard isFollowed else { return }
        for _ in 0..<500 where selected.cloudPaneCreationFailureStore.failure == nil {
            SidebarLazyLayoutScaleTests.turnMainRunLoopOnce(layingOut: sidebar.window)
            await Task.yield()
        }
        #expect(selected.cloudPaneCreationFailureStore.failure?.errorText.contains("list of paired Macs") == true)
        #expect(manager.tabs.count == count)
    }

    @Test(arguments: [true, false])
    func sortingNeedsTwoWorkspacesBesidesTheHeader(usesAppKitList: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["a"])
        defer { sidebar.tearDown() }
        let menu = try await sidebar.headerMenu()
        #expect(try !item(Self.sortTitle, in: menu).isEnabled)
        #expect(try item(Self.keepSortedTitle, in: menu).isEnabled)

        let groupId = try #require(sidebar.manager.workspaceGroups.first?.id)
        _ = sidebar.manager.createWorkspaceInGroup(groupId: groupId, select: false)
        let larger = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.sortTitle && $0.isEnabled }
        }
        #expect(try item(Self.sortTitle, in: larger).isEnabled)
    }

    /// A Shift-click after sorting has to start from the workspace that was
    /// clicked last, not from the one that is in its old row now.
    @Test(arguments: [true, false], [true, false])
    func shiftClickStillStartsFromTheSameWorkspace(usesAppKitList: Bool, sortsOnce: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["c", "a", "b"])
        defer { sidebar.tearDown() }
        let menu = try await sidebar.headerMenu()
        let clicked = try #require(sidebar.manager.tabs.first { $0.title == "c" })
        sidebar.lastSelectionIndex = sidebar.manager.tabs.firstIndex { $0.id == clicked.id }

        choose(try item(sortsOnce ? Self.sortTitle : Self.keepSortedTitle, in: menu))

        #expect(sidebar.memberTitles == ["Header", "a", "b", "c"])
        #expect(sidebar.lastSelectionIndex == sidebar.manager.tabs.firstIndex { $0.id == clicked.id })
    }

    @Test(arguments: [true, false])
    func sortingBecomesAvailableWithASecondWorkspace(usesAppKitList: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["a"])
        defer { sidebar.tearDown() }
        #expect(try await !item(Self.sortTitle, in: sidebar.headerMenu()).isEnabled)
        let groupId = try #require(sidebar.manager.workspaceGroups.first?.id)
        _ = sidebar.manager.createWorkspaceInGroup(groupId: groupId)
        let menu = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.sortTitle && $0.isEnabled }
        }
        #expect(try item(Self.sortTitle, in: menu).isEnabled)
    }

    @Test(arguments: [true, false])
    func draggingARowInsideTheGroupClearsTheCheckmark(usesAppKitList: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["c", "a", "b"])
        defer { sidebar.tearDown() }
        try await keepSorted(in: sidebar)
        #expect(sidebar.memberTitles == ["Header", "a", "b", "c"])

        try await sidebar.drag("a", below: "b")

        #expect(sidebar.memberTitles == ["Header", "b", "a", "c"])
        #expect(sidebar.manager.workspaceGroups.first?.keepsSortedByName == false)
        let unchecked = try await sidebar.headerMenu { menu in
            menu.items.contains { $0.title == Self.keepSortedTitle && $0.state == .off }
        }
        #expect(try item(Self.keepSortedTitle, in: unchecked).state == .off)
    }

    @Test(arguments: [true, false])
    func draggingARowIntoTheGroupPutsItInItsPlace(usesAppKitList: Bool) async throws {
        let sidebar = try Sidebar(usesAppKitList: usesAppKitList, memberTitles: ["c", "a", "b"])
        defer { sidebar.tearDown() }
        try await keepSorted(in: sidebar)
        _ = try #require(sidebar.manager.addWorkspaceIfActive(
            title: "bb", placementOverride: .end, autoWelcomeIfNeeded: false
        ))

        try await sidebar.drag("bb", below: "a")

        #expect(sidebar.memberTitles == ["Header", "a", "b", "bb", "c"])
        #expect(sidebar.manager.workspaceGroups.first?.keepsSortedByName == true)
    }
}
