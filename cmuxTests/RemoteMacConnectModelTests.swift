import AppKit
import CmuxCloud
import CmuxCommandPalette
import CmuxRemoteMac
import CmuxSettings
import CmuxSettingsUI
import CmuxSurfaceCatalogModel
import Foundation
import Security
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
            _ name: String, _ phase: DeviceLink.Phase = .idle, failure: String? = nil, workspaces: [String] = [],
            groups: [String: RemoteMacWorkspaceGroup] = [:]
        ) -> RemoteMacHosts.Entry {
            RemoteMacHosts.Entry(
                host: PairedHost(
                    id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: name, instanceTag: "tag"),
                    address: RemoteMacAddress(host: "\(name.lowercased()).local", port: 5000), pairedAt: Date()
                ),
                phase: phase, failure: failure,
                workspaces: workspaces.enumerated().map {
                    SurfaceRemoteWorkspace(id: $1, name: $1, index: $0, focused: false)
                },
                groups: groups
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
            #expect(model.selection == id)

            shared.workspace.setCustomTitle("api server")
            model.select(nil)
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
            await model.open(workspaceID: shared.id.uuidString, on: id)
            #expect(opened == 1)
            #expect(laptop.panes(of: host).count == 1)
            #expect(model.notices.isEmpty)

            await model.open(workspaceID: UUID().uuidString, on: id)
            #expect(opened == 1)
            #expect(model.notices.map(\.text) == ["This workspace is no longer open on the other Mac."])
            model.dismissNotice(try #require(model.notices.first).id)
            #expect(model.notices.isEmpty)
            model.disconnectSelection()
            #expect(row(id)?.state == .notConnected)
            #expect(row(id)?.workspaces.isEmpty == true)
            await tearDown(host, other)
        }

        /// Selecting is not enough, so the buttons can be used without dialing.
        @Test func choosingAHostConnectsIt() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await model.reload()
            model.select(nil)
            model.connectSelection()
            model.select(id)
            #expect(row(id)?.state == .notConnected)
            model.startEditingAddress()
            #expect(model.addressEdit?.id == id)
            model.addressEdit = nil
            model.askToRemoveSelection()
            #expect(model.removalCandidate?.id == id)
            model.removalCandidate = nil
            #expect(row(id)?.state == .notConnected)
            #expect(await laptop.resolver.names.isEmpty)
            #expect(laptop.keychain.reads == 0)

            model.connectSelection()
            #expect(row(id)?.state == .connecting)
            await laptop.wait { row(id)?.state == .connected }
            // Asking again leaves the connection alone.
            model.connectSelection()
            #expect(row(id)?.state == .connected)
            #expect(await laptop.resolver.names.count == 1)
            #expect(row(id)?.actions == [.disconnect, .editAddress, .remove])

            model.disconnectSelection()
            #expect(row(id)?.actions == [.connect, .editAddress, .remove])
            model.connectSelection()
            await laptop.wait { row(id)?.state == .connected }
            #expect(await laptop.resolver.names.count == 2)
            await tearDown(host)
        }

        /// The key failed before there was a link, and the link failed.
        @Test func aFailureStaysReadableDuringTheNextAttempt() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            model.select(id)
            laptop.keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
            model.connectSelection()
            await laptop.wait { row(id)?.state == .failed }
            let keyProblem = try #require(row(id)?.problem)
            #expect(keyProblem.contains("keychain"))
            laptop.keychain.fail(with: nil)
            await host.host.setAllowsConnections(false)
            model.connectSelection()
            #expect(row(id)?.state == .connecting)
            #expect(row(id)?.problem == keyProblem)

            await laptop.wait { row(id)?.state == .retrying }
            let problem = try #require(row(id)?.problem)
            #expect(problem.hasPrefix("Couldn't reach Studio."))
            await laptop.resolver.hold()
            model.connectSelection()
            #expect(row(id)?.state == .connecting)
            #expect(row(id)?.problem == problem)

            await host.host.setAllowsConnections(true)
            await host.wait { host.host.state == .listening(port: host.preferences.port) }
            await laptop.resolver.release()
            await laptop.wait { row(id)?.state == .connected }
            #expect(row(id)?.problem == nil)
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

        // MARK: Opening a group

        /// A connected host with "api server", and the group "Website" with "docs" and "blog".
        private func entryWithAGroup(_ name: String) -> RemoteMacHosts.Entry {
            let website = RemoteMacWorkspaceGroup(id: "group", name: "Website")
            return entry(
                name, .connected, workspaces: ["api server", "docs", "blog"], groups: ["docs": website, "blog": website]
            )
        }

        @Test func aHeadingCountsItsWorkspaces() async {
            let website = RemoteMacWorkspaceGroup(id: "a", name: "Website"), shop = RemoteMacWorkspaceGroup(id: "b", name: "Shop")
            let model = RemoteMacConnectModel(hosts: RemoteMacTestHostList([entry(
                "Studio", .connected, workspaces: ["one", "two", "three", "four"],
                groups: ["one": website, "two": shop, "three": website, "four": website]
            )]))
            #expect(model.rows.first?.sections.map(\.workspaceCount) == ["3 workspaces", "1 workspace"])
            await tearDown()
        }

        @Test func aGroupOpensWithProgress() async {
            let studio = entryWithAGroup("Studio"), mini = entryWithAGroup("Mini")
            let list = RemoteMacTestHostList([studio, mini])
            let model = RemoteMacConnectModel(hosts: list)
            var opened = 0
            model.onOpened = {
                // The window closes here, and must not count as one that is still busy.
                #expect(!model.isOpening)
                opened += 1
            }
            var seen: [RemoteMacGroupProgress?] = []
            list.openGroup = { progress in
                seen.append(model.openingGroup)
                for done in 0...2 {
                    progress(done, 2)
                    seen.append(model.openingGroup)
                }
                #expect(opened == 0)
                return RemoteMacGroupOpening(groupID: UUID(), failed: [])
            }
            await model.openGroup("group", on: mini.id)
            #expect(list.calls == [.openGroup("group", mini.id)])
            #expect(seen == [(0, 0), (0, 2), (1, 2), (2, 2)].map {
                RemoteMacGroupProgress(id: "group", host: mini.id, done: $0, total: $1)
            })
            #expect(seen.map { $0?.text } == [nil, "0 of 2", "1 of 2", "2 of 2"])
            #expect(opened == 1)
            #expect(model.openingGroup == nil)
            #expect(model.notices.isEmpty)
            await tearDown()
        }

        @Test(arguments: [
            (["docs", "blog"], "2 workspaces of Website couldn't be opened: docs, blog."),
            (["docs"], "docs of Website couldn't be opened."),
            (["a", "b", "c", "d", "e"], "5 workspaces of Website couldn't be opened: a, b, c, d, e."),
            (["a", "b", "c", "d", "e", "f"], "6 workspaces of Website couldn't be opened: a, b, c, d, e, 1 more."),
            ((1...20).map(String.init), "20 workspaces of Website couldn't be opened: 1, 2, 3, 4, 5, 15 more."),
            (["100% %@ %lld"], "100% %@ %lld of Website couldn't be opened."),
            (
                [String(repeating: "x", count: 256), String(repeating: "y", count: 40)],
                "2 workspaces of Website couldn't be opened: \(String(repeating: "x", count: 39))…, \(String(repeating: "y", count: 40))."
            ),
        ])
        func whatFailedIsNamedAndTheWindowStays(_ failed: [String], _ text: String) async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            var opened = 0
            model.onOpened = { opened += 1 }
            list.openGroup = { _ in RemoteMacGroupOpening(groupID: UUID(), failed: failed) }
            await model.openGroup("group", on: host.id)
            #expect(model.notices.map(\.text) == [text])
            #expect(model.notices.first?.subject == .host(host.id))
            #expect(opened == 0)
            #expect(!model.isOpening)

            // The next attempt starts without it.
            list.openGroup = { _ in
                #expect(model.notices.isEmpty)
                return RemoteMacGroupOpening(groupID: UUID(), failed: failed)
            }
            await model.openGroup("group", on: host.id)
            model.dismissNotice(try #require(model.notices.first).id)
            #expect(model.notices.isEmpty)
            await tearDown()
        }

        @Test func onlyOneThingOpensAtATime() async {
            let studio = entryWithAGroup("Studio"), mini = entryWithAGroup("Mini")
            let list = RemoteMacTestHostList([studio, mini])
            let model = RemoteMacConnectModel(hosts: list)
            let openMore = {
                #expect(model.isOpening)
                for host in [studio.id, mini.id] {
                    await model.open(workspaceID: "api server", on: host)
                    await model.openGroup("group", on: host)
                }
            }
            list.openGroup = { _ in
                await openMore()
                return RemoteMacGroupOpening(groupID: UUID(), failed: [])
            }
            list.openWorkspace = openMore
            await model.openGroup("group", on: studio.id)
            #expect(list.calls == [.openGroup("group", studio.id)])
            #expect(!model.isOpening)
            await model.open(workspaceID: "docs", on: studio.id)
            #expect(list.calls == [.openGroup("group", studio.id), .open("docs", studio.id)])
            #expect(!model.isOpening)
            await tearDown()
        }

        @Test(arguments: [
            (SurfaceCatalogError.nothingToOpen("Website"), "No workspace of Website has a terminal, so there is nothing to open."),
            (
                SavedWorkspaceGroupError.tooManyWorkspaces(limit: 128),
                "The window can't hold any more workspaces. The limit is 128. Close some of them, then open Website again."
            ),
            (RemoteMacHosts.Failure.groupNotFound, "This group is no longer open on the other Mac."),
        ] as [(any Error, String)])
        func aGroupThatDoesNotOpenSaysWhy(_ error: any Error, _ text: String) async {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            var opened = 0
            model.onOpened = { opened += 1 }
            list.openGroup = { _ in throw error }
            await model.openGroup("group", on: host.id)
            #expect(model.notices.map(\.text) == [text])
            #expect(opened == 0)
            #expect(!model.isOpening)
            await tearDown()
        }

        @Test func otherErrorsReadAsForASingleWorkspace() async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            for error in [DeviceLinkError.notConnected, RemoteMacConnectionError.unreachable] as [any Error] {
                list.openWorkspace = { throw error }
                list.openGroup = { _ in throw error }
                await model.open(workspaceID: "docs", on: host.id)
                let text = try #require(model.notices.first?.text)
                model.dismissNotice(try #require(model.notices.first).id)
                await model.openGroup("group", on: host.id)
                #expect(model.notices.map(\.text) == [text])
            }
            await tearDown()
        }

        @Test func aFullWindowIsNamedAsTheReason() async {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            list.openGroup = { _ in RemoteMacGroupOpening(groupID: UUID(), failed: ["docs", "blog"], windowLimit: 128) }
            await model.openGroup("group", on: host.id)
            #expect(model.notices.map(\.text) == [
                "2 workspaces of Website couldn't be opened: docs, blog.\nThe window can't hold any more workspaces. The limit is 128.",
            ])
            await tearDown()
        }

        /// Only the user's own closing needs no words. A canceled request means that the connection ended.
        @Test func onlyWhatTheUserClosedNeedsNoMessage() async {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            await model.reload()
            var opened = 0
            model.onOpened = { opened += 1 }
            list.openWorkspace = { throw CancellationError() }
            await model.open(workspaceID: "docs", on: host.id)
            #expect(model.notices.count == 1)
            #expect(opened == 0)

            list.openWorkspace = { throw RemoteMacGroupError.closedHere }
            await model.open(workspaceID: "docs", on: host.id)
            #expect(model.notices.isEmpty)
            #expect(opened == 1)
            await tearDown()
        }

        enum Form: CaseIterable, Sendable { case pairing, address, removal }
        enum Way: CaseIterable, Sendable { case open, openGroup }

        /// What the user has typed must not go away with the window.
        @Test(arguments: Form.allCases, Way.allCases)
        func theWindowStaysWhileAFormIsOpen(_ form: Form, _ way: Way) async {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let model = RemoteMacConnectModel(hosts: list)
            await model.reload()
            var opened = 0
            model.onOpened = { opened += 1 }
            var opensForm = true
            func work() {
                guard opensForm else { return }
                switch form {
                case .pairing: model.startPairing()
                case .address: model.startEditingAddress()
                case .removal: model.askToRemoveSelection()
                }
            }
            func open() async {
                switch way {
                case .open: await model.open(workspaceID: "docs", on: host.id)
                case .openGroup: await model.openGroup("group", on: host.id)
                }
            }
            list.openWorkspace = { work() }
            list.openGroup = { _ in
                work()
                return RemoteMacGroupOpening(groupID: UUID(), failed: [])
            }
            await open()
            #expect(opened == 0)
            #expect(!model.isOpening)
            #expect(model.notices.isEmpty)
            #expect(model.pairing != nil || model.addressEdit != nil || model.removalCandidate != nil)

            model.pairing = nil
            model.addressEdit = nil
            model.removalCandidate = nil
            opensForm = false
            await open()
            #expect(opened == 1)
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

        // MARK: Finding hosts

        private func found(
            _ name: String, _ source: RemoteMacFoundHost.Source = .tailscale, showsCode: Bool = false,
            id: RemoteMacID = MobileHostAuthorizationTests.newMacID(), port: UInt16 = 47611
        ) -> RemoteMacFoundHost {
            RemoteMacFoundHost(
                id: id, name: name,
                address: RemoteMacAddress(host: source == .tailscale ? "100.64.0.1" : "\(name.lowercased()).local", port: port),
                source: source, showsCode: showsCode
            )
        }

        @Test func aFoundHostNeedsOnlyItsCode() async throws {
            let list = RemoteMacTestHostList()
            list.pairingError = RemoteMacConnectionError.unreachable
            let model = RemoteMacConnectModel(hosts: list)
            model.startPairing()
            #expect(await eventually { list.searches == 1 })
            #expect(model.pairing?.selectedHost == nil)
            let mini = found("Mini"), studio = found("Studio", .localNetwork, showsCode: true, port: 5000)
            list.find(mini)
            #expect(await eventually { model.pairing?.selectedHost == mini })
            #expect(model.pairing?.canPair == false)
            // The one that shows a code is the one that the user is about to pair with.
            list.find(mini, studio)
            #expect(await eventually { model.pairing?.selectedHost == studio })
            model.pairing?.code = PairingCode().display
            #expect(model.pairing?.canPair == true)
            await model.pair()?.value
            #expect(list.pairings == ["studio.local:5000"])
            #expect(model.pairing?.problem == "Couldn't reach Studio. Check that it's awake and that dmux there allows connections from your other Macs.")

            // It was chosen by pairing with it, so what is found later doesn't change that.
            list.find(mini, found("Air", .localNetwork, showsCode: true), studio)
            #expect(await eventually { model.pairing?.findings.hosts.count == 3 })
            #expect(model.pairing?.selectedHost == studio)
            model.endPairing()
            await tearDown()
        }

        @Test func whatTheUserTypedOrChoseStays() async throws {
            let list = RemoteMacTestHostList()
            list.pairingError = RemoteMacConnectionError.unreachable
            let model = RemoteMacConnectModel(hosts: list)
            model.startPairing()
            #expect(await eventually { list.searches == 1 })
            model.pairing?.address = "office.local"
            let studio = found("Studio", .localNetwork, showsCode: true), mini = found("Mini")
            list.find(studio, mini)
            #expect(await eventually { model.pairing?.findings.hosts.count == 2 })
            #expect(model.pairing?.selectedHost == nil)
            model.pairing?.code = PairingCode().display
            await model.pair()?.value
            #expect(list.pairings == ["office.local"])

            model.pairing?.choice = .found(mini.id)
            #expect(model.pairing?.selectedHost == mini)
            model.pairing?.choice = .address
            #expect(model.pairing?.selectedHost == nil)
            model.endPairing()
            await tearDown()
        }

        /// Someone else can show a code at the same time, or a device can claim to.
        @Test func whoeverIsTypingKeepsWhatIsSelected() async throws {
            let list = RemoteMacTestHostList()
            let model = RemoteMacConnectModel(hosts: list)
            let mini = found("Mini"), studio = found("Studio", .localNetwork, showsCode: true)
            model.startPairing()
            #expect(await eventually { list.searches == 1 })
            list.find(mini)
            #expect(await eventually { model.pairing?.selectedHost == mini })
            model.pairing?.code = "K7"
            list.find(mini, studio)
            #expect(await eventually { model.pairing?.findings.hosts.count == 2 })
            #expect(model.pairing?.selectedHost == mini)
            model.endPairing()

            // A code that was there first isn't Mini's just because Mini is found first.
            model.startPairing()
            #expect(await eventually { list.searches == 2 })
            model.pairing?.code = PairingCode().display
            list.find(mini)
            #expect(await eventually { model.pairing?.selectedHost == mini })
            list.find(mini, studio)
            #expect(await eventually { model.pairing?.selectedHost == studio })
            model.endPairing()

            // The address field must not go away while the user corrects what is in it.
            model.startPairing()
            #expect(await eventually { list.searches == 3 })
            model.pairing?.address = "o"
            list.find(studio)
            #expect(await eventually { model.pairing?.findings.hosts.count == 1 })
            model.pairing?.address = ""
            #expect(model.pairing?.selectedHost == nil)
            model.endPairing()
            await tearDown()
        }

        /// Also ends a search that is running, and the form then asks only for an address.
        @Test func policyForbidsSearching() async throws {
            struct Nothing: RemoteMacLocalSearching {
                let started: AsyncStream<Bool>.Continuation
                func events() -> AsyncStream<RemoteMacLocalSearchEvent> {
                    let (events, event) = AsyncStream<RemoteMacLocalSearchEvent>.makeStream()
                    started.yield(true)
                    event.onTermination = { [started] _ in started.yield(false) }
                    return events
                }
            }
            let (changes, change) = AsyncStream<Bool>.makeStream()
            var running = changes.makeAsyncIterator()
            let finding = RemoteMacTestLaptop(makeFinder: { identify in
                RemoteMacFinder(local: Nothing(started: change), tailscaleStatus: { nil }, identify: identify)
            })
            await finding.hosts.start()
            let model = RemoteMacConnectModel(hosts: finding.hosts)
            model.startPairing()
            #expect(await running.next() == true)
            #expect(model.pairing?.isSearching == true)
            finding.ban.turnOn()
            finding.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            #expect(await running.next() == false)
            await finding.wait { model.pairing?.isSearching == false }
            model.endPairing()

            model.startPairing()
            await finding.wait { model.pairing?.isSearching == false }
            model.endPairing()
            // It would have started by now.
            change.finish()
            #expect(await running.next() == nil)
            finding.tearDown()
            await tearDown()
        }

        @Test func pairedHostsAreLeftOutUnlessTheyHaveToPairAgain() async throws {
            let paired = entry("Studio")
            var forgotten = entry("Mini")
            forgotten.needsPairing = true
            let list = RemoteMacTestHostList([paired, forgotten])
            let model = RemoteMacConnectModel(hosts: list)
            model.startPairing()
            #expect(await eventually { list.searches == 1 })
            let again = found("Mini", id: forgotten.id), new = found("Air")
            list.find(found("Studio", .localNetwork, showsCode: true, id: paired.id), again, new, isLocalNetworkDenied: true)
            #expect(await eventually { model.pairing?.findings.hosts == [again, new] })
            #expect(model.pairing?.findings.isLocalNetworkDenied == true)
            model.endPairing()
            await tearDown()
        }

        enum SearchEnd: CaseIterable, Sendable { case cancel, sheet, window }

        /// macOS asks for access to the local network with the first search, so there is none before.
        @Test(arguments: SearchEnd.allCases)
        func theSearchRunsOnlyWhileTheFormIsOpen(_ end: SearchEnd) async throws {
            let list = RemoteMacTestHostList()
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            let model = try #require(controller.model)
            #expect(list.searches == 0)
            model.startPairing()
            #expect(await eventually { list.runningSearches == 1 })
            switch end {
            case .cancel: model.endPairing()
            case .sheet: model.pairing = nil
            case .window: controller.window?.close()
            }
            #expect(await eventually { list.runningSearches == 0 })
            #expect(list.searches == 1)
            controller.window?.close()
            await tearDown()
        }

        /// The real finder, dialer and host, without the real network's search.
        @Test func aHostIsFoundThroughItsKeyAndPaired() async throws {
            struct Announcements: RemoteMacLocalSearching {
                let port: UInt16
                func events() -> AsyncStream<RemoteMacLocalSearchEvent> {
                    AsyncStream { $0.yield(.candidates([RemoteMacCandidate(
                        name: "Studio", address: RemoteMacAddress(host: "studio.local", port: port), source: .localNetwork
                    )])) }
                }
            }
            let host = makeHost()
            await host.listen()
            let port = host.preferences.port
            let finding = RemoteMacTestLaptop(makeFinder: { identify in
                RemoteMacFinder(local: Announcements(port: port), tailscaleStatus: { nil }, identify: identify)
            })
            await finding.hosts.start()
            let model = RemoteMacConnectModel(hosts: finding.hosts)
            model.startPairing()
            await finding.wait { model.pairing?.selectedHost?.id == host.identity.id }
            // Looking is not connecting.
            #expect(host.host.connected.isEmpty)
            #expect(try await host.store.pairings().laptops.isEmpty)
            model.pairing?.code = try await host.host.startPairing().display
            await model.pair()?.value
            #expect(model.pairing == nil)
            #expect(model.selection == host.identity.id)

            // It is paired now, and not offered again until it has forgotten this Mac.
            await finding.wait { finding.hosts.entries.first?.phase == .connected }
            try await host.host.remove(finding.identity.id)
            await finding.wait { finding.hosts.entries.first?.needsPairing == true }
            model.startPairing()
            await finding.wait { model.pairing?.selectedHost?.id == host.identity.id }
            model.endPairing()
            finding.tearDown()
            await tearDown(host)
        }

        // MARK: Changing a pairing

        /// Trying again and another address are safe, because each attempt checks for the key of the Mac
        /// that was paired. Nothing accepts the other key.
        @Test func differentKeyOffersNoWayToContinue() async throws {
            let host = makeHost(), other = makeHost()
            await start(host, other)
            let id = try await laptop.addPairing(with: host)
            try await laptop.hosts.setAddress("studio.local:\(other.preferences.port)", for: id)
            model.select(id)
            model.connectSelection()
            await laptop.wait { row(id)?.state == .failed }
            #expect(row(id)?.problem == "This isn't the Mac you paired with.")
            #expect(row(id)?.actions == [.connect, .editAddress, .remove])

            model.connectSelection()
            #expect(row(id)?.state == .connecting)
            await laptop.wait { row(id)?.state == .failed }
            #expect(row(id)?.problem == "This isn't the Mac you paired with.")
            #expect(other.requests.all.isEmpty)
            #expect(try await laptop.store.pairings().hosts.map(\.id) == [id])

            // The right Mac is at another address.
            model.startEditingAddress()
            model.addressEdit?.address = "studio.local:\(host.preferences.port)"
            await model.saveAddress()
            await laptop.wait { row(id)?.state == .connected }
            await tearDown(host, other)
        }

        @Test func editingAnAddressRedials() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            // Nothing listens on this port.
            try await laptop.hosts.setAddress("studio.local:1", for: id)
            model.select(id)
            model.connectSelection()
            await laptop.wait { row(id)?.state == .retrying }
            #expect(row(id)?.problem?.hasPrefix("Couldn't reach Studio.") == true)

            model.startEditingAddress()
            #expect(model.addressEdit?.address == "studio.local:1")
            #expect(model.addressEdit?.currentAddress == "studio.local:1")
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

        private let unreachable = "The pairing was removed on this Mac, but \"Mini\" couldn't be reached and still lists this Mac as paired. Remove this Mac there, too."

        @Test func removalReportsAnUnreachableHost() async throws {
            let host = makeHost(), away = makeHost(name: "Mini")
            await start(host, away)
            let id = try await laptop.addPairing(with: host), awayID = try await laptop.addPairing(with: away)
            await away.host.setAllowsConnections(false)
            laptop.notices.beginShowing()

            model.select(awayID)
            await laptop.resolver.hold()
            let removal = Task { await model.remove(awayID) }
            await laptop.resolver.waitForLookups(1)
            #expect(row(awayID)?.state == .removing)
            #expect(row(awayID)?.actions == [])
            #expect(laptop.entry(awayID)?.isRemoving == true)
            await laptop.resolver.release()
            await removal.value
            #expect(model.notices.map(\.text) == [unreachable])
            #expect(model.rows.map(\.id) == [id])
            #expect(model.selection == nil)

            // Neither an opened workspace nor another removal takes it away.
            await laptop.connect(id)
            await laptop.wait { row(id)?.workspaces.isEmpty == false }
            await model.open(workspaceID: shared.id.uuidString, on: id)
            #expect(laptop.panes(of: host).count == 1)
            #expect(model.notices.map(\.text) == [unreachable])
            await model.remove(id)
            #expect(model.rows.isEmpty)
            #expect(try await host.store.pairings().laptops.isEmpty)
            #expect(model.notices.map(\.text) == [unreachable])
            model.dismissNotice(try #require(model.notices.first).id)
            #expect(model.notices.isEmpty)
            await tearDown(host, away)
        }

        @Test func aRemovalThatIsNotSavedIsReported() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            laptop.notices.beginShowing()
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: laptop.folder.path)
            await model.remove(id)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: laptop.folder.path)
            #expect(model.notices.map(\.text) == [
                "Studio was removed, but the change couldn't be saved. It may be listed again after dmux restarts.",
            ])
            await tearDown(host)
        }

        /// The window goes away while the host is asked, or before the user has read the result.
        @Test func aResultOutlivesTheWindow() async throws {
            let away = makeHost(name: "Mini")
            await start(away)
            let id = try await laptop.addPairing(with: away)
            await away.host.setAllowsConnections(false)
            let controller = RemoteMacConnectWindowController(hosts: laptop.hosts)
            await controller.show().value
            await laptop.resolver.hold()
            let model = try #require(controller.model)
            let removal = Task { await model.remove(id) }
            await laptop.resolver.waitForLookups(1)
            controller.window?.close()
            #expect(controller.model == nil)
            await laptop.resolver.release()
            await laptop.wait { laptop.alerts.texts == [unreachable] }
            await removal.value
            await laptop.wait { laptop.notices.unread.isEmpty }

            await controller.show().value
            laptop.notices.add(RemoteMacNotice(about: .host(id), text: unreachable))
            #expect(controller.model?.notices.map(\.text) == [unreachable])
            controller.window?.close()
            #expect(laptop.notices.unread.count == 1)
            await controller.show().value
            #expect(controller.model?.notices.map(\.text) == [unreachable])
            controller.model?.dismissNotice(try #require(laptop.notices.unread.first).id)
            #expect(laptop.notices.unread.isEmpty)
            controller.window?.close()

            // With no window again, the next one is an alert. There was none in between.
            laptop.notices.add(RemoteMacNotice(about: .host(id), text: "Last"))
            await laptop.wait { laptop.alerts.texts == [unreachable, "Last"] }
            await tearDown(away)
        }

        // MARK: The window

        /// A list takes clicks only in the key window.
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
        }

        private func showKeyWindow(_ model: RemoteMacConnectModel) -> (window: NSWindow, content: NSView) {
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 340), styleMask: [.titled], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: RemoteMacConnectRootView(model: model, onClose: {}))
            window.contentView = content
            window.orderFront(nil)
            return (window, content)
        }

        @Test func returnAndADoubleClickConnectAndAClickSelects() async throws {
            let connected = entry("Studio", .connected, workspaces: ["api server", "notes"])
            let idle = entry("Mini"), last = entry("Air")
            let list = RemoteMacTestHostList([connected, idle, last])
            let model = RemoteMacConnectModel(hosts: list)
            await model.reload()
            let (window, content) = showKeyWindow(model)
            // Studio, its two workspaces, Mini and Air.
            #expect(await eventually { table(in: content)?.numberOfRows == 5 })
            let table = try #require(table(in: content))
            window.makeFirstResponder(table)
            #expect(model.selection == connected.id)
            // Return must not end a connection.
            try pressReturn(in: window)

            // A workspace can't be selected.
            try click(row: 1, of: table)
            try click(row: 3, of: table)
            #expect(await eventually { model.selection == idle.id })
            #expect(list.calls.isEmpty)
            // The rows stay where they are, so a double-click hits one host.
            #expect(table.numberOfRows == 5)

            try pressReturn(in: window)
            #expect(await eventually { list.calls == [.connect(idle.id)] })
            try click(row: 4, of: table, count: 2)
            #expect(await eventually { list.calls == [.connect(idle.id), .connect(last.id)] })
            #expect(model.selection == last.id)
            window.close()
            await tearDown()
        }

        /// Two hosts can have a group with the same ID, for example after one was set up from a copy of the other.
        @Test func aGroupHasAHeadingThatCannotBeSelected() async throws {
            let website = RemoteMacWorkspaceGroup(id: "group", name: "Website")
            let hosts = ["Studio", "Mini"].map {
                entry($0, .connected, workspaces: ["notes", "docs", "shop"], groups: ["docs": website, "shop": website])
            }
            let model = RemoteMacConnectModel(hosts: RemoteMacTestHostList(hosts))
            await model.reload()
            let (window, content) = showKeyWindow(model)
            // Each host, its three workspaces and the heading.
            #expect(await eventually { table(in: content)?.numberOfRows == 10 })
            let table = try #require(table(in: content))
            window.makeFirstResponder(table)
            for row in [2, 7] {
                try click(row: row, of: table)
                #expect(table.selectedRow == 0)
                #expect(model.selection == hosts[0].id)
            }
            // A click on a host shows that clicks arrive.
            try click(row: 5, of: table)
            #expect(await eventually { model.selection == hosts[1].id })
            #expect(table.numberOfRows == 10)
            window.close()
            await tearDown()
        }

        /// Two hosts have a group with the same ID, so a wrong one could open.
        @Test func theButtonOfAHeadingOpensThatGroup() async throws {
            let hosts = ["Studio", "Mini"].map(entryWithAGroup)
            let list = RemoteMacTestHostList(hosts)
            let model = RemoteMacConnectModel(hosts: list)
            await model.reload()
            let (window, content) = showKeyWindow(model)
            // Each host, its three workspaces and the heading.
            #expect(await eventually { table(in: content)?.numberOfRows == 10 })
            let table = try #require(table(in: content))
            try clickButton(ofRow: 7, of: table)
            #expect(await eventually { list.calls == [.openGroup("group", hosts[1].id)] })
            #expect(await eventually { !model.isOpening })
            // The button of a workspace still opens only that.
            try clickButton(ofRow: 3, of: table)
            #expect(await eventually { list.calls.last == .open("docs", hosts[0].id) })
            #expect(list.calls.count == 2)
            window.close()
            await tearDown()
        }

        /// The next window shows how far it is, and later what failed.
        @Test func anOpeningOutlivesTheWindow() async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            list.openGroup = { progress in
                progress(1, 2)
                controller.window?.close()
                #expect(controller.model == nil)
                await controller.show().value
                #expect(controller.model?.openingGroup?.done == 1)
                await controller.model?.open(workspaceID: "api server", on: host.id)
                progress(2, 2)
                #expect(controller.model?.openingGroup?.done == 2)
                controller.window?.close()
                return RemoteMacGroupOpening(groupID: UUID(), failed: ["docs"])
            }
            await controller.model?.openGroup("group", on: host.id)
            #expect(list.calls == [.openGroup("group", host.id)])

            await controller.show().value
            let window = try #require(controller.window)
            #expect(controller.model?.notices.map(\.text) == ["docs of Website couldn't be opened."])
            #expect(controller.model?.isOpening == false)
            // As in any new window, the list gets the focus.
            #expect(await eventually { window.firstResponder is NSTableView })
            window.close()
            await controller.show().value
            #expect(controller.model?.notices.isEmpty == true)
            controller.window?.close()
            await tearDown()
        }

        /// The user opened it again to look at something. It closes only for what is opened in it.
        @Test func aWindowThatWasOpenedAgainStays() async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            list.openGroup = { _ in
                controller.window?.close()
                await controller.show().value
                return RemoteMacGroupOpening(groupID: UUID(), failed: [])
            }
            await controller.model?.openGroup("group", on: host.id)
            #expect(controller.window?.isVisible == true)
            #expect(controller.model?.isOpening == false)

            list.openGroup = { _ in RemoteMacGroupOpening(groupID: UUID(), failed: []) }
            await controller.model?.openGroup("group", on: host.id)
            #expect(controller.window == nil)
            await tearDown()
        }

        @Test func theNextWindowStartsWithoutForms() async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            list.openGroup = { _ in
                controller.model?.startPairing()
                controller.model?.startEditingAddress()
                controller.model?.askToRemoveSelection()
                #expect(controller.model?.removalCandidate != nil)
                controller.window?.close()
                await controller.show().value
                #expect(controller.model?.isOpening == true)
                #expect(controller.model?.pairing == nil)
                #expect(controller.model?.addressEdit == nil)
                #expect(controller.model?.removalCandidate == nil)
                return RemoteMacGroupOpening(groupID: UUID(), failed: [])
            }
            await controller.model?.openGroup("group", on: host.id)
            controller.window?.close()
            await tearDown()
        }

        /// Without a window, only something to say is a reason to keep it.
        @Test(arguments: [[], ["docs"]])
        func aModelWithNothingToSayGoes(failed: [String]) async throws {
            let host = entryWithAGroup("Studio")
            let list = RemoteMacTestHostList([host])
            let controller = RemoteMacConnectWindowController(hosts: list)
            await controller.show().value
            let isGone = { [weak model = controller.model] in model == nil }
            list.openGroup = { _ in
                controller.window?.close()
                return RemoteMacGroupOpening(groupID: UUID(), failed: failed)
            }
            await Task { await controller.model?.openGroup("group", on: host.id) }.value
            #expect(await eventually { isGone() == failed.isEmpty })
            await controller.show().value
            #expect(controller.model?.notices.count == failed.count)
            controller.window?.close()
            #expect(await eventually(isGone))
            await tearDown()
        }

        /// VoiceOver finds the button, or in its place how far it is.
        @Test func aHeadingIsReadAloud() async {
            // SwiftUI makes no elements before an assistive client asks for them, and there is none in a test.
            // The methods for it are deprecated and have no replacement, so they are called by name.
            let client = "AXEnhancedUserInterface"
            let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
            let hadClient = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: client)?
                .takeUnretainedValue() as? NSNumber
            NSApp.perform(set, with: NSNumber(true), with: client)
            defer { NSApp.perform(set, with: hadClient ?? NSNumber(false), with: client) }
            func texts(progress: String?) async -> [String] {
                let content = NSHostingView(rootView: RemoteMacConnectGroupView(
                    name: "Website", workspaceCount: "3 workspaces", canOpen: progress == nil, progress: progress, onOpen: {}
                ))
                window.contentView = content
                content.layoutSubtreeIfNeeded()
                _ = await eventually { accessibleTexts(in: content).count == 3 }
                return accessibleTexts(in: content)
            }
            #expect(await texts(progress: nil) == ["Website", "3 workspaces", "Open the group Website"])
            #expect(await texts(progress: "2 of 5") == ["Website", "3 workspaces", "Opening the group Website: 2 of 5"])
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
            #expect(await eventually { window.firstResponder is NSTableView })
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

        /// The label and the value of each element that isn't only a container.
        private func accessibleTexts(in element: NSObject) -> [String] {
            func read(_ attribute: NSAccessibility.Attribute, _ getter: String) -> Any? {
                CloudTreeHeaderActionsTests.accessibilityAttribute(attribute, getter: getter, of: element)
            }
            let children = NSAccessibility.unignoredChildren(from: read(.children, "accessibilityChildren") as? [Any] ?? [])
                .compactMap { $0 as? NSObject }
            guard children.isEmpty else { return children.flatMap(accessibleTexts) }
            let texts = [read(.description, "accessibilityLabel"), read(.value, "accessibilityValue")]
            return [texts.compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: ": ")]
        }

        private func table(in view: NSView) -> NSTableView? {
            view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first
        }

        /// The table waits for the release, so that has to be in the queue first.
        private func click(row: Int, of table: NSTableView, count: Int = 1) throws {
            let rect = table.rect(ofRow: row)
            // Away from the Open button.
            let point = table.convert(NSPoint(x: rect.minX + 330, y: rect.midY), to: nil)
            for number in 1...count {
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try #require(NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: table.window?.windowNumber ?? 0, context: nil, eventNumber: number,
                        clickCount: number, pressure: type == .leftMouseDown ? 1 : 0
                    ))
                }
                NSApp.postEvent(try event(.leftMouseUp), atStart: false)
                table.mouseDown(with: try event(.leftMouseDown))
            }
        }

        /// Clicks at the start of the last column. The click goes through the window, as from a mouse.
        private func clickButton(ofRow row: Int, of table: NSTableView) throws {
            let window = try #require(table.window)
            let rect = table.rect(ofRow: row)
            let point = table.convert(
                NSPoint(x: rect.maxX - RemoteMacConnectRowView.stateWidth, y: rect.midY), to: nil
            )
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0
                ))
                // The button may wait for the release, so that is in the queue first.
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: false) } else { window.sendEvent(event) }
            }
        }

        private func pressReturn(in window: NSWindow) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36
            ))
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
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
