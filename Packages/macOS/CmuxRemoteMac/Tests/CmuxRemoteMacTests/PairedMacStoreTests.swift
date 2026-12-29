import CryptoKit
import Foundation
import Testing
@testable import CmuxRemoteMac

/// A class, so that `deinit` can restore permissions and delete the folder.
@Suite final class PairedMacStoreTests {
    private let root: URL
    private let folder: URL
    private let file: URL
    private let laptop = PairedLaptop(id: PairedMacStoreTests.newID(), name: "Laptop", pairedAt: Date())
    private let host = PairedHost(
        id: PairedMacStoreTests.newID(),
        profile: RemoteMacProfile(name: "Host", instanceTag: "tag"),
        address: RemoteMacAddress(host: "192.0.2.1", port: 47611),
        pairedAt: Date()
    )

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PairedMacStoreTests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("dmux")
        file = folder.appendingPathComponent("pairings.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    deinit {
        try? setMode(0o700, of: folder)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Saving

    @Test func survivesARelaunch() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try await store.add(host)

        let relaunched = PairedMacStore(fileURL: file)
        #expect(try await relaunched.pairings() == PairedMacs(laptops: [laptop], hosts: [host]))
        #expect(try await relaunched.laptop(laptop.id) == laptop)
        #expect(try await relaunched.laptop(host.id) == nil)

        try await relaunched.removeLaptop(laptop.id)
        try await relaunched.removeHost(host.id)
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs())
    }

    @Test func fileIsPrivate() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        #expect(try mode(of: file) == 0o600)
        #expect(try mode(of: folder) == 0o700)

        // Replacing the file keeps it private and leaves no temporary file.
        try await store.add(host)
        #expect(try mode(of: file) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["pairings.json"])
    }

    @Test func noFileMeansNoPairings() async throws {
        let store = PairedMacStore(fileURL: file)
        #expect(try await store.pairings() == PairedMacs())
        #expect(try await store.laptop(laptop.id) == nil)
        try await store.removeLaptop(laptop.id)
        try await store.setAddress(host.address, forHost: host.id)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func pairingAgainReplacesTheEntry() async throws {
        let store = PairedMacStore(fileURL: file)
        let renamed = PairedLaptop(id: laptop.id, name: "Renamed", pairedAt: Date())
        let moved = PairedHost(
            id: host.id,
            profile: RemoteMacProfile(name: "Renamed", instanceTag: "tag"),
            address: host.address,
            pairedAt: Date()
        )
        try await store.add(laptop)
        try await store.add(renamed)
        try await store.add(host)
        try await store.add(moved)
        #expect(try await store.pairings() == PairedMacs(laptops: [renamed], hosts: [moved]))
    }

    @Test func addressChangesAreSaved() async throws {
        let store = PairedMacStore(fileURL: file)
        let address = RemoteMacAddress(host: "192.0.2.2", port: 47612)
        try await store.add(host)
        try await store.setAddress(address, forHost: Self.newID())
        #expect(try await store.pairings().hosts == [host])

        try await store.setAddress(address, forHost: host.id)
        var moved = host
        moved.address = address
        #expect(try await PairedMacStore(fileURL: file).pairings().hosts == [moved])
    }

    // MARK: Files that can't be trusted

    @Test(arguments: ["not JSON", "", #"{"version":2,"laptops":[],"hosts":[]}"#, #"{"laptops":[],"hosts":[]}"#])
    func damagedFileAcceptsNobody(contents: String) async throws {
        try write(Data(contents.utf8))
        try await expectUnreadable(PairedMacStore(fileURL: file))
        #expect(try Data(contentsOf: file) == Data(contents.utf8))
    }

    @Test func fileDamagedWhileRunningAcceptsNobody() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        #expect(try await store.laptop(laptop.id) == laptop)
        try write(Data("not JSON".utf8))
        try await expectUnreadable(store)
    }

    @Test(arguments: [0o620, 0o602, 0o000])
    func fileWithTheWrongModeIsRefused(mode: Int) async throws {
        try await PairedMacStore(fileURL: file).add(laptop)
        let saved = try Data(contentsOf: file)
        try setMode(mode, of: file)
        try await expectUnreadable(PairedMacStore(fileURL: file))
        try setMode(0o600, of: file)
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func fileThatOthersCanReadIsMadePrivate() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try setMode(0o644, of: file)
        #expect(try await store.laptop(laptop.id) == laptop)
        #expect(try mode(of: file) == 0o600)
    }

    @Test func fileWhoseModeCannotChangeIsStillRead() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try setMode(0o644, of: file)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        // A locked file can't be deleted either, so unlock it whatever happens.
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        #expect(try await store.laptop(laptop.id) == laptop)
        #expect(try mode(of: file) == 0o644)
    }

    @Test func symbolicLinkIsRefused() async throws {
        let target = root.appendingPathComponent("elsewhere.json")
        try await PairedMacStore(fileURL: target).add(laptop)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        try await expectUnreadable(PairedMacStore(fileURL: file))

        // A link to nothing is not a missing file.
        try FileManager.default.removeItem(at: target)
        try await expectUnreadable(PairedMacStore(fileURL: file))
    }

    @Test func pipeIsRefusedWithoutWaiting() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(mkfifo(file.path, 0o600) == 0)
        try await expectUnreadable(PairedMacStore(fileURL: file))
    }

    // MARK: Failed saves

    @Test func failedSaveStillRemoves() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try await store.add(host)
        let stream = await store.changes()
        try setMode(0o500, of: folder)

        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
        // Read before any other call, because a later read would also tell the subscriber.
        #expect(try await next(2, from: stream) == [
            PairedMacs(laptops: [laptop], hosts: [host]), PairedMacs(hosts: [host]),
        ])
        #expect(try await store.laptop(laptop.id) == nil)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeHost(self.host.id) }
        #expect(try await store.pairings() == PairedMacs())
        #expect(try await PairedMacStore(fileURL: file).laptop(laptop.id) == laptop)

        // The next save that works also saves the removals.
        try setMode(0o700, of: folder)
        let other = PairedLaptop(id: Self.newID(), name: "Other", pairedAt: Date())
        try await store.add(other)
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs(laptops: [other]))
    }

    @Test func removalCanBeTriedAgain() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try setMode(0o500, of: folder)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
        try setMode(0o700, of: folder)
        try await store.removeLaptop(laptop.id)
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs())

        // A removed Mac can pair again.
        try await store.add(laptop)
        #expect(try await store.laptop(laptop.id) == laptop)
    }

    @Test func removalFromAnUnreadableFileHoldsWhenItCanBeReadAgain() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try setMode(0o000, of: file)
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.removeLaptop(self.laptop.id) }
        try setMode(0o600, of: file)
        #expect(try await store.laptop(laptop.id) == nil)
    }

    @Test func failedSaveDoesNotAdd() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try setMode(0o500, of: folder)
        let store = PairedMacStore(fileURL: file)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(self.laptop) }
        #expect(try await store.laptop(laptop.id) == nil)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(self.host) }
        #expect(try await store.pairings() == PairedMacs())
    }

    @Test func failedReplacementKeepsTheOlderEntry() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try await store.add(host)
        try setMode(0o500, of: folder)

        let renamed = PairedLaptop(id: laptop.id, name: "Renamed", pairedAt: Date())
        let moved = PairedHost(
            id: host.id,
            profile: RemoteMacProfile(name: "Renamed", instanceTag: "tag"),
            address: host.address,
            pairedAt: Date()
        )
        let address = RemoteMacAddress(host: "192.0.2.2", port: 47612)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(renamed) }
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(moved) }
        await #expect(throws: PairedMacStoreError.notSaved) {
            try await store.setAddress(address, forHost: self.host.id)
        }
        #expect(try await store.pairings() == PairedMacs(laptops: [laptop], hosts: [host]))
        #expect(try await next(1, from: store.changes()) == [PairedMacs(laptops: [laptop], hosts: [host])])
    }

    @Test func failedPairingAfterAnUnsavedRemovalStaysRefused() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        try await store.add(host)
        try setMode(0o500, of: folder)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeHost(self.host.id) }

        let again = PairedLaptop(id: laptop.id, name: "Again", pairedAt: Date())
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(again) }
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(self.host) }
        #expect(try await store.laptop(laptop.id) == nil)
        #expect(try await store.pairings() == PairedMacs())
    }

    /// Without read access, the folder accepts new files but can't be synced.
    @Test func folderThatCannotBeSyncedMeansNotSaved() async throws {
        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        let saved = try Data(contentsOf: file)
        try setMode(0o300, of: folder)

        let other = PairedLaptop(id: Self.newID(), name: "Other", pairedAt: Date())
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(other) }
        #expect(try await store.laptop(other.id) == nil)
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
        #expect(try await store.laptop(laptop.id) == nil)

        try setMode(0o700, of: folder)
        #expect(try Data(contentsOf: file) == saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["pairings.json"])
    }

    /// Here the new file is already in place when the sync fails.
    @Test func failedFolderSyncMeansNotSaved() async throws {
        let failure = root.appendingPathComponent("sync-fails")
        let store = PairedMacStore(fileURL: file) { _ in !FileManager.default.fileExists(atPath: failure.path) }
        try await store.add(laptop)
        try Data().write(to: failure)

        let other = PairedLaptop(id: Self.newID(), name: "Other", pairedAt: Date())
        let renamed = PairedLaptop(id: laptop.id, name: "Renamed", pairedAt: Date())
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(other) }
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(renamed) }
        #expect(try await store.pairings() == PairedMacs(laptops: [laptop]))
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs(laptops: [laptop]))

        // Trying again must not report success until the removal will last.
        for _ in 0..<2 {
            await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
            #expect(try await store.laptop(laptop.id) == nil)
        }
        try FileManager.default.removeItem(at: failure)
        try await store.removeLaptop(laptop.id)
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs())
    }

    /// Here the sync fails and so does putting the earlier pairings back, so the
    /// file keeps a change that was reported as not saved.
    @Test(arguments: UndoneChange.allCases)
    func changeThatCannotBeUndoneIsNotUsed(change: UndoneChange) async throws {
        let (store, failure) = try await storeThatCannotUndo()
        let original = PairedMacs(laptops: [laptop], hosts: [host])
        let other = PairedLaptop(id: Self.newID(), name: "Other", pairedAt: Date())
        await #expect(throws: PairedMacStoreError.notSaved) {
            switch change {
            case .newLaptop: try await store.add(other)
            case .replacedLaptop: try await store.add(PairedLaptop(id: self.laptop.id, name: "New", pairedAt: Date()))
            case .address: try await store.setAddress(RemoteMacAddress(host: "192.0.2.2", port: 1), forHost: self.host.id)
            }
        }
        try setMode(0o700, of: folder)
        #expect(try await PairedMacStore(fileURL: file).pairings() != original, "The file must hold the change")

        #expect(try await store.laptop(other.id) == nil)
        #expect(try await store.pairings() == original)
        #expect(try await next(1, from: store.changes()) == [original])

        // The next save starts from the earlier pairings, and the file is then used again.
        try FileManager.default.removeItem(at: failure)
        let last = PairedLaptop(id: Self.newID(), name: "Last", pairedAt: Date())
        let expected = PairedMacs(laptops: [laptop, last], hosts: [host])
        try await store.add(last)
        #expect(try await store.pairings() == expected)
        let relaunched = PairedMacStore(fileURL: file)
        #expect(try await relaunched.pairings() == expected)
        try await relaunched.removeLaptop(last.id)
        #expect(try await store.pairings() == original)
    }

    @Test func removalHoldsAfterAChangeThatCannotBeUndone() async throws {
        let (store, failure) = try await storeThatCannotUndo()
        let other = PairedLaptop(id: Self.newID(), name: "Other", pairedAt: Date())
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.add(other) }

        // The folder is read-only now, so this save fails too.
        await #expect(throws: PairedMacStoreError.notSaved) { try await store.removeLaptop(self.laptop.id) }
        #expect(try await store.pairings() == PairedMacs(hosts: [host]))

        try setMode(0o700, of: folder)
        try FileManager.default.removeItem(at: failure)
        try await store.removeLaptop(laptop.id)
        #expect(try await store.pairings() == PairedMacs(hosts: [host]))
        #expect(try await PairedMacStore(fileURL: file).pairings() == PairedMacs(hosts: [host]))
    }

    @Test(arguments: [false, true])
    func leftoverFromACrashIsReplaced(isLink: Bool) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let leftover = folder.appendingPathComponent(".pairings.json.new")
        let target = root.appendingPathComponent("elsewhere")
        try Data("untouched".utf8).write(to: target)
        if isLink {
            try FileManager.default.createSymbolicLink(at: leftover, withDestinationURL: target)
        } else {
            try Data("half a file".utf8).write(to: leftover)
        }

        let store = PairedMacStore(fileURL: file)
        try await store.add(laptop)
        #expect(try await store.pairings() == PairedMacs(laptops: [laptop]))
        #expect(try mode(of: file) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["pairings.json"])
        #expect(try Data(contentsOf: target) == Data("untouched".utf8))
    }

    // MARK: Watching

    @Test func everySubscriberGetsTheCurrentPairingsThenEachChange() async throws {
        let store = PairedMacStore(fileURL: file)
        let early = await store.changes()
        try await store.add(laptop)
        let late = await store.changes()
        try await store.add(host)
        try await store.add(host)
        try await store.removeLaptop(laptop.id)

        let both = PairedMacs(laptops: [laptop], hosts: [host])
        let last = PairedMacs(hosts: [host])
        #expect(try await next(4, from: early) == [PairedMacs(), PairedMacs(laptops: [laptop]), both, last])
        #expect(try await next(3, from: late) == [PairedMacs(laptops: [laptop]), both, last])
    }

    @Test func unreadableFileYieldsNothingUntilItCanBeRead() async throws {
        try await PairedMacStore(fileURL: file).add(laptop)
        try setMode(0o000, of: file)
        let store = PairedMacStore(fileURL: file)
        let stream = await store.changes()
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.pairings() }

        try setMode(0o600, of: file)
        _ = try await store.pairings()
        #expect(try await next(1, from: stream) == [PairedMacs(laptops: [laptop])])
    }

    @Test func finishedSubscriberIsReleased() async throws {
        let store = PairedMacStore(fileURL: file)
        let kept = await store.changes()
        let finished = Task { for await _ in await store.changes() {} }
        try await waitForSubscribers(2, in: store)
        finished.cancel()
        try await waitForSubscribers(1, in: store)

        try await store.add(laptop)
        #expect(try await next(2, from: kept) == [PairedMacs(), PairedMacs(laptops: [laptop])])
    }

    @Test func streamEndsWithTheStore() async throws {
        var store: PairedMacStore? = PairedMacStore(fileURL: file)
        let stream = try #require(await store?.changes())
        store = nil
        #expect(try await next(2, from: stream) == [PairedMacs()])
    }

    // MARK: Names

    @Test(arguments: [
        ("Office Mac", "Office Mac"),
        ("A\u{0}B\u{1B}C\u{7F}D\u{85}E", "ABCDE"),
        ("A\nB\r\nC\u{2028}D\u{2029}E", "ABCDE"),
        ("A\u{202E}B\u{2066}C\u{2069}D\u{200F}E\u{61C}F", "ABCDEF"),
        ("  Office Mac ", "Office Mac"),
        ("", "Mac"),
        ("\n\u{202E}", "Mac"),
        (" \u{200B} ", "Mac"),
        ("O\u{200B}ff\u{2060}i\u{FEFF}c\u{AD}e\u{E0041} M\u{3164}a\u{34F}c\u{FE0F}", "Office Mac"),
        ("\u{200C}\u{200D}", "Mac"),
        ("\u{645}\u{6CC}\u{200C}\u{62E}", "\u{645}\u{6CC}\u{200C}\u{62E}"),
        ("\u{1F469}\u{200D}\u{1F4BB}", "\u{1F469}\u{200D}\u{1F4BB}"),
        (String(repeating: "x", count: 65), String(repeating: "x", count: 64)),
        ("e" + String(repeating: "\u{301}", count: 500), "e" + String(repeating: "\u{301}", count: 63)),
    ])
    func namesAreCleaned(name: String, expected: String) throws {
        let profile = RemoteMacProfile(name: name, instanceTag: "tag")
        #expect(profile.name == expected)
        #expect(PairedLaptop(id: laptop.id, name: name, pairedAt: Date()).name == expected)

        // Names from the other Mac and from the file arrive through the decoder.
        let profileJSON = try JSONEncoder().encode(["name": name, "instanceTag": "tag"])
        #expect(try JSONDecoder().decode(RemoteMacProfile.self, from: profileJSON) == profile)
        let nameJSON = try #require(String(data: JSONEncoder().encode(name), encoding: .utf8))
        let laptopJSON = Data(#"{"id":"\#(laptop.id.hex)","name":\#(nameJSON),"pairedAt":0}"#.utf8)
        #expect(try JSONDecoder().decode(PairedLaptop.self, from: laptopJSON).name == expected)
    }

    @Test(arguments: [
        ("dmx11", "dmx11"),
        (" dmx\u{0}1\n1\u{202E}\u{200B} ", "dmx11"),
        (String(repeating: "x", count: 65), String(repeating: "x", count: 64)),
        ("", ""),
        ("\n\u{202E}\u{200D} ", ""),
    ])
    func instanceTagsAreCleaned(tag: String, expected: String) throws {
        #expect(RemoteMacProfile(name: "Host", instanceTag: tag).instanceTag == expected)

        // A tag from the other Mac or the file always names an app.
        let json = try JSONEncoder().encode(["name": "Host", "instanceTag": tag])
        if expected.isEmpty {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(RemoteMacProfile.self, from: json) }
        } else {
            #expect(try JSONDecoder().decode(RemoteMacProfile.self, from: json).instanceTag == expected)
        }
    }

    // MARK: Helpers

    enum UndoneChange: CaseIterable {
        case newLaptop, replacedLaptop, address
    }

    /// A store with one laptop and one host. While the returned file exists, a folder
    /// sync fails and makes the folder read-only, so the write after it fails as well.
    private func storeThatCannotUndo() async throws -> (store: PairedMacStore, failure: URL) {
        let failure = root.appendingPathComponent("sync-fails")
        let store = PairedMacStore(fileURL: file) { [folder] _ in
            guard FileManager.default.fileExists(atPath: failure.path) else { return true }
            chmod(folder.path, 0o500)
            return false
        }
        try await store.add(laptop)
        try await store.add(host)
        try Data().write(to: failure)
        return (store, failure)
    }

    private static func newID() -> RemoteMacID {
        RemoteMacID(publicKey: P256.Signing.PrivateKey().publicKey)
    }

    /// Checks that every call refuses, whether it reads or writes.
    private func expectUnreadable(_ store: PairedMacStore) async throws {
        let (laptop, host) = (laptop, host)
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.pairings() }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.laptop(laptop.id) }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.add(laptop) }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.add(host) }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.setAddress(host.address, forHost: host.id) }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.removeLaptop(laptop.id) }
        await #expect(throws: PairedMacStoreError.unreadable) { try await store.removeHost(host.id) }
    }

    /// The next `count` values, or fewer when the stream ends first.
    private func next(_ count: Int, from stream: AsyncStream<PairedMacs>) async throws -> [PairedMacs] {
        try await Deadline().run {
            var values: [PairedMacs] = []
            for await value in stream {
                values.append(value)
                if values.count == count { break }
            }
            return values
        }
    }

    private func waitForSubscribers(_ count: Int, in store: PairedMacStore) async throws {
        try await Deadline().run {
            while await store.subscriberCount != count {
                try Task.checkCancellation()
                await Task.yield()
            }
        }
    }

    private func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file)
        try setMode(0o600, of: file)
    }

    private func mode(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func setMode(_ mode: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
}
