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
    private let syncFolder: @Sendable (Int32) -> Bool
    /// Removed Macs that the file may still list, because the removal wasn't saved.
    private var unsavedLaptopRemovals: Set<RemoteMacID> = []
    private var unsavedHostRemovals: Set<RemoteMacID> = []
    /// Whether the last save failed. The file may then hold a change that won't last,
    /// so the next change is written even when the file already matches it.
    private var lastSaveFailed = false
    /// Used instead of the file's pairings while the file holds a change that was
    /// reported as not saved and couldn't be undone.
    private var pairingsBeforeFailedUndo: PairedMacs?
    private var subscribers: [UUID: Subscriber] = [:]

    /// Makes a store. It doesn't touch the file until it is used.
    ///
    /// - Parameter fileURL: Where the pairings are. The first save creates the file,
    ///   and its folder when that is missing, for this user only.
    public init(fileURL: URL) {
        self.init(fileURL: fileURL, syncFolder: Self.sync)
    }

    /// Makes a store with its own way to sync the folder, so a test can make that fail.
    init(fileURL: URL, syncFolder: @escaping @Sendable (Int32) -> Bool) {
        self.fileURL = fileURL
        self.syncFolder = syncFolder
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
    /// - Throws: ``PairedMacStoreError``. This store then doesn't add the Mac. In rare
    ///   cases the disk fails so that the file keeps the Mac anyway. Only this running
    ///   store knows that, so the Mac could connect after the app restarts, unless a
    ///   later save works first.
    public func add(_ laptop: PairedLaptop) throws {
        try change { pairings in
            pairings.laptops.removeAll { $0.id == laptop.id }
            pairings.laptops.append(laptop)
        }
    }

    /// Ends a Mac's access to this one.
    ///
    /// Close that Mac's connections whether or not this throws. When it throws
    /// ``PairedMacStoreError/unreadable``, ``changes()`` yields nothing, so nothing
    /// else reports the removal.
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
        // The buffer is unbounded on purpose. Keeping only the newest value could hide
        // a removal that is followed by a new pairing.
        let (stream, continuation) = AsyncStream.makeStream(of: PairedMacs.self, bufferingPolicy: .unbounded)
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
        let previous = withoutRemoved(saved)
        // A removal takes effect here, even when the save below fails.
        publish(previous)
        var pairings = previous
        edit(&pairings)
        if pairings != saved || lastSaveFailed {
            lastSaveFailed = true
            do { try save(pairings, orRestore: previous) } catch { throw PairedMacStoreError.notSaved }
            lastSaveFailed = false
            pairingsBeforeFailedUndo = nil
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
        if info.st_mode & (S_IRWXG | S_IRWXO) != 0 {
            // A restored file can be readable by others. Refusing it would lock the user
            // out, so it is made private, and it still counts when that fails.
            _ = fchmod(descriptor, 0o600)
        }
        return pairingsBeforeFailedUndo ?? PairedMacs(laptops: contents.laptops, hosts: contents.hosts)
    }

    /// Saves the pairings so that they survive a power failure.
    ///
    /// - Parameters:
    ///   - pairings: What to save.
    ///   - previous: What to put back when the new file is in place but may not last.
    ///     Without this, a Mac whose pairing failed to save could still connect.
    private func save(_ pairings: PairedMacs, orRestore previous: PairedMacs) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager().createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        // Opened first, so a folder that can't be synced fails before anything changes.
        let folderDescriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folderDescriptor >= 0 else { throw PairedMacStoreError.notSaved }
        defer { close(folderDescriptor) }
        try replaceFile(with: pairings)
        // The new name is in the folder, so it lasts only when the folder is synced too.
        guard syncFolder(folderDescriptor) else {
            do { try replaceFile(with: previous) } catch { pairingsBeforeFailedUndo = previous }
            throw PairedMacStoreError.notSaved
        }
    }

    /// Writes a new file that only this user can read and moves it into place,
    /// so a failure leaves the old file whole.
    private func replaceFile(with pairings: PairedMacs) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Contents(
            version: Contents.currentVersion, laptops: pairings.laptops, hosts: pairings.hosts
        ))
        // One fixed name, so a file left by a crash is removed by the next save.
        let temporary = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.lastPathComponent).new")
        unlink(temporary.path)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw PairedMacStoreError.notSaved }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard Self.sync(descriptor) else { throw PairedMacStoreError.notSaved }
            try handle.close()
            guard rename(temporary.path, fileURL.path) == 0 else { throw PairedMacStoreError.notSaved }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    /// Waits until the data is on the disk itself. `fsync` alone can leave it in the
    /// drive's cache, so it is used only where the volume has no full sync.
    @Sendable private static func sync(_ descriptor: Int32) -> Bool {
        fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
    }
}
