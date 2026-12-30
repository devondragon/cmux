import AppKit
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxTerminal
import CmuxTerminalSizing
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: whose size a host's terminal has. "Terminals resize to the Mac in use", so a laptop that only shows one,
/// or has it open somewhere, must not redraw it for the person at the host.
extension MobileHostAuthorizationTests.RemoteMacGroupTests {
    /// How the user starts to use a terminal on the laptop.
    enum Using: CaseIterable, Sendable { case focus, typing }

    // MARK: Helpers

    private var sizing: TerminalController { .shared }

    /// What decides the size of a host's terminal: its shared size, or its own pane's without one.
    private func decidedSize(of terminal: TerminalPanel) -> TerminalGridSize? {
        sizing.localSizingHost(surfaceID: terminal.id, create: false)?.state.size ?? actualSize(of: terminal)
    }

    /// The size that the program in the terminal has.
    private func actualSize(of terminal: TerminalPanel) -> TerminalGridSize? {
        sizing.currentMobileViewportGrid(surfaceID: terminal.id).map { TerminalGridSize(cols: $0.columns, rows: $0.rows) }
    }

    private func terminal(of workspace: Workspace) throws -> TerminalPanel {
        try #require(workspace.panels.values.lazy.compactMap { $0 as? TerminalPanel }.first)
    }

    /// Runs the terminal in a pane of this size.
    private func run(_ terminal: TerminalPanel, in size: NSSize, of window: NSWindow) async throws {
        let view = terminal.hostedView
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        terminal.surface.requestBackgroundSurfaceStartIfNeeded()
        await laptop.wait { terminal.surface.hasLiveSurface }
        view.layoutSubtreeIfNeeded()
        _ = view.reconcileGeometryNow()
    }

    /// Runs the laptop's terminals for these workspaces, and waits until everything that they send has an answer.
    private func runViews(of members: [Workspace], on opened: Opened, in window: NSWindow) async throws {
        for member in members {
            await laptop.wait { !views(of: member, on: opened.host).isEmpty }
            let panel = try terminal(of: try view(of: member, on: opened.host))
            try await run(panel, in: NSSize(width: 360, height: 200), of: window)
            await laptop.wait { panel.deviceAttachment?.isConnected == true }
        }
        for _ in 0..<5 { await laptop.provider(opened.host)?.link.fetchNow() }
    }

    /// Waits until the terminal has this size for the program in it. Nobody announces that, so this looks again after
    /// each answer of the host, for 20 seconds at most.
    private func waitFor(
        _ size: TerminalGridSize, of terminal: TerminalPanel, on opened: Opened,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while decidedSize(of: terminal) != size || actualSize(of: terminal) != size, ContinuousClock.now < deadline {
            await laptop.provider(opened.host)?.link.fetchNow()
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
        #expect(decidedSize(of: terminal) == size, sourceLocation: sourceLocation)
        #expect(actualSize(of: terminal) == size, sourceLocation: sourceLocation)
    }

    // MARK: Nobody uses it here

    @Test func openingAGroupKeepsTheSizesOnTheHost() async throws {
        let opened = try await shareThree()
        var there = try LaptopWindow()
        var terminals: [TerminalPanel] = []
        for member in opened.members {
            let panel = try terminal(of: member)
            try await run(panel, in: NSSize(width: 700, height: 500), of: window)
            terminals.append(panel)
        }
        let before = terminals.map(actualSize)
        #expect(before.allSatisfy { ($0?.cols ?? 0) > 40 })
        func expectKept(_ when: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(terminals.map(decidedSize) == before, when, sourceLocation: sourceLocation)
            #expect(terminals.map(actualSize) == before, when, sourceLocation: sourceLocation)
        }

        hook.whileOpening(opened.members[2]) { expectKept("while it opens") }
        let group = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        #expect((mirror.surface.naturalGridSize()?.columns ?? 0) < (before[1]?.cols ?? 0))
        expectKept("after the group opened")

        let shop = try addToHostGroup("shop", opened), panel = try terminal(of: shop)
        try await run(panel, in: NSSize(width: 700, height: 500), of: window)
        await catchUp(opened)
        try await runViews(of: [shop], on: opened, in: there.window)
        #expect(decidedSize(of: panel) == before[0])
        #expect(actualSize(of: panel) == before[0])

        laptop.hosts.disconnect(opened.id)
        await laptop.connect(opened.id)
        await catchUp(opened)
        try await runViews(of: opened.members, on: opened, in: there.window)
        expectKept("after a reconnect")

        there = try await restart([there])[0]
        await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
        await catchUp(opened)
        try await runViews(of: opened.members, on: opened, in: there.window)
        #expect(there.manager.workspaceGroups.map(\.id) == [group])
        expectKept("after a restart")
        #expect(opened.host.requests.methods.isDisjoint(with: [
            "mobile.terminal.viewport", "mobile.terminal.size_policy.set",
        ]))
        there.close()
        await tearDown(opened.host)
    }

    // MARK: The user uses it here

    @Test(arguments: Using.allCases)
    func aTerminalInUseHereHasTheSizeOfThisMac(_ using: Using) async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1]), other = try terminal(of: opened.members[2])
        for panel in [source, other] { try await run(panel, in: NSSize(width: 700, height: 500), of: window) }
        let before = try #require(actualSize(of: source))
        _ = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        let own = try #require(mirror.surface.naturalGridSize())

        let provider = try #require(laptop.provider(opened.host))
        // The user is in another app, and macOS gives the focus to the terminal anyway.
        provider.isAppActive = { false }
        mirror.onTerminalFocus?()
        for _ in 0..<5 { await provider.link.fetchNow() }
        #expect(decidedSize(of: source) == before)
        provider.isAppActive = { true }
        func use() throws {
            switch using {
            case .focus: mirror.onTerminalFocus?()
            case .typing: try laptop.type("x", into: mirror, of: opened.host)
            }
        }
        try use()
        let here = TerminalGridSize(cols: max(own.columns, 20), rows: max(own.rows, 5))
        await waitFor(here, of: source, on: opened)
        await laptop.wait {
            opened.host.requests.successes(of: "mobile.terminal.size_policy.set") == 1
                && sizing.localSizingHost(surfaceID: source.id, create: false)?.state.policy == .latest
        }
        #expect(decidedSize(of: other) == before)

        // The person at the host goes on.
        sizing.noteLocalTerminalSizingActivity(surfaceID: source.id)
        await waitFor(before, of: source, on: opened)
        if using == .typing {
            try use()
            await waitFor(here, of: source, on: opened)
        }

        // A connection that comes back isn't the user.
        laptop.hosts.disconnect(opened.id)
        await waitFor(before, of: source, on: opened)
        await laptop.connect(opened.id)
        await catchUp(opened)
        try await runViews(of: [opened.members[1]], on: opened, in: there.window)
        #expect(decidedSize(of: source) == before)
        try use()
        await waitFor(here, of: source, on: opened)
        there.close()
        await tearDown(opened.host)
    }

    /// The user sees both panes of a split, and works in one of them.
    @Test func thePanesBesideTheOneInUseCountIfTheyAreOnScreen() async throws {
        let docs = try addWorkspace("docs"), first = try terminal(of: docs)
        let second = try #require(docs.newTerminalSplit(from: first.id, orientation: .horizontal, focus: false))
        let hidden = try #require(docs.newTerminalSurfaceInFocusedPane(focus: false))
        let opened = try await share([docs]), sources = [first, second, hidden]
        for panel in sources { try await run(panel, in: NSSize(width: 700, height: 500), of: window) }
        let before = try #require(actualSize(of: first))
        try await open(docs, of: opened)
        let view = try view(of: docs, on: opened.host), provider = try #require(laptop.provider(opened.host))
        let mirrors = try sources.map { source in
            let pane = laptop.panes(of: opened.host).first { $0.resource.key == source.id.uuidString }
            return try #require(pane.flatMap { view.terminalPanel(for: $0.panelID) })
        }
        for mirror in mirrors {
            try await run(mirror, in: NSSize(width: 360, height: 200), of: window)
            await laptop.wait { mirror.deviceAttachment?.isConnected == true }
        }
        provider.isAppActive = { true }
        // At once before the focus. No window of the app shows these panes, and it would say so at its next look.
        for (index, mirror) in mirrors.enumerated() { mirror.surface.setRendererPortalVisible(index < 2) }
        mirrors[0].onTerminalFocus?()
        let own = try #require(mirrors[0].surface.naturalGridSize())
        let here = TerminalGridSize(cols: max(own.columns, 20), rows: max(own.rows, 5))
        for source in sources.prefix(2) { await waitFor(here, of: source, on: opened) }
        #expect(decidedSize(of: hidden) == before)
        await tearDown(opened.host)
    }

    /// What the person at the host chose in the size panel.
    @Test(arguments: [
        TerminalSizingPolicy(mode: .largest), TerminalSizingPolicy(mode: .fixed, fixed: TerminalGridSize(cols: 90, rows: 25)),
    ])
    func thePolicyThatTheHostChoseStays(_ policy: TerminalSizingPolicy) async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        _ = sizing.localSizingHost(surfaceID: source.id, create: true)
        #expect(sizing.localSizingSetPolicy(surfaceID: source.id, policy: policy))
        _ = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false)?.state.policy == policy)

        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        try #require(laptop.provider(opened.host)).isAppActive = { true }
        mirror.onTerminalFocus?()
        await laptop.wait {
            opened.host.requests.successes(of: "mobile.terminal.viewport") > 0
                && sizing.localSizingHost(surfaceID: source.id, create: false)?.phoneParticipantIDs.isEmpty == false
        }
        for _ in 0..<5 { await laptop.provider(opened.host)?.link.fetchNow() }
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false)?.state.policy == policy)
        there.close()
        await tearDown(opened.host)
    }

    /// As before groups: a single workspace that nobody looks at.
    @Test func openingOneInTheBackgroundKeepsItsSizeOnTheHost() async throws {
        let opened = try await shareThree()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        let before = actualSize(of: source)
        try await open(opened.members[1], of: opened)
        try await runViews(of: [opened.members[1]], on: opened, in: window)
        #expect(decidedSize(of: source) == before)
        #expect(actualSize(of: source) == before)
        await tearDown(opened.host)
    }
}
