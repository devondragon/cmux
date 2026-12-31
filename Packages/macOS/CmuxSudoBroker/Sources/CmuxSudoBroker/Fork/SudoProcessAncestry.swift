import Darwin

/// The running process and the ones that started it.
struct SudoProcessAncestry: Sendable {
    /// The IDs of `processIdentifier`, its parent, the parent of that, and so on, without launchd.
    ///
    /// The list ends early at a process that can't be read. Root can read all of them.
    func identifiers(from processIdentifier: Int32 = getpid()) -> Set<Int32> {
        var found: Set<Int32> = []
        var current = processIdentifier
        while current > 1, found.insert(current).inserted, let parent = parent(of: current) {
            current = parent
        }
        return found
    }

    private func parent(of processIdentifier: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(exactly: info.pbi_ppid)
    }
}
