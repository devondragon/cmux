import CmuxFoundation
import Foundation
import Security
import Testing
@testable import CmuxComputerUse

/// cmux and dmux each launch only the helper of their own team.
struct ComputerUseHelperSignerTests {
    @Test func dmuxRequiresTheForksHelper() {
        let signer = ComputerUseHelperSigner.forApp(DmuxIdentity.bundleIdentifier)
        #expect(signer.bundleIdentifier == DmuxIdentity.computerUseHelperBundleIdentifier)
        #expect(signer.teamIdentifier == DmuxIdentity.teamIdentifier)
        #expect(!signer.requirementText.contains(ComputerUseHelperTrust.teamIdentifier))
        #expect(!signer.requirementText.contains(ComputerUseHelperTrust.bundleIdentifier))
    }

    @Test(arguments: ["com.cmuxterm.app", "com.cmuxterm.app.nightly", "com.cmuxterm.app.debug.tag", nil])
    func everyOtherAppRequiresUpstreamsHelper(bundleIdentifier: String?) {
        let signer = ComputerUseHelperSigner.forApp(bundleIdentifier)
        #expect(signer == .cmux)
        #expect(signer.requirementText == ComputerUseHelperTrust.requirementText)
    }

    @Test func aRequirementNamesOneTeamAndCompiles() {
        for signer in [ComputerUseHelperSigner.cmux, .dmux] {
            #expect(!signer.requirementText.contains(" or "))
            #expect(signer.requirementText.components(separatedBy: "subject.OU").count == 2)
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(signer.requirementText as CFString, [], &requirement) == errSecSuccess)
        }
    }

    @Test func dmuxDoesNotLookForTheHelperOfAnInstalledCmux() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(ComputerUseHelperSigner.dmux.installedCandidates(home: home).isEmpty)
        #expect(
            ComputerUseHelperSigner.cmux.installedCandidates(home: home)
                == ComputerUseHelperTrust.releaseCandidates(home: home)
        )
    }

    /// The helper protects its host from Computer Use by bundle identifier, and
    /// knows only cmux's own.
    @MainActor
    @Test func theHelperIsToldThatDmuxIsItsHost() throws {
        #expect(try Self.launchEnvironment(app: DmuxIdentity.bundleIdentifier)["CMUX_CUA_HOST_BUNDLE_ID"]
            == DmuxIdentity.bundleIdentifier)
        #expect(try Self.launchEnvironment(app: "com.cmuxterm.app")["CMUX_CUA_HOST_BUNDLE_ID"] == nil)
    }

    private static func launchEnvironment(app: String) throws -> [String: String] {
        let root = FileManager.default.temporaryDirectory
        return try #require(ComputerUseHelperLaunchConfiguration(
            paths: ComputerUseRuntimePaths(
                homeDirectoryURL: root, socketRootDirectoryURL: root, environment: [:],
                bundleIdentifier: "com.cmuxterm.tests.helper-signer",
                authenticationToken: "test-token", hostAuthenticationToken: "test-host-token"
            ),
            appBundleIdentifier: app
        )).environment
    }
}
