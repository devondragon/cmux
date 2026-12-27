import CmuxRemoteMac
import Foundation

/// Fork: puts together everything for pairing with another Mac.
///
/// Making one does nothing, and starting it only reads the pairings file while the setting is off.
@MainActor
final class RemoteMacController {
    let host: RemoteMacHost

    /// - Parameters:
    ///   - pairingsFile: Where the pairings are.
    ///   - keychain: Where this Mac's key is. It is asked the first time the host listens.
    ///   - rules: Which addresses may connect.
    ///   - registry: Where connections are registered. The app's events go to its shared one.
    ///   - notificationCenter: Where changes of managed policy are announced.
    ///   - isBanned: Whether a policy forbids connections to this Mac.
    ///   - profile: What to tell a laptop that pairs.
    ///   - handleLayout: Answers the layout requests, and returns nil for every other one.
    init(
        defaults: UserDefaults,
        pairingsFile: URL,
        keychain: any RemoteMacKeychain,
        rules: RemoteMacAddressRules,
        clock: any Clock<Duration>,
        registry: MobileHostConnectionRegistry,
        notificationCenter: NotificationCenter,
        isBanned: @escaping @Sendable () -> Bool,
        profile: @escaping @Sendable () async -> RemoteMacProfile,
        handleLayout: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult?
    ) {
        let store = PairedMacStore(fileURL: pairingsFile)
        let offers = PairingOffers(clock: clock)
        host = RemoteMacHost(
            preferences: RemoteMacPreferences(defaults: defaults),
            store: store,
            keys: RemoteMacKeyStore(keychain: keychain),
            offers: offers,
            registry: registry,
            notificationCenter: notificationCenter,
            isBanned: isBanned,
            profile: profile,
            handleLayout: handleLayout,
            keepAwake: {
                // In the background, a host that naps took 2 to 5 seconds to answer each keystroke.
                // The Mac itself can still go to sleep.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Accepting connections from paired Macs"
                )
                return { ProcessInfo.processInfo.endActivity(activity) }
            },
            makeListener: { identity, profile, isAllowed, serve in
                RemoteMacListener(
                    identity: identity, profile: profile, store: store, offers: offers, rules: rules, clock: clock,
                    isAllowed: isAllowed, serve: serve
                )
            }
        )
    }

    func start() async {
        await host.start()
    }

    func stop() async {
        await host.stop()
    }
}
