import Foundation
import Testing
@testable import CmuxUpdater

/// A dmux release takes updates from the fork's own appcast. Every other dmux
/// build is made locally and takes none: Sparkle would offer to replace it with
/// an official cmux release, or with a dmux release that lacks the local work.
@MainActor
@Suite struct DmuxUpdateGatingTests {
    private static let upstreamFeed = "https://github.com/manaflow-ai/cmux/releases/latest/download/appcast.xml"

    @Test func dmuxBundleNeverChecksTheUpstreamAppcast() {
        #expect(UpdateController.isDevLikeBundleIdentifier("com.devondragon.dmux"))
    }

    @Test func officialReleaseStillChecksForUpdates() {
        #expect(!UpdateController.isDevLikeBundleIdentifier("com.cmuxterm.app"))
    }

    @Test func onlyDmuxWithTheForksFeedIsARelease() {
        let release = DmuxUpdates.isRelease(bundleIdentifier: "com.devondragon.dmux", feedURL: DmuxUpdates.feedURL)
        #expect(release)
        #expect(!DmuxUpdates.isRelease(bundleIdentifier: "com.devondragon.dmux", feedURL: Self.upstreamFeed))
        #expect(!DmuxUpdates.isRelease(bundleIdentifier: "com.devondragon.dmux", feedURL: nil))
        #expect(!DmuxUpdates.isRelease(bundleIdentifier: "com.cmuxterm.app", feedURL: DmuxUpdates.feedURL))
        #expect(!DmuxUpdates.isRelease(bundleIdentifier: nil, feedURL: DmuxUpdates.feedURL))
    }

    /// The fork publishes one appcast, not one per architecture as upstream does.
    @Test func theForksFeedIsUsedAsItIs() {
        let resolution = UpdateFeedResolver(hostArchitecture: .arm64).resolve(infoFeedURL: DmuxUpdates.feedURL)
        #expect(resolution.url == DmuxUpdates.feedURL)
        #expect(resolution.channel == .stable)
    }

    @Test func aFirstReleaseTurnsOnTheChecksThatLocalBuildsTurnedOff() throws {
        let defaults = try makeDefaults()
        UpdateSettings().apply(to: defaults)
        defaults.set(false, forKey: UpdateSettings.automaticChecksKey)

        DmuxUpdates.prepare(defaults, isRelease: true)

        #expect(defaults.bool(forKey: UpdateSettings.automaticChecksKey))
        #expect(defaults.double(forKey: UpdateSettings.scheduledCheckIntervalKey) == 86400)
    }

    @Test func aLaterReleaseKeepsChecksThatTheUserTurnedOff() throws {
        let defaults = try makeDefaults()
        DmuxUpdates.prepare(defaults, isRelease: true)
        defaults.set(false, forKey: UpdateSettings.automaticChecksKey)

        DmuxUpdates.prepare(defaults, isRelease: true)

        #expect(!defaults.bool(forKey: UpdateSettings.automaticChecksKey))
    }

    @Test func aReleaseAfterALocalBuildTurnsChecksOnAgain() throws {
        let defaults = try makeDefaults()
        DmuxUpdates.prepare(defaults, isRelease: true)
        DmuxUpdates.prepare(defaults, isRelease: false)
        defaults.set(false, forKey: UpdateSettings.automaticChecksKey)

        DmuxUpdates.prepare(defaults, isRelease: true)

        #expect(defaults.bool(forKey: UpdateSettings.automaticChecksKey))
    }

    @Test func releaseNotesOfDmuxOpenItsOwnRelease() throws {
        let notes = try #require(UpdateState.ReleaseNotes(displayVersionString: "1.2.3", isDmux: true))
        #expect(notes.url.absoluteString == "https://github.com/devondragon/cmux/releases/tag/dmux-v1.2.3")
    }

    @Test func aFailedDmuxUpdateOffersTheForksDownload() throws {
        let error = NSError(
            domain: UpdateStateModel.updateErrorDomain,
            code: UpdateStateModel.installDidNotStartCode
        )
        let url = try #require(UpdateManualDownloadRecovery().url(for: error, feedURLString: DmuxUpdates.feedURL))
        #expect(url.absoluteString == "https://github.com/devondragon/cmux/releases/latest/download/dmux-macos-arm64.dmg")
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "dmux-updates-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
