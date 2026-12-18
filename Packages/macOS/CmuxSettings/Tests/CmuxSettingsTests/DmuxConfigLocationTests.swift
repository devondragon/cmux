import Foundation
import Testing
@testable import CmuxSettings

/// dmux keeps its own settings file so the official cmux app (including a 2.x
/// install that may rewrite cmux.json) never shares or changes dmux settings.
@Suite struct DmuxConfigLocationTests {
    private let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

    @Test func dmuxUsesItsOwnConfigDirectory() {
        let location = CmuxConfigLocation(home: home, bundleIdentifier: "com.devondragon.dmux")
        #expect(location.userConfigFile.path == "/Users/example/.config/dmux/cmux.json")
        #expect(location.legacyFallbackFile.path == "/Users/example/.config/dmux/settings.json")
    }

    @Test(arguments: ["com.cmuxterm.app", "com.cmuxterm.app.nightly", "com.cmuxterm.app.debug.tag"])
    func cmuxBuildsKeepTheSharedConfigDirectory(bundleIdentifier: String) {
        let location = CmuxConfigLocation(home: home, bundleIdentifier: bundleIdentifier)
        #expect(location.userConfigFile.path == "/Users/example/.config/cmux/cmux.json")
    }
}
