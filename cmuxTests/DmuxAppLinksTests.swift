import CmuxFoundation
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite("Links in dmux")
struct DmuxAppLinksTests {
    @Test func helpLeadsToTheForksPages() {
        #expect(CmuxHelpResource.changelog.dmuxURL == DmuxLinks.releases)
        #expect(CmuxHelpResource.githubIssues.dmuxURL == DmuxLinks.issues)
        #expect(CmuxHelpResource.gettingStarted.dmuxURL == nil)
    }

    @Test func licensesNameTheForksSource() throws {
        let content = AboutLicenseContent(bundle: try Self.bundle(identifier: DmuxIdentity.bundleIdentifier))
        #expect(content.repositoryURL == DmuxLinks.repository)
        #expect(content.correspondingSourceURL().absoluteString == "https://github.com/devondragon/cmux/tree/abcdef123")
    }

    @Test func licensesOfOtherAppsNameUpstreamsSource() throws {
        let content = AboutLicenseContent(bundle: try Self.bundle(identifier: "com.cmuxterm.app"))
        #expect(content.correspondingSourceURL().absoluteString == "https://github.com/manaflow-ai/cmux/tree/v1.2.3")
    }

    private static func bundle(identifier: String) throws -> Bundle {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("dmux-links-\(UUID().uuidString).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = [
            "CFBundleIdentifier": identifier, "CFBundleShortVersionString": "1.2.3", "CMUXCommit": "abcdef123",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return try #require(Bundle(url: app))
    }
}
