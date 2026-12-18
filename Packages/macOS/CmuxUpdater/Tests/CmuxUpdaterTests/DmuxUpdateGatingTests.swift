import Testing
@testable import CmuxUpdater

/// dmux is built locally from the fork and must never compare itself against
/// upstream cmux's public appcast, or Sparkle would offer to replace it with
/// an official cmux release.
@MainActor
@Suite struct DmuxUpdateGatingTests {
    @Test func dmuxBundleNeverChecksTheUpstreamAppcast() {
        #expect(UpdateController.isDevLikeBundleIdentifier("com.devondragon.dmux"))
    }

    @Test func officialReleaseStillChecksForUpdates() {
        #expect(!UpdateController.isDevLikeBundleIdentifier("com.cmuxterm.app"))
    }
}
