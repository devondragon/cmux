import CmuxRemoteMac
import CmuxSettingsUI
import Foundation
import Observation

/// Fork: connects the Remote Macs settings page to both sides of pairing.
@MainActor
struct RemoteMacSettingsSource {
    let host: RemoteMacHost
    let hosts: RemoteMacHosts
    let addresses: RemoteMacAddressBook
    /// How long to wait for the listener before there is no pairing code.
    var listenerLimit = Duration.seconds(5)
    /// Measures ``listenerLimit``.
    var clock: any Clock<Duration> = ContinuousClock()
    let showConnectWindow: () -> Void

    var actions: RemoteMacsSettingsActions {
        RemoteMacsSettingsActions(
            updates: { updates() },
            setAllowed: { await host.setAllowsConnections($0) },
            setPort: { port in
                guard let port = UInt16(exactly: port) else { return }
                await host.setPort(port)
            },
            setKeepsAwake: { host.setKeepsAwake($0) },
            startPairing: { await startPairing() },
            cancelPairing: { await host.cancelPairing() },
            pairedNames: { pairedNames() },
            removeLaptop: { await removeLaptop($0) },
            removeHost: { hex in
                guard let id = RemoteMacID(hex: hex) else { return }
                // The notices say what went wrong.
                _ = try? await hosts.remove(id)
            },
            dismissNotice: { hosts.notices.dismiss($0) },
            showConnectWindow: showConnectWindow
        )
    }

    // MARK: State

    private func updates() -> AsyncStream<RemoteMacsSettingsSnapshot> {
        let (updates, update) = AsyncStream<RemoteMacsSettingsSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let first = snapshot()
        update.yield(first)
        // The page shows the notices for as long as it listens.
        hosts.notices.beginShowing()
        let task = Task {
            defer { hosts.notices.endShowing() }
            let following = Task { await addresses.follow() }
            defer { following.cancel() }
            // The file may be readable again since the last look.
            await readPairings()
            let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            var changed = changes.makeAsyncIterator()
            var last = first
            while !Task.isCancelled {
                let current = withObservationTracking { snapshot() } onChange: { change.yield() }
                if current != last { update.yield(current) }
                last = current
                await changed.next()
            }
        }
        update.onTermination = { _ in task.cancel() }
        return updates
    }

    private func readPairings() async {
        await host.readPairings()
        await hosts.readHosts()
    }

    private func snapshot() -> RemoteMacsSettingsSnapshot {
        let connected = host.connected
        var snapshot = RemoteMacsSettingsSnapshot(
            isAllowed: host.allowsConnections,
            managedMessage: host.isBannedByPolicy ? managedMessage : nil,
            hostName: addresses.current.hostName,
            tailscaleAddress: addresses.current.tailscaleAddress,
            tailscaleName: addresses.current.tailscaleName,
            port: Int(host.port),
            keepsAwake: host.keepsAwake,
            pairingsAreUnreadable: host.pairingsAreUnreadable || hosts.pairingsAreUnreadable,
            laptops: host.laptops.map {
                .init(id: $0.id.hex, name: $0.name, pairedAt: $0.pairedAt, isConnected: connected.contains($0.id))
            },
            hosts: hosts.entries.map {
                .init(
                    id: $0.id.hex, name: $0.host.profile.name, pairedAt: $0.host.pairedAt,
                    isConnected: $0.phase == .connected, isRemoving: $0.isRemoving
                )
            },
            laptopNotices: notices { if case .laptop = $0 { true } else { false } },
            hostNotices: notices { if case .host = $0 { true } else { false } }
        )
        guard snapshot.isAllowed, snapshot.managedMessage == nil else { return snapshot }
        if host.keyError != nil { snapshot.keyMessage = keyMessage }
        switch host.state {
        case .portInUse(let port) where port == host.port:
            snapshot.listenerMessage = snapshot.portInUseMessage
        case .failed:
            snapshot.listenerMessage = String(
                localized: "remoteMac.settings.listenerFailed",
                defaultValue: "dmux couldn't start accepting connections, so no Mac can connect. It tries again every few seconds."
            )
        case .stopped, .listening, .portInUse:
            // Stopped while the setting is on means that it is still starting.
            break
        }
        return snapshot
    }

    private func notices(_ fits: (RemoteMacNotice.Subject) -> Bool) -> [RemoteMacsSettingsSnapshot.Notice] {
        hosts.notices.unread.filter { fits($0.subject) }.map { .init(id: $0.id, text: $0.text) }
    }

    private var managedMessage: String {
        String(
            localized: "remoteMac.settings.managed",
            defaultValue: "Your organization doesn't allow connections to this Mac."
        )
    }

    private var keyMessage: String {
        String(
            localized: "remoteMac.settings.key",
            defaultValue: "dmux can't use this Mac's pairing key, so no Mac can connect. Unlock the login keychain, then turn this setting off and on."
        )
    }

    // MARK: Pairing

    private func startPairing() async -> RemoteMacsPairingOffer {
        await readPairings()
        if let reason = reasonAgainstPairing { return .unavailable(reason) }
        // A code's time must not run while nobody can use it.
        await waitForListener()
        if let reason = reasonAgainstPairing { return .unavailable(reason) }
        guard !host.isStarting else {
            return .unavailable(String(
                localized: "remoteMac.settings.starting",
                defaultValue: "dmux is still getting ready for connections. Try again in a moment."
            ))
        }
        // Read first, so the time shown never outlasts the code.
        let start = Date()
        do {
            let code = try await host.startPairing()
            let lifetime = TimeInterval(PairingOffers.defaultLifetime.components.seconds)
            return .code(RemoteMacsPairingCode(code.display), expires: start.addingTimeInterval(lifetime))
        } catch {
            // The host knows the reason by now, except for a policy that nobody announced.
            return .unavailable(reasonAgainstPairing ?? managedMessage)
        }
    }

    /// Waits until the listener has started or failed, but not longer than ``listenerLimit``.
    private func waitForListener() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [clock, listenerLimit] in try? await clock.sleep(for: listenerLimit) }
            group.addTask { await waitWhileStarting() }
            await group.next()
            group.cancelAll()
        }
    }

    private func waitWhileStarting() async {
        let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var changed = changes.makeAsyncIterator()
        while !Task.isCancelled, withObservationTracking({ host.isStarting }, onChange: { change.yield() }) {
            await changed.next()
        }
    }

    /// Why a code would be useless now, or nil.
    private var reasonAgainstPairing: String? {
        let snapshot = snapshot()
        if let message = snapshot.managedMessage { return message }
        guard snapshot.isAllowed else {
            return String(
                localized: "remoteMac.settings.off",
                defaultValue: "Turn on \"Allow connections from my other Macs\" first."
            )
        }
        return snapshot.pairingsMessage ?? snapshot.keyMessage ?? snapshot.listenerMessage
    }

    private func pairedNames() -> AsyncStream<String> {
        let paired = host.paired()
        let (names, name) = AsyncStream<String>.makeStream()
        let task = Task {
            for await laptop in paired { name.yield(laptop.name) }
        }
        name.onTermination = { _ in task.cancel() }
        return names
    }

    private func removeLaptop(_ hex: String) async {
        guard let laptop = host.laptops.first(where: { $0.id.hex == hex }) else { return }
        do {
            try await host.remove(laptop.id)
        } catch {
            hosts.notices.add(RemoteMacNotice(about: .laptop(laptop.id), text: RemoteMacsSettingsSnapshot.Laptop(
                id: hex, name: laptop.name, pairedAt: laptop.pairedAt
            ).removalNotSavedMessage))
        }
    }
}
