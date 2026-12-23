import Foundation
import Testing
@testable import CmuxWorkspaces

private struct StubSnapshot: Codable, Sendable, Equatable {
    var title: String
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

        let listings = await store.list()

        #expect(listings.map(\.id) == [newest.id, middle.id, oldest.id])
        #expect(listings.map(\.name) == ["Tribe", "Other", "Tribe"])
        #expect(listings.map(\.workspaceCount) == [3, 3, 3])
        #expect(listings.map(\.savedAt) == [newest.savedAt, middle.savedAt, oldest.savedAt])
        #expect(listings.allSatisfy { $0.isReadable })
    }

    @Test func missingFolderListsNothing() async {
        let listings = await store.list()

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

        let listings = await store.list()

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

        let listings = await store.list()

        #expect(listings.filter(\.isReadable).map(\.id) == [original.id])
        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(copyID)) {
            try await store.load(id: copyID)
        }
    }

    @Test func newerFormatIsNotOpenedOrReplaced() async throws {
        let id = UUID()
        let bytes = try writeRaw("{\"formatVersion\": 2, \"snapshot\": [1, 2]}", id: id)

        let listings = await store.list()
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

    @Test func savingOverADamagedFileThrowsAndKeepsIt() async throws {
        let id = UUID()
        let bytes = try writeRaw("not json", id: id)

        await #expect(throws: SavedWorkspaceGroupStoreError.unreadable(id)) {
            try await store.save(group(id: id))
        }
        #expect(try Data(contentsOf: fileURL(id)) == bytes)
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

        #expect(await store.list() == [])
        let unknown = UUID()
        await #expect(throws: SavedWorkspaceGroupStoreError.notFound(unknown)) {
            try await store.delete(id: unknown)
        }
        await #expect(throws: SavedWorkspaceGroupStoreError.notFound(unknown)) {
            try await store.load(id: unknown)
        }
    }
}
