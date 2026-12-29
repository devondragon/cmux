import CmuxRemoteMac
import Testing

/// The limits and what is left of a name. `PairedMacStoreTests` has more characters, for Mac names.
@Suite struct RemoteMacNameCleanerTests {
    @Test(arguments: [
        ("docs", "docs"),
        ("a\u{202E}b\nc\u{7}", "abc"),
        (" ~/git/shop \u{200B}", "~/git/shop"),
        ("\u{1F469}\u{200D}\u{1F4BB} notes", "\u{1F469}\u{200D}\u{1F4BB} notes"),
        ("\u{3164}", ""),
        (" \n\u{200D}", ""),
        ("", ""),
    ])
    func keepsWhatCanBeSeen(_ name: String, _ expected: String) {
        let clean = RemoteMacNameCleaner.workspaces.clean(name)
        #expect(clean == expected)
        #expect(RemoteMacNameCleaner.workspaces.clean(clean) == clean)
    }

    @Test func cutsAtItsLimit() {
        let long = String(repeating: "x", count: 300)
        #expect(RemoteMacNameCleaner.workspaces.clean(long) == String(repeating: "x", count: 256))
        #expect(RemoteMacNameCleaner(limit: 3).clean(long) == "xxx")
        // Characters that are removed don't count.
        #expect(RemoteMacNameCleaner(limit: 3).clean("\u{202E}a\u{200B}bcd") == "abc")
        #expect(RemoteMacNameCleaner(limit: 2).clean("e\u{301}\u{301}").unicodeScalars.count == 2)
    }
}
