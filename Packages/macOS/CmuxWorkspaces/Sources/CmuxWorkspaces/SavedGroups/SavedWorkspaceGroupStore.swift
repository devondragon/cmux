public import Foundation

/// Keeps saved workspace groups on disk, one JSON file per group.
///
/// Each group lives in `<directory>/<group id>.json`, so one damaged file does
/// not affect the others. Files can hold terminal scrollback, so they are
/// readable only by the user (folder mode 0700, file mode 0600).
///
/// ```swift
/// let store = SavedWorkspaceGroupStore<SessionWindowSnapshot>(directory: folder)
/// try await store.save(group)
/// let rows = try await store.list()
/// let reopened = try await store.load(id: group.id)
/// ```
public actor SavedWorkspaceGroupStore<Snapshot: SavedWorkspaceGroupContents> {
    /// The one field read before the rest of a file, so a newer format is
    /// recognized even when its other fields no longer decode.
    private struct Header: Decodable {
        let formatVersion: Int
    }

    /// How old a temporary file must be before it counts as left over. Another
    /// process sharing the folder may still be writing a newer one.
    private var staleTemporaryFileAge: TimeInterval { 60 }

    private let directory: URL

    /// Creates a store.
    ///
    /// - Parameter directory: The folder that holds the files. It is created on
    ///   the first ``save(_:)``.
    public init(directory: URL) {
        self.directory = directory
    }

    /// Lists every saved group, newest first.
    ///
    /// Files whose name is not a UUID are ignored.
    ///
    /// - Returns: One row per group file, or an empty array when the folder
    ///   does not exist.
    /// - Throws: ``SavedWorkspaceGroupStoreError/listFailed(_:)`` when the
    ///   folder cannot be listed.
    public func list() throws -> [SavedWorkspaceGroupListing] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw SavedWorkspaceGroupStoreError.listFailed(error.localizedDescription)
        }
        return names
            .compactMap { listing(fileName: $0) }
            .sorted { ($0.savedAt, $0.id.uuidString) > ($1.savedAt, $1.id.uuidString) }
    }

    /// Returns whether the group has a file, whether or not it can be read.
    ///
    /// - Parameter id: The group's id.
    public func contains(id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(id).path)
    }

    /// Returns the ids of every group that has a file, whether or not it can be read.
    ///
    /// This lists the folder and opens no file, so it can be called without
    /// waiting for the store, for example at launch.
    ///
    /// - Returns: The ids from the file names, or an empty set when the folder
    ///   cannot be listed.
    public nonisolated func savedIds() -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.compactMap(groupId(fileName:)))
    }

    /// Returns the ids of the groups whose file was written after a date.
    ///
    /// Like ``savedIds()``, this opens no file and does not wait for the store.
    ///
    /// - Parameter date: Only files that are newer than this count.
    /// - Returns: The ids from the file names, or an empty set when the folder
    ///   cannot be listed. A file whose date cannot be read counts as newer.
    public nonisolated func savedIds(modifiedAfter date: Date) -> Set<UUID> {
        savedIds().filter { id in
            guard let modified = attributes(id)?[.modificationDate] as? Date else { return true }
            return modified > date
        }
    }

    /// Reads one saved group.
    ///
    /// - Parameter id: The group's id.
    /// - Returns: The saved group.
    /// - Throws: ``SavedWorkspaceGroupStoreError/notFound(_:)``,
    ///   ``SavedWorkspaceGroupStoreError/readFailed(_:)``,
    ///   ``SavedWorkspaceGroupStoreError/unreadable(_:)`` or
    ///   ``SavedWorkspaceGroupStoreError/newerFormat(_:)``.
    public func load(id: UUID) throws -> SavedWorkspaceGroup<Snapshot> {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(id))
        } catch CocoaError.fileReadNoSuchFile {
            throw SavedWorkspaceGroupStoreError.notFound(id)
        } catch {
            throw SavedWorkspaceGroupStoreError.readFailed(id)
        }

        let group: SavedWorkspaceGroup<Snapshot>
        do {
            group = try SessionSnapshotCodingStack().run {
                let decoder = JSONDecoder()
                let version = try decoder.decode(Header.self, from: data).formatVersion
                guard version >= 1 else {
                    throw SavedWorkspaceGroupStoreError.unreadable(id)
                }
                guard version <= SavedWorkspaceGroup<Snapshot>.currentFormatVersion else {
                    throw SavedWorkspaceGroupStoreError.newerFormat(id)
                }
                return try decoder.decode(SavedWorkspaceGroup<Snapshot>.self, from: data)
            }
        } catch SavedWorkspaceGroupStoreError.newerFormat {
            throw SavedWorkspaceGroupStoreError.newerFormat(id)
        } catch {
            throw SavedWorkspaceGroupStoreError.unreadable(id)
        }

        // A copied or renamed file would otherwise show up under two ids, and
        // contents of another group would open as that group.
        guard group.id == id, group.snapshot.describesGroup(id) else {
            throw SavedWorkspaceGroupStoreError.unreadable(id)
        }
        return group
    }

    /// Writes a group, replacing an earlier readable save of the same group.
    ///
    /// The write is atomic: the file holds either the old contents or the new.
    /// Temporary files left by an interrupted save are removed first.
    ///
    /// - Parameter group: The group to write.
    /// - Throws: ``SavedWorkspaceGroupStoreError/unreadable(_:)``,
    ///   ``SavedWorkspaceGroupStoreError/readFailed(_:)`` or
    ///   ``SavedWorkspaceGroupStoreError/newerFormat(_:)`` when a file this
    ///   build cannot read is already there, and
    ///   ``SavedWorkspaceGroupStoreError/writeFailed(_:)`` when the write fails.
    public func save(_ group: SavedWorkspaceGroup<Snapshot>) throws {
        try prepareDirectory()
        do {
            _ = try load(id: group.id)
        } catch SavedWorkspaceGroupStoreError.notFound {
            // First save of this group.
        }
        try write(group)
    }

    /// Reads a group and writes what `change` makes of it, as one step.
    ///
    /// No other save or delete of this store happens between the two, so a
    /// change is never based on an older version than the one it replaces.
    ///
    /// ```swift
    /// _ = try await store.update(id: id) { saved in
    ///     guard var saved else { return nil }
    ///     saved.name = "Renamed"
    ///     return saved
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - id: The group's id.
    ///   - change: Gets the saved group, or `nil` if there is none. Returns the
    ///     group to write, which must have the same id, or `nil` to leave the
    ///     file as it is. An error it throws also leaves the file as it is.
    /// - Returns: The group that was written, or `nil` if none was, and the
    ///   version of the file afterwards, or `nil` if there is no file.
    /// - Throws: ``SavedWorkspaceGroupStoreError/unreadable(_:)``,
    ///   ``SavedWorkspaceGroupStoreError/readFailed(_:)`` or
    ///   ``SavedWorkspaceGroupStoreError/newerFormat(_:)`` when this build
    ///   cannot read the file, ``SavedWorkspaceGroupStoreError/writeFailed(_:)``
    ///   when the write fails, and whatever `change` throws.
    public func update(
        id: UUID,
        _ change: @Sendable (SavedWorkspaceGroup<Snapshot>?) throws -> SavedWorkspaceGroup<Snapshot>?
    ) throws -> (written: SavedWorkspaceGroup<Snapshot>?, revision: SavedWorkspaceGroupRevision?) {
        let saved: SavedWorkspaceGroup<Snapshot>?
        do {
            saved = try load(id: id)
        } catch SavedWorkspaceGroupStoreError.notFound {
            saved = nil
        }
        let changed = try change(saved)
        if let changed {
            try prepareDirectory()
            try write(changed)
        }
        return (changed, revision(of: id))
    }

    /// Returns the version of a group's file without reading its contents.
    ///
    /// - Parameter id: The group's id.
    /// - Returns: The version, or `nil` if there is no file.
    public func revision(of id: UUID) -> SavedWorkspaceGroupRevision? {
        attributes(id).map(SavedWorkspaceGroupRevision.init(attributes:))
    }

    /// Creates the private folder if needed, and removes leftover temporary files.
    private func prepareDirectory() throws {
        removeStaleTemporaryFiles()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            // The folder may have existed already with another mode.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }
    }

    private func write(_ group: SavedWorkspaceGroup<Snapshot>) throws {
        do {
            let data = try SessionSnapshotCodingStack().run { try JSONEncoder().encode(group) }
            try writePrivately(data, to: fileURL(group.id))
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }
    }

    /// Removes a group's file, whether or not it can be read.
    ///
    /// Temporary files left by an interrupted save are removed too.
    ///
    /// - Parameters:
    ///   - id: The group's id.
    ///   - revision: The version to remove, from ``SavedWorkspaceGroupListing/revision``,
    ///     or `nil` for whatever is there.
    /// - Throws: ``SavedWorkspaceGroupStoreError/notFound(_:)`` when there is no
    ///   file, ``SavedWorkspaceGroupStoreError/changed(_:)`` when it is not
    ///   that version, and ``SavedWorkspaceGroupStoreError/writeFailed(_:)``
    ///   when it cannot be removed.
    public func delete(id: UUID, revision: SavedWorkspaceGroupRevision? = nil) throws {
        removeStaleTemporaryFiles()
        if let revision, let current = self.revision(of: id), current != revision {
            throw SavedWorkspaceGroupStoreError.changed(id)
        }
        do {
            try FileManager.default.removeItem(at: fileURL(id))
        } catch CocoaError.fileNoSuchFile {
            throw SavedWorkspaceGroupStoreError.notFound(id)
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }
    }

    private nonisolated func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    /// The group that a file belongs to, or `nil` if its name is not that of a group file.
    private nonisolated func groupId(fileName: String) -> UUID? {
        guard fileName.hasSuffix(".json") else { return nil }
        return UUID(uuidString: String(fileName.dropLast(".json".count)))
    }

    private nonisolated func attributes(_ id: UUID) -> [FileAttributeKey: Any]? {
        try? FileManager.default.attributesOfItem(atPath: fileURL(id).path)
    }

    private func temporaryFileURL() -> URL {
        directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
    }

    private func isTemporaryFileName(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".tmp") else { return false }
        return UUID(uuidString: String(name.dropFirst().dropLast(".tmp".count))) != nil
    }

    /// Removes temporary files that an interrupted save left behind, which hold
    /// scrollback and have no row to delete them from. Best effort: a failure
    /// here must not fail the caller.
    private func removeStaleTemporaryFiles() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let cutoff = Date(timeIntervalSinceNow: -staleTemporaryFileAge)
        for name in names where isTemporaryFileName(name) {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            guard let modified = attributes?[.modificationDate] as? Date, modified < cutoff else {
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func listing(fileName: String) -> SavedWorkspaceGroupListing? {
        guard let id = groupId(fileName: fileName) else { return nil }
        // Read first: if another process replaces the file meanwhile, the row
        // has the older revision and a delete is refused.
        let attributes = attributes(id)
        let revision = attributes.map(SavedWorkspaceGroupRevision.init(attributes:))
        if let group = try? load(id: id) {
            return SavedWorkspaceGroupListing(
                id: id,
                name: group.name,
                workspaceCount: group.workspaceCount,
                workspaces: group.snapshot.workspaceSummaries,
                savedAt: group.savedAt,
                isReadable: true,
                revision: revision,
                followedGroup: group.snapshot.followedGroup
            )
        }
        return SavedWorkspaceGroupListing(
            id: id,
            name: nil,
            workspaceCount: nil,
            workspaces: [],
            savedAt: attributes?[.modificationDate] as? Date ?? .distantPast,
            isReadable: false,
            revision: revision,
            followedGroup: nil
        )
    }

    /// Writes `data` to a new 0600 file beside `url`, then renames it into
    /// place. `Data.write(options: .atomic)` cannot set the mode before the
    /// file has its final name.
    private func writePrivately(_ data: Data, to url: URL) throws {
        let temporary = temporaryFileURL()
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            // The umask can clear bits from the mode passed to open.
            guard fchmod(descriptor, 0o600) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
