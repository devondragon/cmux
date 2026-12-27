import CmuxRemoteMac
import Foundation
import os

/// A keychain in memory that can be locked, or show a prompt that nobody has answered yet.
final class RemoteMacTestKeychain: RemoteMacKeychain {
    private struct State {
        var key: Data?
        var failure: RemoteMacKeyError?
        var reads = 0
    }

    // The protocol is synchronous and is called from the key store's actor, so an actor can't hold this.
    private let state: OSAllocatedUnfairLock<State>
    /// Blocks a read the way a keychain prompt does. Nil when there is no prompt.
    private let prompt: DispatchSemaphore?
    /// Yields each time a read starts.
    let asked: AsyncStream<Void>
    private let asking: AsyncStream<Void>.Continuation

    init(key: Data?, showsPrompt: Bool = false) {
        state = OSAllocatedUnfairLock(initialState: State(key: key))
        prompt = showsPrompt ? DispatchSemaphore(value: 0) : nil
        (asked, asking) = AsyncStream<Void>.makeStream()
    }

    var reads: Int { state.withLock { $0.reads } }

    /// Makes every read fail, or work again with nil.
    func fail(with failure: RemoteMacKeyError?) {
        state.withLock { $0.failure = failure }
    }

    /// Lets one waiting read go on.
    func answerPrompt() {
        prompt?.signal()
    }

    func read() throws -> Data? {
        asking.yield()
        prompt?.wait()
        return try state.withLock { state in
            state.reads += 1
            if let failure = state.failure { throw failure }
            return state.key
        }
    }

    func add(_ key: Data) throws {
        try state.withLock { state in
            if state.key != nil { throw RemoteMacKeyError.duplicate }
            state.key = key
        }
    }
}
