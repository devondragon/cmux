import CryptoKit
import Foundation
import Security
import Testing
import CmuxRemoteMac

@Suite struct RemoteMacKeyStoreTests {
    private let locked = RemoteMacKeyError.unavailable(errSecInteractionNotAllowed)

    @Test func createsOneKeyAndReusesIt() async throws {
        let keychain = FakeKeychain()
        let store = RemoteMacKeyStore(keychain: keychain)
        let first = try await store.identity().id
        let cached = try await store.identity().id
        #expect(cached == first)
        #expect(keychain.reads == 1)

        let second = try await RemoteMacKeyStore(keychain: keychain).identity().id
        #expect(second == first)
        #expect(keychain.adds == 1)
        let saved = try P256.Signing.PrivateKey(rawRepresentation: #require(keychain.stored))
        #expect(RemoteMacIdentity(privateKey: saved).id == first)
    }

    /// A prompt can block the call for hours. Swift's shared threads are few, and none is replaced
    /// while it is blocked.
    @Test func theKeychainIsReadOnAThreadOfItsOwn() async throws {
        let keychain = FakeKeychain()
        _ = try await RemoteMacKeyStore(keychain: keychain).identity()
        let queue = try #require(keychain.queue)
        #expect(!queue.hasSuffix(".cooperative"), "\(queue)")
    }

    @Test func manyCallersAtOnceMakeOneAttempt() async throws {
        let keychain = FakeKeychain()
        let store = RemoteMacKeyStore(keychain: keychain)
        let ids = try await withThrowingTaskGroup(of: RemoteMacID.self) { group in
            for _ in 0..<20 { group.addTask { try await store.identity().id } }
            return try await group.reduce(into: Set()) { $0.insert($1) }
        }
        #expect(ids.count == 1)
        #expect(keychain.reads == 1)
        #expect(keychain.adds == 1)
    }

    @Test func lockedKeychainMakesNoKey() async {
        let keychain = FakeKeychain()
        keychain.readFailure = locked
        let store = RemoteMacKeyStore(keychain: keychain)

        await #expect(throws: locked) { try await store.identity() }
        #expect(keychain.adds == 0)
    }

    @Test func triesAgainAfterAFailure() async throws {
        let key = P256.Signing.PrivateKey()
        let keychain = FakeKeychain(stored: key.rawRepresentation)
        keychain.readFailure = locked
        let store = RemoteMacKeyStore(keychain: keychain)
        await #expect(throws: locked) { try await store.identity() }

        keychain.readFailure = nil
        let id = try await store.identity().id
        #expect(id == RemoteMacIdentity(privateKey: key).id)
    }

    @Test func aKeyThatCantBeSavedIsNotUsed() async throws {
        let keychain = FakeKeychain()
        keychain.addFailure = locked
        let store = RemoteMacKeyStore(keychain: keychain)
        await #expect(throws: locked) { try await store.identity() }
        #expect(keychain.stored == nil)

        keychain.addFailure = nil
        let id = try await store.identity().id
        #expect(keychain.adds == 2)
        let saved = try P256.Signing.PrivateKey(rawRepresentation: #require(keychain.stored))
        #expect(RemoteMacIdentity(privateKey: saved).id == id)
    }

    @Test func damagedKeyIsReportedNotReplaced() async {
        let damaged = Data([1, 2, 3, 4, 5])
        let keychain = FakeKeychain(stored: damaged)
        let store = RemoteMacKeyStore(keychain: keychain)

        await #expect(throws: RemoteMacKeyError.damaged) { try await store.identity() }
        #expect(keychain.adds == 0)
        #expect(keychain.stored == damaged)
    }

    @Test func anotherProcessWonTheRace() async throws {
        let winner = P256.Signing.PrivateKey()
        let keychain = FakeKeychain()
        keychain.savedByAnotherProcess = winner.rawRepresentation
        let store = RemoteMacKeyStore(keychain: keychain)

        let id = try await store.identity().id
        #expect(id == RemoteMacIdentity(privateKey: winner).id)
        #expect(keychain.adds == 1)
        #expect(keychain.reads == 2)
    }

    @Test func duplicateWithNothingToReadIsAnError() async {
        let keychain = FakeKeychain()
        keychain.refusesAsDuplicate = true
        let store = RemoteMacKeyStore(keychain: keychain)

        await #expect(throws: RemoteMacKeyError.duplicate) { try await store.identity() }
    }
}
