import AppKit
import CmuxCloud
import CmuxSurfaceCatalogModel
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: the message about a new workspace that a host didn't make is on screen, in a real window.
@MainActor
@Suite(.serialized, .exclusiveAppContext)
struct NewWorkspaceFailureCardTests {
    enum Tab: CaseIterable, Sendable {
        case terminal, browser, markdown, filePreview, agentSession, notifications, todo, guide, extensionBrowser, noTab
    }

    private static let hostID = String(repeating: "ab", count: 32)
    private let app: AppDelegate
    private let windowID: UUID
    private let window: NSWindow
    private let manager: TabManager
    private let workspace: Workspace

    init() throws {
        app = try #require(AppDelegate.shared)
        windowID = app.createMainWindow()
        window = try #require(app.windowForMainWindowId(windowID))
        manager = try #require(app.tabManagerFor(windowId: windowID))
        workspace = try #require(manager.selectedWorkspace)
    }

    private func tearDown() {
        let previous = app.debugCloseMainWindowConfirmationHandler
        app.debugCloseMainWindowConfirmationHandler = { _ in true }
        defer { app.debugCloseMainWindowConfirmationHandler = previous }
        window.animationBehavior = .none
        window.orderOut(nil)
        window.close()
        #expect(waitUntil { app.windowForMainWindowId(windowID) == nil || !window.isVisible })
    }

    @discardableResult
    private func waitUntil(_ seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return true
    }

    /// The card, if it can be seen.
    private var card: NSView? {
        func find(in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "cmux.cloudPaneCreationFailure.card" { return view }
            for subview in view.subviews { if let found = find(in: subview) { return found } }
            return nil
        }
        guard let root = window.contentView?.superview, let card = find(in: root), !card.isHiddenOrHasHiddenAncestor,
              card.frame.width > 0, card.frame.height > 0,
              root.bounds.contains(root.convert(card.bounds, from: card)) else { return nil }
        return card
    }

    /// Opens a tab and gives it the focus.
    private func focus(_ tab: Tab) throws {
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("card-\(UUID().uuidString).md")
        switch tab {
        case .terminal: return
        case .browser: #expect(workspace.newBrowserSurface(inPane: pane, focus: true) != nil)
        case .markdown, .filePreview:
            try "text".write(to: file, atomically: true, encoding: .utf8)
            if tab == .markdown {
                #expect(workspace.newMarkdownSurface(inPane: pane, filePath: file.path, focus: true) != nil)
            } else {
                #expect(workspace.newFilePreviewSurface(inPane: pane, filePath: file.path, focus: true) != nil)
            }
        case .agentSession:
            #expect(workspace.newAgentSessionSurface(inPane: pane, rendererKind: .react, focus: true) != nil)
        case .notifications: #expect(workspace.newNotificationsSurface(inPane: pane, focus: true) != nil)
        case .todo: #expect(workspace.newWorkspaceTodoSurface(inPane: pane, focus: true) != nil)
        case .guide: #expect(workspace.newCoderouterGuideSurface(inPane: pane, focus: true) != nil)
        case .extensionBrowser:
            #expect(workspace.newSidebarExtensionBrowserSurface(inPane: pane, title: "x", focus: true) != nil)
        case .noTab:
            workspace.teardownAllPanels()
            #expect(workspace.focusedPanelId == nil)
            return
        }
        #expect(!(workspace.focusedPanelId.flatMap { workspace.panels[$0] } is TerminalPanel))
    }

    private func fail(in workspace: Workspace) {
        workspace.showNewWorkspaceFailure(.away(host: "Studio"), hostID: Self.hostID)
    }

    @Test(arguments: Tab.allCases)
    func itShowsOverEveryKindOfTab(_ tab: Tab) throws {
        defer { tearDown() }
        try focus(tab)
        fail(in: workspace)
        #expect(waitUntil { card != nil })
        let failure = try #require(workspace.cloudPaneCreationFailureStore.failure)
        workspace.cloudPaneCreationFailureStore.dismiss(id: failure.id)
        #expect(waitUntil { card == nil })
    }

    /// The user can go on before they have read it.
    @Test func itStaysWhenItsTabIsHiddenOrCloses() throws {
        defer { tearDown() }
        let terminal = try #require(workspace.focusedPanelId)
        fail(in: workspace)
        #expect(waitUntil { card != nil })
        try focus(.markdown)
        waitUntil(0.3) { false }
        #expect(waitUntil { card != nil })
        #expect(workspace.closePanel(terminal, force: true))
        waitUntil(0.3) { false }
        #expect(waitUntil { card != nil })
    }

    /// It belongs to the workspace where the user asked, and waits there.
    @Test func itWaitsInItsWorkspace() throws {
        defer { tearDown() }
        try focus(.markdown)
        let other = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
        #expect(manager.selectedTabId == other.id)
        fail(in: workspace)
        waitUntil(0.3) { false }
        #expect(card == nil)
        manager.selectWorkspace(workspace)
        #expect(waitUntil { card != nil })
        manager.selectWorkspace(other)
        #expect(waitUntil { card == nil })
    }

    /// A Cloud pane's card is about that pane, and only there.
    @Test func aCloudPanesCardIsAsBefore() throws {
        defer { tearDown() }
        workspace.presentCloudPlacementFailure(CloudDiagnosticFailure.network, machine: .cloud("fixture"))
        #expect(waitUntil { card != nil })
        try focus(.markdown)
        #expect(waitUntil { card == nil })
        workspace.presentCloudPlacementFailure(CloudDiagnosticFailure.network, machine: .cloud("fixture"))
        waitUntil(0.3) { false }
        #expect(card == nil)
    }
}
