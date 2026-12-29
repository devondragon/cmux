import CmuxRemoteMac
import Foundation

/// A keychain item held in memory, so no test reads or writes the user's keychain.
final class FakeKeychain: RemoteMacKeychain {
    // Safe because a test changes and reads these only between awaited calls to a store,
    // and the store's actor is the only other code that touches them.
    nonisolated(unsafe) var stored: Data?
    nonisolated(unsafe) var readFailure: RemoteMacKeyError?
    /// What another process saves between this process's `read` and `add`.
    nonisolated(unsafe) var savedByAnotherProcess: Data?
    nonisolated(unsafe) var refusesAsDuplicate = false
    nonisolated(unsafe) var addFailure: RemoteMacKeyError?
    nonisolated(unsafe) private(set) var reads = 0
    nonisolated(unsafe) private(set) var adds = 0
    /// The name of the Dispatch queue that the last `read` ran on.
    nonisolated(unsafe) private(set) var queue: String?

    init(stored: Data? = nil) {
        self.stored = stored
    }

    func read() throws -> Data? {
        reads += 1
        queue = String(cString: __dispatch_queue_get_label(nil))
        if let readFailure { throw readFailure }
        return stored
    }

    func add(_ key: Data) throws {
        adds += 1
        if let addFailure { throw addFailure }
        if let savedByAnotherProcess { stored = savedByAnotherProcess }
        if refusesAsDuplicate || stored != nil { throw RemoteMacKeyError.duplicate }
        stored = key
    }
}
