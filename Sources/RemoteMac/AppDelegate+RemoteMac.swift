import CmuxCloud
import CmuxRemoteMac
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

    /// Starts the host's side, which listens only while its setting is on.
    ///
    /// Not under automated tests, where the settings and the keychain are the user's.
    func startRemoteMacController() {
        guard !SessionRestorePolicy.isRunningUnderAutomatedTests() else { return }
        Task { await remoteMacController.start() }
    }

    func makeRemoteMacController() -> RemoteMacController {
        #if DEBUG
        let rules = RemoteMacAddressRules(allowsLoopback: true)
        #else
        let rules = RemoteMacAddressRules(allowsLoopback: false)
        #endif
        return RemoteMacController(
            defaults: .standard,
            pairingsFile: Self.remoteMacPairingsFile(),
            keychain: LoginKeychain(
                service: "\(Self.safeBundleIdentifier(Bundle.main.bundleIdentifier)).remote-mac-key", account: "v1"
            ),
            rules: rules,
            clock: ContinuousClock(),
            registry: .shared,
            notificationCenter: .default,
            isBanned: { MobileRemoteControlPolicy.isDisabled },
            profile: {
                // The first look at the device ID can read files, so it stays off the main actor.
                await MobileHostIdentity.prewarm()
                return RemoteMacProfile(
                    name: MobileHostIdentity.instanceDisplayName() ?? "Mac",
                    deviceID: MobileHostIdentity.deviceID(),
                    instanceTag: MobileHostIdentity.instanceTag()
                )
            },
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
