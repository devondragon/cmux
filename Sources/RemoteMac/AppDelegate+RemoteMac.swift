import CmuxCloud
import CmuxRemoteMac
import CmuxSettings
import CmuxSettingsUI
import Foundation

/// Fork: pairing with another Mac.
extension AppDelegate {
    /// The list of paired Macs, one file per bundle id.
    ///
    /// Under automated tests it is in a new temporary folder, so tests never touch the user's list.
    nonisolated static func remoteMacPairingsFile(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        appSupportDirectory: URL = .applicationSupportDirectory,
        isRunningUnderAutomatedTests: Bool = SessionRestorePolicy.isRunningUnderAutomatedTests()
    ) -> URL {
        let folder = isRunningUnderAutomatedTests
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-remote-macs-\(UUID().uuidString)", isDirectory: true)
            : appSupportDirectory
                .appendingPathComponent("cmux", isDirectory: true)
                .appendingPathComponent("remote-macs-\(safeBundleIdentifier(bundleIdentifier))", isDirectory: true)
        return folder.appendingPathComponent("pairings.json", isDirectory: false)
    }

    /// Starts both sides. The host's side listens only while its setting is on, and this Mac connects
    /// only to the hosts whose panes session restore brings back.
    ///
    /// Not under automated tests, where the settings and the keychain are the user's.
    func startRemoteMacController() {
        guard !SessionRestorePolicy.isRunningUnderAutomatedTests() else { return }
        Task { await remoteMacController.start(whenHostIsReady: { [startupRestoreGate] in await startupRestoreGate.wait() }) }
    }

    /// Lets paired Macs connect once the windows of the last session are back, or won't come.
    ///
    /// Call it wherever that can become true. It does nothing while windows are still being restored:
    /// the app makes all but the first one later, and each of them comes through here too.
    func openStartupRestoreGateIfRestored() {
        if didCompleteInitialSessionRestore { startupRestoreGate.open() }
    }

    /// Shows the window that connects to a paired host. The menu, the command palette and the
    /// settings page all come here.
    func showConnectToRemoteMac() {
        remoteMacConnectWindow.show()
    }

    /// What the Remote Macs settings page shows and does.
    func remoteMacsSettingsActions() -> RemoteMacsSettingsActions {
        RemoteMacSettingsSource(
            host: remoteMacController.host,
            hosts: remoteMacController.hosts,
            addresses: remoteMacController.addresses,
            showConnectWindow: { [weak self] in self?.showConnectToRemoteMac() }
        ).actions
    }

    /// Whether a host may be on this Mac itself. Only for debug builds, to try both sides on one Mac.
    ///
    /// The tests run in a debug build, so they check only that value. Check the release value by hand
    /// after any change here: in a release build, Connect to Remote dmux Host must not reach `localhost`.
    nonisolated static let allowsRemoteMacOnLoopback: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    func makeRemoteMacController() -> RemoteMacController {
        let policy = RemoteMacPolicy()
        let makeFinder: RemoteMacHosts.MakeFinder = { identify in
            RemoteMacFinder(
                tailscaleStatus: { try? await SystemTailscaleStatusProvider().statusJSON() }, identify: identify
            )
        }
        return RemoteMacController(
            defaults: .standard,
            pairingsFile: Self.remoteMacPairingsFile(),
            keychain: LoginKeychain(
                service: "\(Self.safeBundleIdentifier(Bundle.main.bundleIdentifier)).remote-mac-key", account: "v1"
            ),
            rules: RemoteMacAddressRules(allowsLoopback: Self.allowsRemoteMacOnLoopback),
            clock: ContinuousClock(),
            registry: .shared,
            catalog: .shared,
            notificationCenter: .default,
            notices: RemoteMacNotices(alerts: RemoteMacAlerts()),
            isBanned: { !policy.allowsAccepting },
            allowsConnecting: { policy.allowsConnecting },
            profile: {
                // The first look at this Mac's identity can read files, so it stays off the main actor.
                await MobileHostIdentity.prewarm()
                return RemoteMacProfile(
                    name: MobileHostIdentity.instanceDisplayName() ?? "Mac",
                    instanceTag: MobileHostIdentity.instanceTag()
                )
            },
            // Tests must not search the real network.
            makeFinder: SessionRestorePolicy.isRunningUnderAutomatedTests() ? nil : makeFinder,
            whenWindowsAreRestored: { [startupRestoreGate] in await startupRestoreGate.wait() },
            handleLayout: { await MobileHostIrxRuntime.shared.deviceWorkspaceLayouts.handle($0) }
        )
    }

    /// The same rule as ``savedWorkspaceGroupsDirectory(bundleIdentifier:appSupportDirectory:isRunningUnderAutomatedTests:)``.
    private nonisolated static func safeBundleIdentifier(_ bundleIdentifier: String?) -> String {
        let trimmed = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (trimmed.isEmpty ? "com.cmuxterm.app" : trimmed).replacingOccurrences(
            of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression
        )
    }
}
