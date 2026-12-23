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
/// let rows = await store.list()
/// let reopened = try await store.load(id: group.id)
/// ```
public actor SavedWorkspaceGroupStore<Snapshot: Codable & Sendable> {
    /// The one field read before the rest of a file, so a newer format is
    /// recognized even when its other fields no longer decode.
    private struct Header: Decodable {
        let formatVersion: Int
    }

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
    ///   does not exist or cannot be listed.
    public func list() -> [SavedWorkspaceGroupListing] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .compactMap(listing(fileName:))
            .sorted { ($0.savedAt, $0.id.uuidString) > ($1.savedAt, $1.id.uuidString) }
    }

    /// Reads one saved group.
    ///
    /// - Parameter id: The group's id.
    /// - Returns: The saved group.
    /// - Throws: ``SavedWorkspaceGroupStoreError/notFound(_:)``,
    ///   ``SavedWorkspaceGroupStoreError/unreadable(_:)`` or
    ///   ``SavedWorkspaceGroupStoreError/newerFormat(_:)``.
    public func load(id: UUID) throws -> SavedWorkspaceGroup<Snapshot> {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(id))
        } catch CocoaError.fileReadNoSuchFile {
            throw SavedWorkspaceGroupStoreError.notFound(id)
        } catch {
            throw SavedWorkspaceGroupStoreError.unreadable(id)
        }

        let group: SavedWorkspaceGroup<Snapshot>
        do {
            group = try SessionSnapshotCodingStack().run {
                let decoder = JSONDecoder()
                let version = try decoder.decode(Header.self, from: data).formatVersion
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

        // A copied or renamed file would otherwise show up under two ids.
        guard group.id == id else {
            throw SavedWorkspaceGroupStoreError.unreadable(id)
        }
        return group
    }

    /// Writes a group, replacing an earlier readable save of the same group.
    ///
    /// The write is atomic: the file holds either the old contents or the new.
    ///
    /// - Parameter group: The group to write.
    /// - Throws: ``SavedWorkspaceGroupStoreError/unreadable(_:)`` or
    ///   ``SavedWorkspaceGroupStoreError/newerFormat(_:)`` when a file this
    ///   build cannot read is already there, and
    ///   ``SavedWorkspaceGroupStoreError/writeFailed(_:)`` when the write fails.
    public func save(_ group: SavedWorkspaceGroup<Snapshot>) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }

        do {
            _ = try load(id: group.id)
        } catch SavedWorkspaceGroupStoreError.notFound {
            // First save of this group.
        }

        do {
            let data = try SessionSnapshotCodingStack().run { try JSONEncoder().encode(group) }
            try writePrivately(data, to: fileURL(group.id))
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }
    }

    /// Removes a group's file, whether or not it can be read.
    ///
    /// - Parameter id: The group's id.
    /// - Throws: ``SavedWorkspaceGroupStoreError/notFound(_:)`` when there is no
    ///   file, and ``SavedWorkspaceGroupStoreError/writeFailed(_:)`` when it
    ///   cannot be removed.
    public func delete(id: UUID) throws {
        do {
            try FileManager.default.removeItem(at: fileURL(id))
        } catch CocoaError.fileNoSuchFile {
            throw SavedWorkspaceGroupStoreError.notFound(id)
        } catch {
            throw SavedWorkspaceGroupStoreError.writeFailed(error.localizedDescription)
        }
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    private func listing(fileName: String) -> SavedWorkspaceGroupListing? {
        guard fileName.hasSuffix(".json"),
              let id = UUID(uuidString: String(fileName.dropLast(".json".count))) else {
            return nil
        }
        if let group = try? load(id: id) {
            return SavedWorkspaceGroupListing(
                id: id,
                name: group.name,
                workspaceCount: group.workspaceCount,
                savedAt: group.savedAt,
                isReadable: true
            )
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL(id).path)
        return SavedWorkspaceGroupListing(
            id: id,
            name: nil,
            workspaceCount: nil,
            savedAt: attributes?[.modificationDate] as? Date ?? .distantPast,
            isReadable: false
        )
    }

    /// Writes `data` to a new 0600 file beside `url`, then renames it into
    /// place. `Data.write(options: .atomic)` cannot set the mode before the
    /// file has its final name.
    private func writePrivately(_ data: Data, to url: URL) throws {
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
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
