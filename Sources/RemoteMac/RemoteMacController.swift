import CmuxRemoteMac
import Foundation

/// Fork: puts together everything for pairing with another Mac.
///
/// Making one does nothing, and starting it only reads the pairings file while the setting is off.
/// Both sides share that file and this Mac's key.
@MainActor
final class RemoteMacController {
    /// The Macs that may use this one.
    let host: RemoteMacHost
    /// The Macs that this one may use.
    let hosts: RemoteMacHosts
    /// Where other Macs reach this one.
    let addresses = RemoteMacAddressBook()

    /// - Parameters:
    ///   - pairingsFile: Where the pairings are.
    ///   - keychain: Where this Mac's key is. It is asked the first time the host listens or this Mac connects.
    ///   - rules: Which addresses may connect and be dialed.
    ///   - registry: Where connections are registered. The app's events go to its shared one.
    ///   - catalog: Where the workspaces of other Macs are published.
    ///   - notificationCenter: Where changes of managed policy are announced.
    ///   - notices: What the user has to know about removals.
    ///   - isBanned: Whether a policy forbids connections to this Mac.
    ///   - allowsConnecting: Whether policy allows connections to other Macs.
    ///   - profile: What to tell a laptop that pairs. Its name also goes to a host when pairing with one.
    ///   - makeFinder: Makes what searches for hosts to pair with. Without it, none are found.
    ///   - whenWindowsAreRestored: Returns once this Mac's windows are back after a start.
    ///   - handleLayout: Answers the layout requests, and returns nil for every other one.
    init(
        defaults: UserDefaults,
        pairingsFile: URL,
        keychain: any RemoteMacKeychain,
        rules: RemoteMacAddressRules,
        clock: any Clock<Duration>,
        registry: MobileHostConnectionRegistry,
        catalog: SurfaceCatalog,
        notificationCenter: NotificationCenter,
        notices: RemoteMacNotices,
        isBanned: @escaping @Sendable () -> Bool,
        allowsConnecting: @escaping @Sendable () -> Bool,
        profile: @escaping @Sendable () async -> RemoteMacProfile,
        makeFinder: RemoteMacHosts.MakeFinder? = nil,
        whenWindowsAreRestored: @escaping @MainActor () async -> Void,
        handleLayout: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult?
    ) {
        let store = PairedMacStore(fileURL: pairingsFile)
        let offers = PairingOffers(clock: clock)
        let keys = RemoteMacKeyStore(keychain: keychain)
        host = RemoteMacHost(
            preferences: RemoteMacPreferences(defaults: defaults),
            store: store,
            keys: keys,
            offers: offers,
            registry: registry,
            notificationCenter: notificationCenter,
            isBanned: isBanned,
            profile: profile,
            handleLayout: handleLayout,
            avoidAppNap: {
                // In the background, a host that naps took 2 to 5 seconds to answer each keystroke.
                // The Mac itself can still go to sleep.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Accepting connections from paired Macs"
                )
                return { ProcessInfo.processInfo.endActivity(activity) }
            },
            preventSleep: {
                // The display can still sleep, and closing the lid still puts the Mac to sleep.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: .idleSystemSleepDisabled, reason: "Staying awake for paired Macs"
                )
                return { ProcessInfo.processInfo.endActivity(activity) }
            },
            power: { RemoteMacPowerSource().changes() },
            announce: { name, port in
                let announcement = Task.detached(priority: .userInitiated) {
                    let address = RemoteMacAddress(host: RemoteMacLocalAddresses.current().hostName, port: port)
                    guard let service = RemoteMacPairingService(name: name, address: address) else { return }
                    await RemoteMacAnnouncer().announce(service)
                }
                return { announcement.cancel() }
            },
            makeListener: { identity, profile, isAllowed, serve in
                RemoteMacListener(
                    identity: identity, profile: profile, store: store, offers: offers, rules: rules, clock: clock,
                    isAllowed: isAllowed, serve: serve
                )
            }
        )
        hosts = RemoteMacHosts(
            store: store,
            keys: keys,
            catalog: catalog,
            notificationCenter: notificationCenter,
            notices: notices,
            isAllowed: allowsConnecting,
            name: { await profile().name },
            windows: RemoteMacAppWindows(),
            whenWindowsAreRestored: whenWindowsAreRestored,
            clock: clock,
            makeFinder: makeFinder,
            makeDialer: { RemoteMacDialer(identity: $0, rules: rules, isAllowed: allowsConnecting) }
        )
    }

    /// Starts this Mac's connections to its hosts, and then lets other Macs connect here.
    ///
    /// - Parameter whenHostIsReady: Returns once this Mac's windows are restored. Until then a laptop
    ///   would get a list with only some of the workspaces, and close its views of the others.
    func start(whenHostIsReady: @escaping @MainActor () async -> Void) async {
        // The host's side can wait for a keychain prompt, and the list doesn't depend on it.
        await hosts.start()
        await whenHostIsReady()
        await host.start()
    }

    func stop() async {
        hosts.stop()
        await host.stop()
    }
}
