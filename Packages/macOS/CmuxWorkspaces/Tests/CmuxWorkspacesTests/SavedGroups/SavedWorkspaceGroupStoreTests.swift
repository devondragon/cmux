import Foundation
import Testing
@testable import CmuxWorkspaces

private struct StubSnapshot: SavedWorkspaceGroupContents, Equatable {
    var title: String
    /// The group that these contents belong to, if it is not the one they were saved for.
    var otherGroupID: UUID?
    /// One workspace for each name, with one tab in the first, two in the second and so on.
    var workspaceNames: [String?] = []
    var followedGroup: FollowedGroup?

    func describesGroup(_ id: UUID) -> Bool { otherGroupID == nil || otherGroupID == id }

    var workspaceSummaries: [SavedWorkspaceSummary] {
        workspaceNames.enumerated().map { SavedWorkspaceSummary(name: $1, tabCount: $0 + 1) }
    }
}

/// A split tree coded the way the app's layout snapshot is: a type tag, then
/// the pane or the split in the same keyed container.
private indirect enum NestedSnapshot: SavedWorkspaceGroupContents, Equatable {
    struct Split: Codable, Sendable, Equatable {
        var dividerPosition: Double
        var first: NestedSnapshot
        var second: NestedSnapshot
    }

    case pane(String)
    case split(Split)

    private enum CodingKeys: String, CodingKey {
        case type
        case pane
        case split
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if try container.decode(String.self, forKey: .type) == "pane" {
            self = .pane(try container.decode(String.self, forKey: .pane))
        } else {
            self = .split(try container.decode(Split.self, forKey: .split))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let name):
            try container.encode("pane", forKey: .type)
            try container.encode(name, forKey: .pane)
        case .split(let split):
            try container.encode("split", forKey: .type)
            try container.encode(split, forKey: .split)
        }
    }

    func describesGroup(_ id: UUID) -> Bool { true }

    var workspaceSummaries: [SavedWorkspaceSummary] { [] }

    /// Every split nests the next one in its second child.
    static func linear(depth: Int) -> Self {
        (0..<depth).reduce(.pane("leaf")) { node, index in
            .split(Split(dividerPosition: 0.5, first: .pane("p\(index)"), second: node))
        }
    }
}

@Suite("Saved workspace group store")
struct SavedWorkspaceGroupStoreTests {
    private let root: URL
    private let directory: URL
    private let store: SavedWorkspaceGroupStore<StubSnapshot>

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-saved-group-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root.appendingPathComponent("saved-groups", isDirectory: true)
        store = SavedWorkspaceGroupStore(directory: directory)
    }

    private func group(
        id: UUID = UUID(),
        name: String = "Tribe",
        savedAt: Date = Date(timeIntervalSinceReferenceDate: 800_000_000.25),
        closedItsWindow: Bool = false
    ) -> SavedWorkspaceGroup<StubSnapshot> {
        SavedWorkspaceGroup(
            id: id,
            name: name,
            workspaceCount: 3,
            savedAt: savedAt,
            closedItsWindow: closedItsWindow,
            snapshot: StubSnapshot(title: "layout of \(name)")
        )
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func writeRaw(_ text: String, id: UUID) throws -> Data {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data(text.utf8)
        try data.write(to: fileURL(id))
        return data
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test func saveThenLoadReturnsTheSameGroup() async throws {
        let saved = group(closedItsWindow: true)
        try await store.save(saved)

        let loaded = try await store.load(id: saved.id)

        #expect(loaded.formatVersion == 1)
        #expect(loaded.id == saved.id)
        #expect(loaded.name == saved.name)
        #expect(loaded.workspaceCount == saved.workspaceCount)
        #expect(loaded.savedAt == saved.savedAt)
        #expect(loaded.closedItsWindow)
        #expect(loaded.snapshot == saved.snapshot)
    }

    @Test func savingTheSameGroupAgainReplacesIt() async throws {
        var saved = group()
        try await store.save(saved)
        saved.name = "Renamed"
        try await store.save(saved)

        #expect(try await store.load(id: saved.id).name == "Renamed")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path)
            == ["\(saved.id.uuidString).json"])
    }

    @Test func listIsNewestFirstAndKeepsDuplicateNames() async throws {
        let oldest = group(name: "Tribe", savedAt: Date(timeIntervalSinceReferenceDate: 100))
        let middle = group(name: "Other", savedAt: Date(timeIntervalSinceReferenceDate: 200))
        let newest = group(name: "Tribe", savedAt: Date(timeIntervalSinceReferenceDate: 300))
        for item in [middle, newest, oldest] {
            try await store.save(item)
        }

        let listings = try await store.list()

        #expect(listings.map(\.id) == [newest.id, middle.id, oldest.id])
        #expect(listings.map(\.name) == ["Tribe", "Other", "Tribe"])
        #expect(listings.map(\.workspaceCount) == [3, 3, 3])
        #expect(listings.map(\.savedAt) == [newest.savedAt, middle.savedAt, oldest.savedAt])
        #expect(listings.allSatisfy { $0.isReadable })
    }

    @Test func listDescribesTheWorkspacesOfReadableGroups() async throws {
        var first = group(savedAt: Date(timeIntervalSinceReferenceDate: 300))
        first.snapshot.workspaceNames = ["Web", nil, "API"]
        var second = group(savedAt: Date(timeIntervalSinceReferenceDate: 200))
        second.snapshot.workspaceNames = ["Docs"]
        try await store.save(first)
        try await store.save(second)
        let damagedID = UUID()
        _ = try writeRaw("not json", id: damagedID)

        let listings = try await store.list()

        #expect(listings.first { $0.id == first.id }?.workspaces == [
            SavedWorkspaceSummary(name: "Web", tabCount: 1),
            SavedWorkspaceSummary(name: nil, tabCount: 2),
            SavedWorkspaceSummary(name: "API", tabCount: 3),
        ])
        #expect(listings.first { $0.id == second.id }?.workspaces == [
            SavedWorkspaceSummary(name: "Docs", tabCount: 1),
        ])
        #expect(listings.first { $0.id == damagedID }?.workspaces == [])
    }

    @Test func listingSaysWhatACopyFollows() async throws {
        let record = FollowedGroup(hostID: "ab", groupID: "g1", name: "Website", opened: ["w1"], dismissed: ["w2"])
        var following = group(name: "Following")
        following.snapshot.followedGroup = record
        try await store.save(following)
        let ordinary = group(name: "Ordinary")
        try await store.save(ordinary)
        let damaged = UUID()
        _ = try writeRaw("{", id: damaged)

        let rows = try await store.list()

        #expect(rows.first { $0.id == following.id }?.followedGroup == record)
        for id in [ordinary.id, damaged] {
            let row = try #require(rows.first { $0.id == id })
            #expect(row.followedGroup == nil)
        }
    }

    @Test func contentsFollowNothingByDefault() {
        #expect(NestedSnapshot.pane("a").followedGroup == nil)
    }

    @Test func missingFolderListsNothing() async throws {
        let listings = try await store.list()

        #expect(listings == [])
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func damagedFileIsListedAsUnreadableAndOthersStillLoad() async throws {
        let good = group(savedAt: Date(timeIntervalSinceReferenceDate: 100))
        try await store.save(good)
        let damagedID = UUID()
        _ = try writeRaw("{\"formatVersion\": 1, \"name\"", id: damagedID)
        let modified = Date(timeIntervalSinceReferenceDate: 500)
        try FileManager.default.setAttributes(
            [.modificationDate: modified],
            ofItemAtPath: fileURL(damagedID).path
        )
        try Data("notes".utf8).write(to: directory.appendingPathComponent("notes.json"))

        let listings = try await store.list()

        #expect(listings.map(\.id) == [damagedID, good.id])
        let damaged = try #require(listings.first)
        #expect(!damaged.isReadable)
        #expect(damaged.name == nil)
        #expect(damaged.workspaceCount == nil)
        #expect(damaged.savedAt == modified)
        #expect(try await store.load(id: good.id).snapshot == good.snapshot)
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(damagedID)) {
            try await store.load(id: damagedID)
        }
    }

    @Test func fileHoldingAnotherGroupsIDIsUnreadable() async throws {
        let original = group()
        try await store.save(original)
        let copyID = UUID()
        try FileManager.default.copyItem(at: fileURL(original.id), to: fileURL(copyID))

        let listings = try await store.list()

        #expect(listings.filter(\.isReadable).map(\.id) == [original.id])
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(copyID)) {
            try await store.load(id: copyID)
        }
    }

    @Test func fileWithAnotherGroupsContentsIsUnreadableAndNotReplaced() async throws {
        var other = group()
        other.snapshot.otherGroupID = UUID()
        try await store.save(other)
        let bytes = try Data(contentsOf: fileURL(other.id))

        #expect(try await store.list().map(\.isReadable) == [false])
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(other.id)) {
            try await store.load(id: other.id)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(other.id)) {
            try await store.save(group(id: other.id))
        }
        #expect(try Data(contentsOf: fileURL(other.id)) == bytes)
    }

    @Test func deleteLeavesAVersionSavedAfterTheListing() async throws {
        let saved = group(name: "Old")
        try await store.save(saved)
        let old = try #require(try await store.list().first?.revision)
        try await store.save(group(id: saved.id, name: "New"))

        await #expect(throws: SavedWorkspaceGroupStoreError.changed(saved.id)) {
            try await store.delete(id: saved.id, revision: old)
        }
        #expect(try await store.load(id: saved.id).name == "New")

        let new = try #require(try await store.list().first?.revision)
        try await store.delete(id: saved.id, revision: new)
        #expect(try await store.list().isEmpty)
        await #expect(throws: SavedWorkspaceGroupStoreError.notFound(saved.id)) {
            try await store.delete(id: saved.id, revision: new)
        }
    }

    @Test func containsReadableAndDamagedFiles() async throws {
        let saved = group()
        #expect(await !store.contains(id: saved.id))
        try await store.save(saved)
        let damagedID = UUID()
        _ = try writeRaw("not json", id: damagedID)

        #expect(await store.contains(id: saved.id))
        #expect(await store.contains(id: damagedID))
    }

    @Test func savedIdsReadNoContents() async throws {
        #expect(store.savedIds().isEmpty)
        let saved = group()
        try await store.save(saved)
        let damagedID = UUID()
        _ = try writeRaw("not json", id: damagedID)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("notes.json"))
        try Data("{}".utf8).write(to: directory.appendingPathComponent("\(UUID().uuidString).txt"))
        _ = try plant(".\(UUID().uuidString).tmp", age: 0)
        // A file that cannot be opened still counts.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL(saved.id).path)

        #expect(store.savedIds() == [saved.id, damagedID])
    }

    @Test func savedIdsModifiedAfterADateReadNoContents() async throws {
        let date = Date(timeIntervalSince1970: 1_000_000)
        #expect(store.savedIds(modifiedAfter: date).isEmpty)
        let older = group()
        try await store.save(older)
        let newerID = UUID()
        _ = try writeRaw("not json", id: newerID)
        for (id, modified) in [(older.id, date), (newerID, date.addingTimeInterval(1))] {
            try FileManager.default.setAttributes(
                [.modificationDate: modified, .posixPermissions: 0o000], ofItemAtPath: fileURL(id).path
            )
        }

        #expect(store.savedIds(modifiedAfter: date) == [newerID])
        #expect(store.savedIds(modifiedAfter: date.addingTimeInterval(-1)) == [older.id, newerID])
        #expect(store.savedIds(modifiedAfter: date.addingTimeInterval(1)).isEmpty)
    }

    @Test func savedIdsAreEmptyWhenTheFolderCannotBeListed() throws {
        try Data("file".utf8).write(to: directory)

        #expect(store.savedIds().isEmpty)
        #expect(store.savedIds(modifiedAfter: .distantPast).isEmpty)
    }

    @Test func newerFormatIsNotOpenedOrReplaced() async throws {
        let id = UUID()
        let bytes = try writeRaw("{\"formatVersion\": 2, \"snapshot\": [1, 2]}", id: id)

        let listings = try await store.list()
        #expect(listings.map(\.id) == [id])
        #expect(listings.map(\.isReadable) == [false])
        await #expect(throws: SavedWorkspaceGroupStoreError.newerFormat(id)) {
            try await store.load(id: id)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.newerFormat(id)) {
            try await store.save(group(id: id))
        }
        #expect(try Data(contentsOf: fileURL(id)) == bytes)
    }

    @Test func fileThatCannotBeOpenedIsNotReplaced() async throws {
        let saved = group()
        try await store.save(saved)
        let file = fileURL(saved.id)
        let bytes = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

        #expect(try await store.list().map(\.isReadable) == [false])
        await #expect(throws: SavedWorkspaceGroupStoreError.readFailed(saved.id)) {
            try await store.load(id: saved.id)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.readFailed(saved.id)) {
            try await store.save(saved)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.readFailed(saved.id)) {
            _ = try await store.update(id: saved.id) { _ in saved }
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try await store.load(id: saved.id).snapshot == saved.snapshot)
    }

    @Test func savingOverADamagedFileThrowsAndKeepsIt() async throws {
        let id = UUID()
        let bytes = try writeRaw("not json", id: id)

        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(id)) {
            try await store.save(group(id: id))
        }
        #expect(try Data(contentsOf: fileURL(id)) == bytes)
    }

    @Test func updateWritesWhatTheChangeReturns() async throws {
        let saved = group(name: "Old")
        try await store.save(saved)
        let before = await store.revision(of: saved.id)

        let result = try await store.update(id: saved.id) { current in
            var changed = try #require(current)
            changed.name = "New"
            return changed
        }

        #expect(result.written?.name == "New")
        #expect(try await store.load(id: saved.id).name == "New")
        #expect(result.revision != before)
        let current = await store.revision(of: saved.id)
        #expect(result.revision == current)
    }

    @Test func updateWithoutAChangeLeavesTheFile() async throws {
        struct Refused: Error {}
        let saved = group()
        let missing = UUID()
        try await store.save(saved)
        let before = await store.revision(of: saved.id)

        let unchanged = try await store.update(id: saved.id) { _ in nil }
        await #expect(throws: Refused.self) {
            _ = try await store.update(id: saved.id) { _ in throw Refused() }
        }
        let absent = try await store.update(id: missing) { current in
            #expect(current == nil)
            return nil
        }

        #expect(unchanged.written == nil)
        #expect(unchanged.revision == before)
        let after = await store.revision(of: saved.id)
        #expect(after == before)
        #expect(absent.revision == nil)
        #expect(store.savedIds() == [saved.id])
    }

    @Test func updateCanSaveAGroupForTheFirstTime() async throws {
        let new = group()

        let result = try await store.update(id: new.id) { _ in new }

        #expect(result.revision != nil)
        #expect(try await store.load(id: new.id).name == new.name)
    }

    @Test func updateKeepsAFileItCannotRead() async throws {
        let replacement = group()
        let contents = try writeRaw("{damaged", id: replacement.id)

        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(replacement.id)) {
            _ = try await store.update(id: replacement.id) { _ in replacement }
        }

        #expect(try Data(contentsOf: fileURL(replacement.id)) == contents)
    }

    @Test func unwritableFolderThrowsWriteFailed() async throws {
        try Data("file".utf8).write(to: directory)

        do {
            try await store.save(group())
            Issue.record("save succeeded although the folder is a regular file")
        } catch SavedWorkspaceGroupStoreError.writeFailed(let reason) {
            #expect(!reason.isEmpty)
        }
    }

    @Test func filesArePrivate() async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        let saved = group()
        try await store.save(saved)

        #expect(try mode(fileURL(saved.id)) == 0o600)
        #expect(try mode(directory) == 0o700)
    }

    @Test func deleteRemovesReadableAndDamagedFiles() async throws {
        let saved = group()
        try await store.save(saved)
        let damagedID = UUID()
        _ = try writeRaw("not json", id: damagedID)

        try await store.delete(id: saved.id)
        try await store.delete(id: damagedID)

        #expect(try await store.list() == [])
        let unknown = UUID()
        await #expect(throws: SavedWorkspaceGroupStoreError.notFound(unknown)) {
            try await store.delete(id: unknown)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.notFound(unknown)) {
            try await store.load(id: unknown)
        }
    }

    @Test func listThrowsWhenTheFolderPathIsARegularFile() async throws {
        try Data("file".utf8).write(to: directory)

        await expectListFailure()
    }

    @Test func listThrowsWhenTheFolderCannotBeRead() async throws {
        try await store.save(group())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }

        await expectListFailure()
    }

    private func expectListFailure() async {
        do {
            _ = try await store.list()
            Issue.record("list succeeded although the folder cannot be listed")
        } catch SavedWorkspaceGroupStoreError.listFailed(let reason) {
            #expect(!reason.isEmpty)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test(arguments: [0, -1])
    func formatBelowOneIsUnreadableAndKept(version: Int) async throws {
        let id = UUID()
        let saved = group(id: id)
        try await store.save(saved)
        let current = try String(contentsOf: fileURL(id), encoding: .utf8)
        let changed = current.replacingOccurrences(of: "\"formatVersion\":1", with: "\"formatVersion\":\(version)")
        #expect(changed != current)
        let bytes = try writeRaw(changed, id: id)

        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(id)) {
            try await store.load(id: id)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(id)) {
            try await store.save(saved)
        }
        #expect(try Data(contentsOf: fileURL(id)) == bytes)
    }

    @Test func newFolderIsPrivate() async throws {
        try await store.save(group())

        #expect(try mode(directory) == 0o700)
    }

    /// Writes a file into the store folder whose modification date is `age` seconds ago.
    private func plant(_ name: String, age: TimeInterval) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data("scrollback".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -age)],
            ofItemAtPath: url.path
        )
        return url
    }

    @Test(arguments: [true, false])
    func saveAndDeleteRemoveOnlyOldTemporaryFiles(usingDelete: Bool) async throws {
        let existing = group()
        try await store.save(existing)
        let stale = try plant(".\(UUID().uuidString).tmp", age: 3600)
        let fresh = try plant(".\(UUID().uuidString).tmp", age: 0)
        let unrelated = [
            try plant(".notes.tmp", age: 3600),
            try plant("\(UUID().uuidString).tmp", age: 3600),
            try plant(".\(UUID().uuidString).bak", age: 3600),
        ]

        if usingDelete {
            try await store.delete(id: existing.id)
        } else {
            try await store.save(group())
        }

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        for url in [fresh] + unrelated {
            #expect(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) was removed")
        }
    }

    @Test func temporaryFileThatCannotBeRemovedDoesNotFailTheSave() async throws {
        let stale = try plant(".\(UUID().uuidString).tmp", age: 3600)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stale.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: stale.path)
        }
        let saved = group()

        try await store.save(saved)

        #expect(try await store.load(id: saved.id).name == saved.name)
        #expect(FileManager.default.fileExists(atPath: stale.path))
    }

    @Test func deeplyNestedSnapshotRoundTripsOffTheMainThread() async throws {
        let store = SavedWorkspaceGroupStore<NestedSnapshot>(directory: directory)
        // Foundation's JSON coders cap nesting near 512 levels, and each case
        // adds two. This depth is inside the cap but overflows the 512 KB
        // stack of the thread the actor runs on.
        let snapshot = NestedSnapshot.linear(depth: 200)
        let saved = SavedWorkspaceGroup(
            id: UUID(),
            name: "Deep",
            workspaceCount: 1,
            savedAt: Date(timeIntervalSinceReferenceDate: 100),
            closedItsWindow: false,
            snapshot: snapshot
        )

        try await store.save(saved)

        #expect(try await store.load(id: saved.id).snapshot == snapshot)
        #expect(try await store.list().map(\.isReadable) == [true])
    }

}
