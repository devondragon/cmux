import Darwin
import Testing
@testable import CmuxControlSocket

/// dmux's socket is in `/tmp`, which all accounts of a Mac share. If another
/// account has dmux open, this one needs a socket of its own.
@Suite struct DmuxSocketFallbackTests {
    let policy = SocketListenerPolicy()

    @Test(arguments: ["open_lock", "existing_path", "stat_existing_path", "unlink", "bind"])
    func anotherAccountsSocketLeadsToAPathOfThisAccount(stage: String) {
        #expect(fallback(stage: stage, errnoCode: EACCES) == "/tmp/cmux-staging-dmux-502.sock")
        #expect(fallback(stage: stage, errnoCode: EPERM) == "/tmp/cmux-staging-dmux-502.sock")
    }

    /// The same account's own dmux has the socket, so a second copy gets none.
    @Test func aSecondCopyInTheSameAccountDoesNotFallBack() {
        #expect(fallback(stage: "lock", errnoCode: EWOULDBLOCK) == nil)
        #expect(fallback(stage: "bind", errnoCode: EADDRINUSE) == nil)
    }

    @Test func thePathOfThisAccountHasNoFurtherFallback() {
        #expect(fallback(path: "/tmp/cmux-staging-dmux-502.sock", stage: "bind", errnoCode: EACCES) == nil)
    }

    private func fallback(
        path: String = "/tmp/cmux-staging-dmux.sock",
        stage: String,
        errnoCode: Int32
    ) -> String? {
        policy.fallbackSocketPathAfterBindFailure(
            requestedPath: path,
            stage: stage,
            errnoCode: errnoCode,
            currentUserID: 502
        )
    }
}
