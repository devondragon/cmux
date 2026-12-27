import Darwin
import Foundation

/// The pairings file, which decides who may connect to this Mac.
///
/// Every call reads the file again, so a file that is damaged or deleted while
/// the app runs stops giving access at once. Only a missing file means that there
/// are no pairings. Any other problem throws ``PairedMacStoreError/unreadable``,
/// and callers must then refuse.
///
/// ```swift
/// let store = PairedMacStore(fileURL: folder.appendingPathComponent("pairings.json"))
/// guard let laptop = try await store.laptop(peerID) else { return refuse() }
/// ```
public actor PairedMacStore {
    /// The file's contents. A version this app doesn't know makes the file unreadable.
    private struct Contents: Codable {
        static let currentVersion = 1

        let version: Int
        let laptops: [PairedLaptop]
        let hosts: [PairedHost]
    }

    private struct Subscriber {
        let continuation: AsyncStream<PairedMacs>.Continuation
        var latest: PairedMacs?
    }

    private let fileURL: URL
    /// Removed Macs that the file may still list, because the removal wasn't saved.
    private var unsavedLaptopRemovals: Set<RemoteMacID> = []
    private var unsavedHostRemovals: Set<RemoteMacID> = []
    private var subscribers: [UUID: Subscriber] = [:]

    /// Makes a store. It doesn't touch the file until it is used.
    ///
    /// - Parameter fileURL: Where the pairings are. The first save creates the file,
    ///   and its folder when that is missing, for this user only.
    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    deinit {
        for subscriber in subscribers.values { subscriber.continuation.finish() }
    }

    /// Reads every pairing.
    ///
    /// - Returns: The pairings, without any Mac that this store removed.
    /// - Throws: ``PairedMacStoreError/unreadable``.
    public func pairings() throws -> PairedMacs {
        let current = withoutRemoved(try load())
        publish(current)
        return current
    }

    /// Looks up a Mac that wants to connect.
    ///
    /// - Parameter id: The identity that the Mac proved.
    /// - Returns: Its pairing, or nil when it may not connect.
    /// - Throws: ``PairedMacStoreError/unreadable``, which also means that it may not connect.
    public func laptop(_ id: RemoteMacID) throws -> PairedLaptop? {
        try pairings().laptops.first { $0.id == id }
    }

    /// Lets a Mac connect to this one. An entry with the same ID is replaced.
    ///
    /// - Parameter laptop: The Mac that paired.
    /// - Throws: ``PairedMacStoreError``. The Mac is then not added.
    public func add(_ laptop: PairedLaptop) throws {
        try change { pairings in
            pairings.laptops.removeAll { $0.id == laptop.id }
            pairings.laptops.append(laptop)
        }
    }

    /// Ends a Mac's access to this one.
    ///
    /// - Parameter id: The Mac to remove. An unknown ID changes nothing.
    /// - Throws: ``PairedMacStoreError``. This store still refuses the Mac, but
    ///   the Mac may be able to connect again after the app restarts.
    public func removeLaptop(_ id: RemoteMacID) throws {
        unsavedLaptopRemovals.insert(id)
        try change { _ in }
    }

    /// Remembers a host to connect to. An entry with the same ID is replaced.
    ///
    /// - Parameter host: The host that this Mac paired with.
    /// - Throws: ``PairedMacStoreError``. The host is then not added.
    public func add(_ host: PairedHost) throws {
        try change { pairings in
            pairings.hosts.removeAll { $0.id == host.id }
            pairings.hosts.append(host)
        }
    }

    /// Forgets a host.
    ///
    /// - Parameter id: The host to remove. An unknown ID changes nothing.
    /// - Throws: ``PairedMacStoreError``. The host may then come back after the app restarts.
    public func removeHost(_ id: RemoteMacID) throws {
        unsavedHostRemovals.insert(id)
        try change { _ in }
    }

    /// Changes where to reach a host.
    ///
    /// - Parameters:
    ///   - address: The new address.
    ///   - id: The host. An unknown ID changes nothing.
    /// - Throws: ``PairedMacStoreError``. The old address then stays.
    public func setAddress(_ address: RemoteMacAddress, forHost id: RemoteMacID) throws {
        try change { pairings in
            for index in pairings.hosts.indices where pairings.hosts[index].id == id {
                pairings.hosts[index].address = address
            }
        }
    }

    /// Watches the pairings.
    ///
    /// The store doesn't watch the file itself. It notices an outside change the
    /// next time it is used. Because an unreadable file yields nothing, a
    /// connection must be checked with ``laptop(_:)`` and not with the latest value here.
    ///
    /// - Returns: The current pairings, then the new ones after every change. While
    ///   the file is unreadable, nothing. The stream ends when the store goes away.
    public func changes() -> AsyncStream<PairedMacs> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: PairedMacs.self)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in await self?.removeSubscriber(id) }
        }
        subscribers[id] = Subscriber(continuation: continuation)
        // Reading publishes the pairings to the new subscriber. An unreadable file yields nothing.
        _ = try? pairings()
        return stream
    }

    /// How many streams from ``changes()`` are still in use.
    var subscriberCount: Int { subscribers.count }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    /// Sends the pairings to each subscriber that doesn't have them yet.
    private func publish(_ pairings: PairedMacs) {
        for (id, subscriber) in subscribers where subscriber.latest != pairings {
            subscribers[id]?.latest = pairings
            subscriber.continuation.yield(pairings)
        }
    }

    private func withoutRemoved(_ pairings: PairedMacs) -> PairedMacs {
        PairedMacs(
            laptops: pairings.laptops.filter { !unsavedLaptopRemovals.contains($0.id) },
            hosts: pairings.hosts.filter { !unsavedHostRemovals.contains($0.id) }
        )
    }

    /// Edits the pairings and saves them, along with any removal that wasn't saved before.
    private func change(_ edit: (inout PairedMacs) -> Void) throws {
        let saved = try load()
        var pairings = withoutRemoved(saved)
        // A removal takes effect here, even when the save below fails.
        publish(pairings)
        edit(&pairings)
        if pairings != saved {
            do { try save(pairings) } catch { throw PairedMacStoreError.notSaved }
        }
        unsavedLaptopRemovals = []
        unsavedHostRemovals = []
        publish(pairings)
    }

    /// Checks and reads through one descriptor, so the file that was checked is
    /// the file that is read, and a symbolic link can't stand in for it.
    private func load() throws -> PairedMacs {
        // O_NONBLOCK keeps a pipe at this path from blocking the open.
        let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return PairedMacs() }
            throw PairedMacStoreError.unreadable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(),
              info.st_mode & (S_IWGRP | S_IWOTH) == 0,
              let data = try? handle.readToEnd(),
              let contents = try? JSONDecoder().decode(Contents.self, from: data),
              contents.version == Contents.currentVersion else {
            throw PairedMacStoreError.unreadable
        }
        return PairedMacs(laptops: contents.laptops, hosts: contents.hosts)
    }

    /// Writes a new file that only this user can read and moves it into place,
    /// so a failure leaves the old file whole.
    private func save(_ pairings: PairedMacs) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Contents(
            version: Contents.currentVersion, laptops: pairings.laptops, hosts: pairings.hosts
        ))
        let folder = fileURL.deletingLastPathComponent()
        try FileManager().createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw PairedMacStoreError.notSaved }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            // Without this, a power failure could bring back a Mac that was removed.
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, fileURL.path) == 0 else { throw PairedMacStoreError.notSaved }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
