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

    @MainActor
    private final class Sidebar {
        let manager: TabManager
        let window: NSWindow
        private let defaults: UserDefaults
        private let suiteName: String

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
            let root = VerticalTabsSidebar(
                updateViewModel: UpdateStateModel(),
                fileExplorerState: FileExplorerState(),
                sessionIndexStore: SessionIndexStore(),
                featureFlags: featureFlags,
                sidebarUnread: SidebarUnreadModel(),
                titlebarControlsLayoutModel: TitlebarControlsLayoutModel(),
                windowId: UUID(),
                onSendFeedback: {},
                onToggleSidebar: {},
                onNewTab: {},
                observedWindowReference: WeakWindowReference(),
                chromeBackgroundColor: .black,
                selection: .constant(.tabs),
                selectedTabIds: .constant([]),
                lastSidebarSelectionIndex: .constant(nil),
                sidebarRenderWorkerClient: .constant(nil)
            )
            .frame(width: 280)
            .environmentObject(manager)
            .environmentObject(CmuxConfigStore())
            .environmentObject(TerminalNotificationStore.shared)
            .environmentObject(SidebarState())
            .environmentObject(SidebarSelectionState())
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

        private func menuOnTheHeader() -> NSMenu? {
            guard let content = window.contentView else { return nil }
            let renameTitle = String(localized: "workspaceGroup.contextMenu.rename", defaultValue: "Rename Group...")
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
                        if menu.items.contains(where: { $0.title == renameTitle }) { return menu }
                        break
                    }
                    view = current.superview
                }
            }
            return nil
        }
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try #require(menu.items.first { $0.title == title }, "\(menu.items.map(\.title))")
    }

    private func choose(_ item: NSMenuItem) {
        item.menu?.performActionForItem(at: item.menu?.index(of: item) ?? -1)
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
}
