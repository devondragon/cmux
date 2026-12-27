import AppKit
import CmuxCloud
import CmuxCommandPalette
import CmuxRemoteMac
import CmuxSettingsUI
import CmuxSurfaceCatalogModel
import Foundation
import SwiftUI
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: the window that connects to paired hosts. Where it matters, the hosts are real ones over loopback.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(2)))
    struct RemoteMacConnectModelTests {
        /// The workspace that the host shares, in a window.
        private let shared = TerminalPortalTestWorkspace()
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        private let laptop = RemoteMacTestLaptop()
        private let model: RemoteMacConnectModel
        private let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()

        init() {
            model = RemoteMacConnectModel(hosts: laptop.hosts)
            window.isReleasedWhenClosed = false
            shared.bind(to: window)
            TerminalController.shared.setActiveTabManager(shared.workspace.owningTabManager)
        }

        private func makeHost(name: String = "Studio") -> RemoteMacTestHost {
            RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: name, instanceTag: MobileHostIdentity.instanceTag()),
                handleLayout: { await MobileHostIrxRuntime.shared.deviceWorkspaceLayouts.handle($0) }
            )
        }

        private func start(_ hosts: RemoteMacTestHost...) async {
            await laptop.hosts.start()
            for host in hosts { await host.listen() }
        }

        private func tearDown(_ hosts: RemoteMacTestHost...) async {
            laptop.tearDown()
            for host in hosts { await host.tearDown() }
            TerminalController.shared.setActiveTabManager(previousManager)
            shared.tearDown()
            window.close()
        }

        private func row(_ id: RemoteMacID) -> RemoteMacConnectRow? { model.rows.first { $0.id == id } }

        /// Fills in the pairing form and presses Pair.
        @discardableResult
        private func pair(_ model: RemoteMacConnectModel, address: String, code: String) -> Task<Void, Never>? {
            model.startPairing()
            model.pairing?.address = address
            model.pairing?.code = code
            return model.pair()
        }

        private func entry(
            _ name: String, _ phase: DeviceLink.Phase = .idle, failure: String? = nil, workspaces: [String] = []
        ) -> RemoteMacHosts.Entry {
            RemoteMacHosts.Entry(
                host: PairedHost(
                    id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: name, instanceTag: "tag"),
                    address: RemoteMacAddress(host: "\(name.lowercased()).local", port: 5000), pairedAt: Date()
                ),
                phase: phase, failure: failure,
                workspaces: workspaces.enumerated().map {
                    SurfaceRemoteWorkspace(id: $1, name: $1, index: $0, focused: false)
                }
            )
        }

        // MARK: Hosts and workspaces

        @Test func listsHostsAndTheirWorkspaces() async throws {
            let host = makeHost(), other = makeHost(name: "Mini")
            await start(host, other)
            let id = try await laptop.addPairing(with: host)
            let otherID = try await laptop.addPairing(with: other, at: "mini.local")
            await model.reload()
            #expect(model.rows.map(\.name) == ["Studio", "Mini"])
            #expect(model.rows.map(\.address) == [
                "studio.local:\(host.preferences.port)", "mini.local:\(other.preferences.port)",
            ])
            #expect(model.rows.map(\.state) == [.notConnected, .notConnected])
            #expect(model.selection == nil)

            shared.workspace.setCustomTitle("api server")
            await laptop.connect(id)
            await laptop.wait { row(id)?.workspaces.contains { $0.id == shared.id.uuidString } == true }
            let line = try #require(row(id)?.workspaces.first { $0.id == shared.id.uuidString })
            #expect(line.name == "api server")
            #expect(line.terminals == "1 terminal")
            #expect(row(id)?.state == .connected)
            #expect(row(otherID)?.workspaces.isEmpty == true)

            // The next time, the window shows the connected host.
            await model.reload()
            #expect(model.selection == id)

            var opened = 0
            model.onOpened = { opened += 1 }
            await model.open(workspaceID: shared.id.uuidString)
            #expect(opened == 1)
            #expect(laptop.panes(of: host).count == 1)
            #expect(model.notice == nil)

            await model.open(workspaceID: UUID().uuidString)
            #expect(opened == 1)
            #expect(model.notice == "This workspace is no longer open on the other Mac.")
            model.disconnectSelection()
            #expect(row(id)?.state == .notConnected)
            #expect(row(id)?.workspaces.isEmpty == true)
            await tearDown(host, other)
        }

        @Test func choosingAHostConnectsIt() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await model.reload()
            #expect(await laptop.resolver.names.isEmpty)

            model.choose(id)
            #expect(row(id)?.state == .connecting)
            await laptop.wait { row(id)?.state == .connected }
            // Choosing it again leaves the connection alone.
            model.choose(id)
            #expect(row(id)?.state == .connected)
            #expect(await laptop.resolver.names.count == 1)

            model.disconnectSelection()
            #expect(row(id)?.actions == [.connect, .editAddress, .remove])
            model.connectSelection()
            await laptop.wait { row(id)?.state == .connected }
            #expect(row(id)?.actions == [.disconnect, .editAddress, .remove])
            #expect(await laptop.resolver.names.count == 2)
            await tearDown(host)
        }

        @Test func anUnreadableListIsReported() async throws {
            await start()
            try FileManager.default.createDirectory(at: laptop.folder, withIntermediateDirectories: true)
            let file = laptop.folder.appendingPathComponent("pairings.json")
            try Data("damaged".utf8).write(to: file)
            await model.reload()
            #expect(model.rows.isEmpty)
            #expect(model.pairingsProblem == "The list of paired Macs can't be read, so dmux can't connect to another Mac.")

            try FileManager.default.removeItem(at: file)
            await model.reload()
            #expect(model.pairingsProblem == nil)
            await tearDown()
        }

        // MARK: Pairing

        @Test func badAddressAndBadCodeAreCaughtBeforeDialing() async throws {
            await start()
            let code = PairingCode().display
            #expect(pair(model, address: "not an address", code: code) == nil)
            #expect(model.pairing?.problem == "Enter a host name or an IP address, such as studio.local.")
            #expect(model.pairing?.code == code)

            #expect(pair(model, address: "studio.local", code: "1234") == nil)
            #expect(model.pairing?.problem == expectedMessage(for: .codeNotAccepted))
            // A typo can be fixed.
            #expect(model.pairing?.code == "1234")

            #expect(pair(model, address: "studio.local", code: " ") == nil)
            #expect(model.pairing?.canPair == false)
            #expect(await laptop.resolver.names.isEmpty)
            #expect(laptop.keychain.reads == 0)
            await tearDown()
        }

        /// In lowercase, with spaces, with and without hyphens, and with a line break from the pasteboard.
        @Test func aPastedCodePairs() async throws {
            let host = makeHost()
            await start(host)
            let spellings: [(String) -> String] = [
                { $0.lowercased() },
                { " " + $0.replacingOccurrences(of: "-", with: " ") + "\n" },
                { $0.replacingOccurrences(of: "-", with: "") },
            ]
            for spelling in spellings {
                let code = try await host.host.startPairing().display
                let run = pair(model, address: " studio.local:\(host.preferences.port) ", code: spelling(code))
                await run?.value
                #expect(model.pairing == nil)
                #expect(model.selection == host.identity.id)
                await laptop.wait { row(host.identity.id)?.state == .connected }
            }
            await tearDown(host)
        }

        /// A new case of the error doesn't compile until it has a message here.
        private func expectedMessage(for error: RemoteMacConnectionError) -> String {
            switch error {
            case .notPaired: "This Mac is no longer paired with studio.local. Pair again with File > Connect to Remote dmux Host."
            case .differentKey: "This isn't the Mac you paired with."
            case .codeNotAccepted: "The code wasn't accepted. It may be wrong, expired or already used. Get a new one on the other Mac."
            case .unavailable: "studio.local can't accept connections right now."
            case .unsupportedVersion: "The versions of dmux on this Mac and studio.local can't talk to each other. Update the older one."
            case .blockedByPolicy: "Your organization doesn't allow connecting to other Macs."
            case .addressNotAllowed: "The address of studio.local isn't on your local network or Tailscale."
            case .thisMac: "This address leads back to this Mac."
            case .unreachable: "Couldn't reach studio.local. Check that it's awake and that dmux there allows connections from your other Macs."
            }
        }

        @Test(arguments: [
            RemoteMacConnectionError.notPaired, .differentKey, .codeNotAccepted, .unavailable, .unsupportedVersion,
            .blockedByPolicy, .addressNotAllowed, .thisMac, .unreachable,
        ])
        func everyFailureHasItsMessage(_ error: RemoteMacConnectionError) async throws {
            let failure = DeviceLinkFailure.classify(error, hostName: "studio.local")
            let list = RemoteMacTestHostList([
                entry(
                    "Studio", failure.isRetryable ? .waiting(attempt: 1, delay: .seconds(1)) : .blocked(failure),
                    failure: failure.message
                ),
            ])
            let model = RemoteMacConnectModel(hosts: list)
            #expect(model.rows.first?.problem == expectedMessage(for: error))
            #expect(model.rows.first?.state == (error.isRetryable ? .retrying : .failed))

            list.pairingError = error
            await pair(model, address: " studio.local", code: PairingCode().display)?.value
            let draft = try #require(model.pairing)
            #expect(draft.problem == expectedMessage(for: error))
            #expect(draft.address == " studio.local")
            #expect(draft.code.isEmpty)
            #expect(!draft.isPairing)
            await tearDown()
        }

        enum Closing: CaseIterable, Sendable { case form, window }

        @Test(arguments: Closing.allCases)
        func closingEndsTheAttemptAndForgetsTheCode(_ closing: Closing) async throws {
            let list = RemoteMacTestHostList()
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            let model = try #require(controller.model)
            let code = PairingCode().display
            let run = pair(model, address: "studio.local", code: code)
            var attempts = list.attempts.makeAsyncIterator()
            await attempts.next()
            let draft = try #require(model.pairing)
            #expect(draft.isPairing)
            var dumped = ""
            dump(draft, to: &dumped)
            for text in [dumped, "\(draft)", String(reflecting: draft)] { #expect(!text.contains(code)) }

            switch closing {
            case .form: model.endPairing()
            case .window: controller.window?.close()
            }
            #expect(model.pairing == nil)
            // The attempt was canceled.
            await attempts.next()
            await run?.value
            #expect(model.pairing == nil)
            controller.window?.close()
            await tearDown()
        }

        // MARK: Changing a pairing

        @Test func differentKeyOffersNoWayToContinue() async throws {
            let host = makeHost(), other = makeHost()
            await start(host, other)
            let id = try await laptop.addPairing(with: host)
            try await laptop.hosts.setAddress("studio.local:\(other.preferences.port)", for: id)
            model.choose(id)
            await laptop.wait { row(id)?.state == .failed }
            #expect(row(id)?.problem == "This isn't the Mac you paired with.")
            #expect(row(id)?.actions == [.remove])

            model.choose(id)
            model.connectSelection()
            model.startEditingAddress()
            #expect(row(id)?.state == .failed)
            #expect(model.addressEdit == nil)
            #expect(await laptop.resolver.names.count == 1)

            model.askToRemoveSelection()
            #expect(model.removalCandidate?.id == id)
            await tearDown(host, other)
        }

        @Test func editingAnAddressRedials() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            // Nothing listens on this port.
            try await laptop.hosts.setAddress("studio.local:1", for: id)
            model.choose(id)
            await laptop.wait { row(id)?.state == .retrying }
            #expect(row(id)?.problem?.hasPrefix("Couldn't reach Studio.") == true)

            model.startEditingAddress()
            #expect(model.addressEdit?.address == "studio.local:1")
            model.addressEdit?.address = "not an address"
            await model.saveAddress()
            #expect(model.addressEdit?.problem == "Enter a host name or an IP address, such as studio.local.")
            #expect(row(id)?.address == "studio.local:1")

            model.addressEdit?.address = "mac.local:\(host.preferences.port)"
            await model.saveAddress()
            #expect(model.addressEdit == nil)
            await laptop.wait { row(id)?.state == .connected }
            #expect(row(id)?.address == "mac.local:\(host.preferences.port)")
            #expect(await laptop.resolver.names.last == "mac.local")
            await tearDown(host)
        }

        @Test func removalReportsAnUnreachableHost() async throws {
            let host = makeHost(), away = makeHost(name: "Mini")
            await start(host, away)
            let id = try await laptop.addPairing(with: host), awayID = try await laptop.addPairing(with: away)
            await away.host.setAllowsConnections(false)

            model.choose(awayID)
            await model.remove(awayID)
            #expect(model.notice == "Mini was removed from this Mac, but it couldn't be reached. It still lists this Mac as paired.")
            #expect(model.rows.map(\.id) == [id])
            #expect(model.selection == nil)

            await model.remove(id)
            #expect(model.notice == nil)
            #expect(model.rows.isEmpty)
            #expect(try await host.store.pairings().laptops.isEmpty)
            await tearDown(host, away)
        }

        @Test func aRemovalThatIsNotSavedIsReported() async throws {
            let list = RemoteMacTestHostList([entry("Studio")])
            let model = RemoteMacConnectModel(hosts: list)
            await model.remove(try #require(list.entries.first).id)
            #expect(model.notice == "Studio was removed, but the change couldn't be saved. It may be listed again after dmux restarts.")
            await tearDown()
        }

        // MARK: The window

        /// A list takes clicks only in the key window.
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
        }

        @Test func clickingAHostConnectsToIt() async throws {
            let connected = entry("Studio", .connected, workspaces: ["api server", "notes"]), idle = entry("Mini")
            let list = RemoteMacTestHostList([connected, idle])
            let model = RemoteMacConnectModel(hosts: list)
            await model.reload()
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 340), styleMask: [.titled], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: RemoteMacConnectRootView(model: model, onClose: {}))
            window.contentView = content
            window.orderFront(nil)
            // Studio, its two workspaces, and Mini.
            #expect(await eventually { table(in: content)?.numberOfRows == 4 })
            let table = try #require(table(in: content))
            #expect(model.selection == connected.id)
            #expect(list.calls.isEmpty)

            try click(row: 1, of: table)
            try click(row: 3, of: table)
            #expect(await eventually { model.selection == idle.id })
            #expect(list.calls == [.connect(idle.id)])
            #expect(await eventually { table.numberOfRows == 2 })
            window.close()
            await tearDown()
        }

        @Test func openingTheWindowConnectsToNothing() async throws {
            let list = RemoteMacTestHostList([entry("Studio"), entry("Mini")])
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            let window = try #require(controller.window)
            #expect(window.title == "Connect to Remote dmux Host")
            let content = try #require(window.contentView)
            #expect(await eventually { table(in: content)?.numberOfRows == 2 })
            // A second request brings the same window forward.
            await controller.show().value
            #expect(controller.window === window)
            #expect(list.calls.isEmpty)
            window.close()
            #expect(controller.window == nil)
            await tearDown()
        }

        @Test func menuAndPaletteOpenTheSameWindow() async throws {
            let app = try #require(AppDelegate.shared)
            #expect(app.remoteMacConnectWindow.window == nil)
            let command = try #require(ContentView.commandPaletteRemoteMacContributions().first)
            let title = command.title(CommandPaletteContextSnapshot())
            #expect(title == "Connect to Remote dmux Host…")
            #expect(command.when(CommandPaletteContextSnapshot()))

            let menu = try #require(NSApp.mainMenu)
            let item = try #require(self.item(titled: title, in: menu))
            #expect(item.keyEquivalent.isEmpty)
            let itemMenu = try #require(item.menu)
            itemMenu.performActionForItem(at: itemMenu.index(of: item))
            #expect(await eventually { app.remoteMacConnectWindow.window?.isVisible == true })
            let window = try #require(app.remoteMacConnectWindow.window)

            var registry = CommandPaletteHandlerRegistry()
            ContentView.registerRemoteMacCommandHandlers(&registry)
            let openers = [
                try #require(registry.handler(for: command.commandId)),
                app.remoteMacsSettingsActions().showConnectWindow,
            ]
            for open in openers {
                window.orderOut(nil)
                open()
                #expect(await eventually { window.isVisible })
                #expect(app.remoteMacConnectWindow.window === window)
            }
            #expect(NSApp.windows.filter { $0.identifier?.rawValue == "cmux.connectRemoteMac" && $0.isVisible } == [window])
            window.close()
            await tearDown()
        }

        private func item(titled title: String, in menu: NSMenu) -> NSMenuItem? {
            menu.update()
            for item in menu.items {
                if item.title == title { return item }
                if let found = item.submenu.flatMap({ self.item(titled: title, in: $0) }) { return found }
            }
            return nil
        }

        private func table(in view: NSView) -> NSTableView? {
            view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first
        }

        /// The table waits for the release, so that has to be in the queue first.
        private func click(row: Int, of table: NSTableView) throws {
            let rect = table.rect(ofRow: row)
            // Away from the Open button.
            let point = table.convert(NSPoint(x: rect.minX + 330, y: rect.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: table.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0
                ))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: false)
            table.mouseDown(with: try event(.leftMouseDown))
        }

        /// AppKit doesn't publish when a list has its rows or a window is on screen.
        private func eventually(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<300 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }
}
