import Foundation
import Testing
@testable import CmuxFoundation

/// dmux has no Ghostty config of its own on first launch. It should read the
/// official cmux config, as cmux's own nightly and staging builds do, so the
/// user's theme and font carry over until dmux saves its own.
@Suite struct DmuxGhosttyConfigFallbackTests {
    @Test func dmuxFallsBackToTheReleaseConfig() throws {
        let appSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent("dmux-ghostty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: appSupport) }
        let releaseDirectory = appSupport.appendingPathComponent("com.cmuxterm.app", isDirectory: true)
        try FileManager.default.createDirectory(at: releaseDirectory, withIntermediateDirectories: true)
        let releaseConfig = releaseDirectory.appendingPathComponent("config.ghostty", isDirectory: false)
        try Data("font-size = 13\n".utf8).write(to: releaseConfig)

        let urls = CmuxGhosttyConfigPathResolver().loadConfigURLs(
            currentBundleIdentifier: "com.devondragon.dmux",
            appSupportDirectory: appSupport
        )

        #expect(urls.map(\.standardizedFileURL) == [releaseConfig.standardizedFileURL])
    }
}
