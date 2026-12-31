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

    /// Gives the first of these terminals the focus as soon as all of them are in this window, before their panes have
    /// their sizes. AppKit does it at that time in the key window. The test app never has one, and then AppKit
    /// sometimes leaves it out.
    ///
    /// - Returns: Whether each pane had a size at that time. Empty until then.
    private func focusOnArrival(_ mirrors: [TerminalPanel], in window: NSWindow) -> () -> [Bool] {
        var hadSize: [Bool] = []
        let arrive = { @MainActor in
            guard hadSize.isEmpty, mirrors.allSatisfy({ $0.hostedView.window === window && $0.hostedView.isVisibleInUI }) else {
                return
            }
            hadSize = mirrors.map { $0.surface.committedPaneGeometry != nil }
            mirrors[0].onTerminalFocus?()
        }
        for mirror in mirrors {
            mirror.surface.onManualWindowAttached = { arrive() }
            mirror.surface.onManualVisibilityChanged = { _ in arrive() }
        }
        return { hadSize }
    }

    /// Waits for something that nobody announces: it looks again after each answer of the host, for 20 seconds at most.
    private func look(on opened: Opened, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline {
            await laptop.provider(opened.host)?.link.fetchNow()
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }

    /// Waits until the terminal has this size for the program in it.
    private func waitFor(
        _ size: TerminalGridSize, of terminal: TerminalPanel, on opened: Opened,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await look(on: opened) { decidedSize(of: terminal) == size && actualSize(of: terminal) == size }
        #expect(decidedSize(of: terminal) == size, sourceLocation: sourceLocation)
        #expect(actualSize(of: terminal) == size, sourceLocation: sourceLocation)
    }

    /// The size of a pane here, as the host takes it.
    private func size(of mirror: TerminalPanel) throws -> TerminalGridSize {
        let own = try #require(mirror.surface.naturalGridSize())
        return TerminalGridSize(cols: max(own.columns, 20), rows: max(own.rows, 5))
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
        provider.isKeyWindow = { _ in true }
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
        await look(on: opened) {
            opened.host.requests.successes(of: "mobile.terminal.size_policy.set") == 1
                && sizing.localSizingHost(surfaceID: source.id, create: false)?.state.policy == .latest
        }
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false)?.state.policy == .latest)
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

    /// How the user gets to a window in which the terminal has the focus already.
    enum Arrival: CaseIterable, Sendable { case windowBecomesKey, appBecomesActive }

    /// AppKit can give the focus to a terminal in a window that comes on screen, and to the next one when another
    /// workspace is selected there, also behind the window in use. When the user clicks into such a window, the focus
    /// doesn't change any more, and by default the click only brings the window to the front.
    @Test(arguments: Arrival.allCases)
    func aTerminalBehindTheWindowInUseWaitsForTheUser(_ arrival: Arrival) async throws {
        let opened = try await shareThree(), docs = opened.members[1]
        let source = try terminal(of: docs), provider = try #require(laptop.provider(opened.host))
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        let before = try #require(actualSize(of: source))
        var isActive = arrival == .windowBecomesKey, keyWindow: NSWindow?
        provider.isAppActive = { isActive }
        provider.isKeyWindow = { $0 === keyWindow }

        // A window of the app, with all of its views.
        laptop.windows.isEmpty = true
        laptop.windows.isUserElsewhere = true
        try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: true)
        let made = try #require(laptop.windows.window), mirror = try terminal(of: try view(of: docs, on: opened.host))
        if arrival == .appBecomesActive { keyWindow = made }
        await look(on: opened) {
            mirror.hostedView.window === made && mirror.hostedView.isVisibleInUI && mirror.surface.hasLiveSurface
                && mirror.deviceAttachment?.isConnected == true
        }
        // AppKit mostly does it by itself, but not always, which would leave nothing to test.
        #expect(made.makeFirstResponder(mirror.hostedView.surfaceView))
        #expect(mirror.hostedView.isSurfaceViewFirstResponder())
        for _ in 0..<20 { await provider.link.fetchNow() }
        #expect(!made.isKeyWindow)
        #expect(decidedSize(of: source) == before)

        let here = try size(of: mirror)
        #expect(here != before)
        switch arrival {
        case .windowBecomesKey:
            keyWindow = made
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: made)
        case .appBecomesActive:
            isActive = true
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        }
        await waitFor(here, of: source, on: opened)
        if let manager = laptop.windows.made.first { laptop.windows.close(manager) }
        await tearDown(opened.host)
    }

    /// A terminal that isn't on screen has a size of its own. When its workspace is selected, it gets the focus first,
    /// and the size of its pane after that. The host must hear only of the second one, or its program draws
    /// everything twice.
    ///
    /// - Parameter wasSeen: Whether the pane was on screen before, without being used. Its size doesn't change then.
    @Test(arguments: [false, true])
    func theHostHearsOnlyOfThePaneOnScreen(wasSeen: Bool) async throws {
        let opened = try await shareThree(), docs = opened.members[1]
        let source = try terminal(of: docs), provider = try #require(laptop.provider(opened.host))
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        provider.isAppActive = { false }
        laptop.windows.isEmpty = true
        laptop.windows.isUserElsewhere = true
        try await laptop.hosts.open(workspaceID: opened.members[0].id.uuidString, on: opened.id, focus: true)
        let made = try #require(laptop.windows.window), manager = try #require(laptop.windows.made.first)
        let first = try #require(manager.selectedWorkspace)
        try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: false)
        let view = try view(of: docs, on: opened.host), mirror = try terminal(of: view)
        mirror.surface.requestBackgroundSurfaceStartIfNeeded()
        await look(on: opened) { mirror.surface.hasLiveSurface && mirror.deviceAttachment?.isConnected == true }
        if wasSeen {
            manager.selectWorkspace(view)
            await look(on: opened) {
                mirror.hostedView.isVisibleInUI && mirror.hostedView.paneGeometryIsPortalOwned
                    && mirror.surface.committedPaneGeometry != nil
            }
            #expect(mirror.surface.committedPaneGeometry != nil)
            manager.selectWorkspace(first)
            await look(on: opened) { !mirror.hostedView.isVisibleInUI }
        }
        let hidden = try #require(mirror.surface.naturalGridSize())
        #expect(!mirror.hostedView.isVisibleInUI)
        #expect(hook.reportedSizes.isEmpty)

        provider.isAppActive = { true }
        provider.isKeyWindow = { $0 === made }
        let hadSize = focusOnArrival([mirror], in: made)
        manager.selectWorkspace(view)
        await look(on: opened) { mirror.hostedView.isVisibleInUI && !hook.reportedSizes.isEmpty }
        await look(on: opened) { mirror.surface.committedPaneGeometry != nil }
        #expect(hadSize() == [false])
        let own = try #require(mirror.surface.naturalGridSize())
        #expect((own == hidden) == wasSeen)
        let here = TerminalGridSize(cols: own.columns, rows: own.rows)
        await waitFor(here, of: source, on: opened)
        #expect(Set(hook.reportedSizes[source.id.uuidString] ?? []) == [here])
        laptop.windows.close(manager)
        await tearDown(opened.host)
    }

    /// The same for a split: only one pane gets the focus, and the other one is on screen beside it.
    @Test func theHostHearsOnlyOfBothPanesOfASplitOnScreen() async throws {
        let docs = try addWorkspace("docs"), left = try terminal(of: docs)
        let right = try #require(docs.newTerminalSplit(from: left.id, orientation: .horizontal, focus: false))
        let opened = try await share([try addWorkspace("Website"), docs]), sources = [left, right]
        for source in sources { try await run(source, in: NSSize(width: 700, height: 500), of: window) }
        let provider = try #require(laptop.provider(opened.host))
        provider.isAppActive = { false }
        laptop.windows.isEmpty = true
        laptop.windows.isUserElsewhere = true
        try await laptop.hosts.open(workspaceID: opened.members[0].id.uuidString, on: opened.id, focus: true)
        let made = try #require(laptop.windows.window), manager = try #require(laptop.windows.made.first)
        try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: false)
        let view = try view(of: docs, on: opened.host)
        let mirrors = try sources.map { source in
            let pane = laptop.panes(of: opened.host).first { $0.resource.key == source.id.uuidString }
            return try #require(pane.flatMap { view.terminalPanel(for: $0.panelID) })
        }
        for mirror in mirrors {
            mirror.surface.requestBackgroundSurfaceStartIfNeeded()
            await look(on: opened) { mirror.surface.hasLiveSurface && mirror.deviceAttachment?.isConnected == true }
        }
        #expect(hook.reportedSizes.isEmpty)

        provider.isAppActive = { true }
        provider.isKeyWindow = { $0 === made }
        let hadSize = focusOnArrival(mirrors, in: made)
        manager.selectWorkspace(view)
        await look(on: opened) { sources.allSatisfy { hook.reportedSizes[$0.id.uuidString] != nil } }
        #expect(hadSize() == [false, false])
        for (source, mirror) in zip(sources, mirrors) {
            #expect(mirror.hostedView.isVisibleInUI)
            let own = try #require(mirror.surface.naturalGridSize())
            let here = TerminalGridSize(cols: own.columns, rows: own.rows)
            await waitFor(here, of: source, on: opened)
            #expect(Set(hook.reportedSizes[source.id.uuidString] ?? []) == [here])
        }
        laptop.windows.close(manager)
        await tearDown(opened.host)
    }

    /// The link is up, but its first list isn't there yet. The use counts for as long as the link is up.
    @Test func aUseRightAfterAReconnectCounts() async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        try await laptop.hosts.open(workspaceID: opened.members[1].id.uuidString, on: opened.id, focus: false)
        try await runViews(of: [opened.members[1]], on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        let provider = try #require(laptop.provider(opened.host))
        provider.isAppActive = { true }
        provider.isKeyWindow = { _ in true }

        laptop.hosts.disconnect(opened.id)
        hook.beforeTheNextListArrives { list in
            #expect(provider.link.isConnected)
            mirror.onTerminalFocus?()
            return list
        }
        await laptop.connect(opened.id)
        await waitFor(try size(of: mirror), of: source, on: opened)
        for _ in 0..<5 { await provider.link.fetchNow() }

        // The host hears of a new size of the pane.
        try await run(mirror, in: NSSize(width: 500, height: 300), of: there.window)
        await waitFor(try size(of: mirror), of: source, on: opened)
        there.close()
        await tearDown(opened.host)
    }

    /// A rule that the user chooses here in the size panel is about this Mac's pane too.
    @Test(arguments: [TerminalSizingMode.latest, .largest, .smallest])
    func aRuleChosenHereCountsAsUse(_ mode: TerminalSizingMode) async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        let before = try #require(actualSize(of: source))
        _ = sizing.localSizingHost(surfaceID: source.id, create: true)
        _ = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false)?.phoneParticipantIDs.isEmpty == true)

        // "Smallest" is the default. `setMode` skips a rule that is set already, and this Mac's own rule must not
        // replace it now.
        #expect(mode == .smallest
            ? sizing.terminalSharing.setPolicy(.fitEveryone, surfaceID: mirror.id)
            : sizing.terminalSharing.setMode(mode, surfaceID: mirror.id))
        await waitFor(mode == .largest ? before : try size(of: mirror), of: source, on: opened)
        // This Mac's own rule would come after the picture that has its pane's size.
        await laptop.wait { opened.host.requests.successes(of: "mobile.terminal.viewport") > 0 }
        for _ in 0..<20 { await laptop.provider(opened.host)?.link.fetchNow() }
        let host = try #require(sizing.localSizingHost(surfaceID: source.id, create: false))
        #expect(host.phoneParticipantIDs.count == 1)
        #expect(host.state.policy.mode == mode)
        // The others stay as they are.
        let other = try terminal(of: opened.members[2])
        #expect(sizing.localSizingHost(surfaceID: other.id, create: false)?.phoneParticipantIDs.isEmpty != false)
        there.close()
        await tearDown(opened.host)
    }

    /// The host has forgotten this Mac, for example after a restart, and the panel still has its row.
    @Test func aChoiceWhetherThisMacCountsIsUse() async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        let before = try #require(actualSize(of: source))
        _ = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        mirror.onManualMirrorExplicitInput?()
        await waitFor(try size(of: mirror), of: source, on: opened)
        laptop.hosts.disconnect(opened.id)
        await waitFor(before, of: source, on: opened)
        sizing.removeLocalSizingHost(surfaceID: source.id)
        await laptop.connect(opened.id)
        await catchUp(opened)
        try await runViews(of: [opened.members[1]], on: opened, in: there.window)
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false) == nil)

        func participant() -> TerminalSizingParticipant? {
            let host = sizing.localSizingHost(surfaceID: source.id, create: false)
            return host?.phoneParticipantIDs.first.flatMap { host?.state.participant($0)?.participant }
        }
        let me = try #require(sizing.terminalSharing.snapshot(for: mirror.id)?.selfParticipantID)
        #expect(sizing.terminalSharing.setCountsOverride(false, participantID: me, surfaceID: mirror.id))
        for _ in 0..<20 where participant()?.countsOverride != false { await laptop.provider(opened.host)?.link.fetchNow() }
        #expect(participant()?.countsOverride == false)
        await waitFor(before, of: source, on: opened)

        // The host hears of a new size of the pane, and it still doesn't count.
        try await run(mirror, in: NSSize(width: 500, height: 300), of: there.window)
        let new = try size(of: mirror)
        await look(on: opened) { participant()?.viewport == new }
        #expect(participant()?.viewport == new)
        #expect(participant()?.countsOverride == false)
        #expect(decidedSize(of: source) == before)
        there.close()
        await tearDown(opened.host)
    }

    /// Somebody disconnected this Mac from the terminal, and then the link was lost. The host hears of this Mac's pane
    /// for good, and not only until its next silence.
    @Test(arguments: [false, true])
    func aReattachAfterALostLinkCountsAsUse(asViewer: Bool) async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let source = try terminal(of: opened.members[1])
        try await run(source, in: NSSize(width: 700, height: 500), of: window)
        let before = try #require(actualSize(of: source))
        _ = try await follow(opened, in: there)
        try await runViews(of: opened.members, on: opened, in: there.window)
        let mirror = try terminal(of: try view(of: opened.members[1], on: opened.host))
        mirror.onManualMirrorExplicitInput?()
        await waitFor(try size(of: mirror), of: source, on: opened)
        func session() throws -> DeviceTerminalMirrorSession {
            try #require(laptop.provider(opened.host)?.sessions[mirror.id])
        }
        await look(on: opened) { (try? session())?.viewer?.selfParticipantID != nil }
        let me = try #require(try session().viewer?.selfParticipantID)
        #expect(try session().sharingDisconnect(participantID: me, by: nil))
        await look(on: opened) { (try? session())?.viewer?.detachment != nil }
        await waitFor(before, of: source, on: opened)

        laptop.hosts.disconnect(opened.id)
        await laptop.connect(opened.id)
        await catchUp(opened)
        await laptop.wait { mirror.deviceAttachment?.isConnected == true }
        #expect(try session().viewer?.detachment != nil)
        #expect(try session().sharingReattach(asViewer: asViewer))
        // The host can answer that it is still resizing.
        await look(on: opened) { (try? session())?.viewer?.detachment == nil }
        #expect(try session().viewer?.detachment == nil)
        if !asViewer { await waitFor(try size(of: mirror), of: source, on: opened) }

        // The host hears of a new size of the pane.
        func reported() -> TerminalGridSize? {
            let host = sizing.localSizingHost(surfaceID: source.id, create: false)
            return host?.phoneParticipantIDs.first.flatMap { host?.state.participant($0)?.participant.viewport }
        }
        try await run(mirror, in: NSSize(width: 500, height: 300), of: there.window)
        let new = try size(of: mirror)
        await look(on: opened) { reported() == new }
        #expect(reported() == new)
        if asViewer {
            for _ in 0..<20 { await laptop.provider(opened.host)?.link.fetchNow() }
            #expect(decidedSize(of: source) == before)
        } else {
            await waitFor(new, of: source, on: opened)
        }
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
        provider.isKeyWindow = { _ in true }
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
        let provider = try #require(laptop.provider(opened.host))
        provider.isAppActive = { true }
        provider.isKeyWindow = { _ in true }
        mirror.onTerminalFocus?()
        await look(on: opened) {
            opened.host.requests.successes(of: "mobile.terminal.viewport") > 0
                && sizing.localSizingHost(surfaceID: source.id, create: false)?.phoneParticipantIDs.isEmpty == false
        }
        #expect(sizing.localSizingHost(surfaceID: source.id, create: false)?.phoneParticipantIDs.isEmpty == false)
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
