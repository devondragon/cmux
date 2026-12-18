import Testing
@testable import CmuxSettings

/// dmux is a fork build that runs beside the official cmux app. Its bundle id
/// does not follow cmux's channel naming, so without explicit handling it falls
/// through to the stable channel and shares the official app's control socket.
@Suite struct DmuxIdentitySocketTests {
    @Test func dmuxBundleIsItsOwnIsolatedChannel() {
        #expect(SocketPathMarkerFiles.variant(
            bundleIdentifier: "com.devondragon.dmux",
            environment: [:]
        ) == .staging(slug: "dmux"))
    }

    @Test func dmuxSocketPathDoesNotUseTheStableSocket() {
        #expect(SocketPathMarkerFiles.defaultSocketPath(
            bundleIdentifier: "com.devondragon.dmux",
            environment: [:],
            isDebugBuild: false,
            stableSocketPath: "/stable/cmux.sock"
        ) == "/tmp/cmux-staging-dmux.sock")
    }

    @Test func dmuxIsTreatedAsANonReleaseBuild() {
        #expect(SocketControlSettings.isStagingBundleIdentifier("com.devondragon.dmux"))
    }

    @Test func officialReleaseIsUnchanged() {
        #expect(SocketPathMarkerFiles.variant(
            bundleIdentifier: "com.cmuxterm.app",
            environment: [:]
        ) == .stable)
        #expect(!SocketControlSettings.isStagingBundleIdentifier("com.cmuxterm.app"))
    }
}
