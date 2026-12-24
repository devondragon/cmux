import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What the picker says about a saved group: its workspaces and when it was closed.
@Suite struct SavedWorkspaceGroupPickerRowTests {
    // MARK: Workspaces

    /// The fixture's first workspace has one tab and a Dock with another. The
    /// second has a split with three tabs on one side and one on the other.
    @Test func listsWorkspacesWithTheirTabsButNotTheDock() async throws {
        let (listing, row) = try await list { _ in }

        #expect(listing.workspaces == [
            SavedWorkspaceSummary(name: "Docs", tabCount: 1),
            SavedWorkspaceSummary(name: "API", tabCount: 4),
        ])
        #expect(row.workspaces == [
            .init(id: 0, name: "Docs", tabCount: 1),
            .init(id: 1, name: "API", tabCount: 4),
        ])
        #expect(row.workspaceCount == 2)
    }

    @Test(arguments: [
        ("Mine", "zsh", "Mine"),
        ("  Mine \n", "zsh", "Mine"),
        (nil, "zsh", "zsh"),
        ("  ", " zsh ", "zsh"),
        (nil, "make\ntest", "make test"),
        (nil, "", nil),
        ("", " \n ", nil),
        (nil, "\u{1b}[31m", nil),
    ] as [(String?, String, String?)])
    func workspaceNameIsTheSidebarName(custom: String?, process: String, expected: String?) async throws {
        let (listing, row) = try await list { group in
            group.snapshot.tabManager.workspaces[0].customTitle = custom
            group.snapshot.tabManager.workspaces[0].processTitle = process
            group.snapshot.tabManager.workspaces[0].panels[0].title = nil
        }

        #expect(listing.workspaces.map(\.name) == [expected, "API"])
        #expect(row.workspaces?.map(\.name) == [expected ?? "Workspace", "API"])
    }

    /// The app cleans terminal titles, but shows page titles and renamed tabs as they are.
    @Test(arguments: [
        (.browser, nil, "\u{2068}Inbox\u{2069} - Mail", nil, "\u{2068}Inbox\u{2069} - Mail"),
        (.browser, nil, Self.longTitle, nil, Self.longTitle),
        (.terminal, Self.longTitle, "zsh", nil, Self.longTitle),
        (.terminal, nil, Self.longTitle, nil, String(Self.longTitle.prefix(255)) + "…"),
        // The saved workspace title can't be shown, but the tab's can.
        (.browser, nil, "Docs", "\u{2068}Old", "Docs"),
        (.terminal, "Build", "zsh", "\u{1b}[31m", "Build"),
        (.terminal, nil, "zsh", "\u{1b}[31m", "zsh"),
        (.terminal, nil, "\u{1b}[31m", nil, "Workspace"),
    ] as [(PanelType, String?, String, String?, String)])
    func workspaceNameFollowsTheFocusedTab(
        type: PanelType, renamed: String?, title: String, process: String?, expected: String
    ) async throws {
        let (_, row) = try await list { group in
            var workspace = group.snapshot.tabManager.workspaces[1]
            workspace.customTitle = nil
            workspace.processTitle = process ?? renamed ?? title
            workspace.focusedPanelId = workspace.panels[2].id
            workspace.panels[2].type = type
            workspace.panels[2].customTitle = renamed
            workspace.panels[2].title = renamed ?? title
            group.snapshot.tabManager.workspaces[1] = workspace
        }

        #expect(row.workspaces?.last?.name == expected)
    }

    /// Without the string catalog this would say "1 tabs".
    @MainActor
    @Test(arguments: [(1, "1 tab"), (5, "5 tabs")])
    func tabCountHasPluralForms(count: Int, expected: String) {
        let view = SavedWorkspaceGroupPickerWorkspaceView(workspace: .init(id: 0, name: "Docs", tabCount: count))
        #expect(view.tabCountText == expected)
    }

    @Test func countIsTheNumberOfListedWorkspaces() async throws {
        let (_, row) = try await list { $0.workspaceCount = 7 }
        #expect(row.workspaceCount == 2)

        let (_, empty) = try await list {
            $0.snapshot.tabManager.workspaces = []
            $0.workspaceCount = 0
        }
        #expect(empty.isReadable)
        #expect(empty.workspaces == [])
        #expect(empty.workspaceCount == 0)
    }

    @Test func groupThatCannotBeReadHasNoWorkspaces() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not json".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))
        let listing = try #require(try await store(folder).list().first)

        let row = SavedWorkspaceGroupPickerRow(
            listing: listing, isOpen: false, now: Date(), calendar: .current, locale: Locale(identifier: "en_US")
        )

        #expect(!row.isReadable)
        #expect(row.workspaces == nil)
        #expect(row.workspaceCount == nil)
        #expect(row.closedText?.hasPrefix("Closed today at ") == true)
    }

    // MARK: Open

    @MainActor
    @Test func openGroupSaysSoInsteadOfItsDate() {
        func text(closed: String?, isOpen: Bool) -> String? {
            SavedWorkspaceGroupPickerRowView(row: .init(
                id: UUID(), name: "Group", workspaces: [], closedText: closed, isOpen: isOpen
            )).stateText
        }
        #expect(text(closed: "Closed today at 8:45 PM", isOpen: true) == "Open")
        #expect(text(closed: nil, isOpen: true) == "Open")
        #expect(text(closed: "Closed today at 8:45 PM", isOpen: false) == "Closed today at 8:45 PM")
        #expect(text(closed: nil, isOpen: false) == nil)
    }

    // MARK: Closing date

    /// Now is Tuesday, December 22, 2026, 12:00.
    @Test(arguments: [
        ("2026-12-22 12:00", "Closed today at 12:00 PM"),
        ("2026-12-22 00:00", "Closed today at 12:00 AM"),
        ("2026-12-21 23:59", "Closed yesterday at 11:59 PM"),
        ("2026-12-21 00:00", "Closed yesterday at 12:00 AM"),
        ("2026-12-20 23:59", "Closed Sunday at 11:59 PM"),
        ("2026-12-16 00:00", "Closed Wednesday at 12:00 AM"),
        ("2026-12-15 23:59", "Closed December 15 at 11:59 PM"),
        ("2026-12-12 20:45", "Closed December 12 at 8:45 PM"),
        ("2025-12-23 08:05", "Closed December 23 at 8:05 AM"),
        ("2025-12-22 20:45", "Closed Dec 22, 2025 at 8:45 PM"),
        ("2024-02-29 20:45", "Closed Feb 29, 2024 at 8:45 PM"),
        // In the future, after the clock was set back.
        ("2026-12-22 12:01", "Closed December 22 at 12:01 PM"),
        ("2026-12-23 08:00", "Closed December 23 at 8:00 AM"),
        ("2028-01-05 08:00", "Closed Jan 5, 2028 at 8:00 AM"),
    ])
    func closedDate(saved: String, expected: String) throws {
        #expect(try closedText(saved, now: "2026-12-22 12:00") == expected)
    }

    /// Calendar days count, not spans of 24 hours.
    @Test(arguments: [
        ("2026-12-21 23:59", "2026-12-22 00:01", "Closed yesterday at 11:59 PM"),
        ("2026-12-22 00:01", "2026-12-22 23:59", "Closed today at 12:01 AM"),
        ("2026-12-21 00:01", "2026-12-22 23:59", "Closed yesterday at 12:01 AM"),
        ("2026-12-16 00:01", "2026-12-22 23:59", "Closed Wednesday at 12:01 AM"),
        ("2026-12-15 23:59", "2026-12-22 00:01", "Closed December 15 at 11:59 PM"),
    ])
    func closedDateNearMidnight(saved: String, now: String, expected: String) throws {
        #expect(try closedText(saved, now: now) == expected)
    }

    @Test(arguments: [
        // March 8 has 23 hours in New York and November 1 has 25.
        ("America/New_York", "2026-03-07 23:30", "2026-03-08 23:45", "Closed yesterday at 11:30 PM"),
        ("America/New_York", "2026-03-08 00:30", "2026-03-09 00:10", "Closed yesterday at 12:30 AM"),
        ("America/New_York", "2026-03-07 00:30", "2026-03-09 00:10", "Closed Saturday at 12:30 AM"),
        ("America/New_York", "2026-11-01 00:15", "2026-11-01 23:45", "Closed today at 12:15 AM"),
        ("America/New_York", "2026-10-31 23:45", "2026-11-02 00:10", "Closed Saturday at 11:45 PM"),
        // November 4, 2018 started at 1:00 in São Paulo.
        ("America/Sao_Paulo", "2018-11-04 10:00", "2018-11-05 09:00", "Closed yesterday at 10:00 AM"),
        ("America/Sao_Paulo", "2018-11-04 10:00", "2018-11-10 09:00", "Closed Sunday at 10:00 AM"),
        ("America/Sao_Paulo", "2018-11-04 10:00", "2018-11-11 09:00", "Closed November 4 at 10:00 AM"),
    ])
    func closedDateAcrossAClockChange(zone: String, saved: String, now: String, expected: String) throws {
        #expect(try closedText(saved, now: now, zone: zone) == expected)
    }

    @Test func closedDateUsesTheCalendarsTimeZone() throws {
        let saved = try date("2026-12-21 20:45", zone: "GMT")
        let now = try date("2026-12-22 12:00", zone: "GMT")
        #expect(try text(saved, now: now, zone: "GMT") == "Closed yesterday at 8:45 PM")
        #expect(try text(saved, now: now, zone: "Asia/Tokyo") == "Closed today at 5:45 AM")
    }

    @Test(arguments: [
        ("en_US", nil, "Closed today at 8:45 PM"),
        ("en_US", .zeroToTwentyThree, "Closed today at 20:45"),
        ("en_GB", nil, "Closed today at 20:45"),
        ("en_GB", .oneToTwelve, "Closed today at 8:45 pm"),
        ("de_DE", nil, "Closed today at 20:45"),
    ] as [(String, Locale.HourCycle?, String)])
    func closedTimeFollowsTheHourSetting(locale: String, cycle: Locale.HourCycle?, expected: String) throws {
        var components = Locale.Components(identifier: locale)
        if let cycle { components.hourCycle = cycle }
        #expect(try closedText(
            "2026-12-22 20:45", now: "2026-12-22 21:00", locale: Locale(components: components)
        ) == expected)
    }

    @Test func fileWithoutADateHasNoClosedText() throws {
        #expect(try text(.distantPast, now: Date(), zone: "GMT") == nil)
    }

    // MARK: Fixtures

    private static let longTitle = String(repeating: "Page ", count: 60) + "end"

    private func closedText(
        _ saved: String, now: String, zone: String = "GMT", locale: Locale = Locale(identifier: "en_US")
    ) throws -> String? {
        try text(date(saved, zone: zone), now: date(now, zone: zone), zone: zone, locale: locale)
    }

    private func text(
        _ saved: Date, now: Date, zone: String, locale: Locale = Locale(identifier: "en_US")
    ) throws -> String? {
        SavedWorkspaceGroupPickerRow.closedText(saved, now: now, calendar: try calendar(zone), locale: locale)?
            // Some locales put a narrow no-break space before AM and PM.
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    /// Reads a "2026-12-22 20:45" date in a time zone.
    private func date(_ text: String, zone: String) throws -> Date {
        let numbers = text.split { "- :".contains($0) }.compactMap { Int($0) }
        return try #require(try calendar(zone).date(from: DateComponents(
            year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4]
        )))
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-saved-group-row-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func store(_ folder: URL) -> SavedWorkspaceGroupStore<SessionWindowSnapshot> {
        SavedWorkspaceGroupStore(directory: folder)
    }

    /// Lists a changed copy of the version 1 file.
    private func list(
        changing change: (inout SavedSidebarGroup) -> Void
    ) async throws -> (listing: SavedWorkspaceGroupListing, row: SavedWorkspaceGroupPickerRow) {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SavedWorkspaceGroups", isDirectory: true)
        var group = try await store(fixtures).load(id: id)
        change(&group)
        try await store(folder).save(group)
        let listing = try #require(try await store(folder).list().first)
        return (listing, SavedWorkspaceGroupPickerRow(
            listing: listing, isOpen: false, now: Date(), calendar: .current, locale: Locale(identifier: "en_US")
        ))
    }
}
