import Darwin
import Foundation
import Testing
@testable import CmuxSudoBroker

/// After the approved command, the root helper stops processes of the same request that got away from it.
/// The helper itself and everything that started it (`sudo`, the staging shell, `script`) name the same
/// script. They have to survive, or a command that worked is reported as terminated.
@Suite("Sudo helper survives its own cleanup")
struct SudoSelfTerminationTests {
    private static let scriptPath = "/tmp/cmux-sudo-self-termination-\(UUID().uuidString).sh"

    /// The arguments of the helper that `SudoReviewedScriptTransport` starts.
    private static let helperArguments = [
        "/private/var/root/.cmux-sudo-helper.test/helper", SudoPrivilegedExecutor.hiddenCommand,
        "4", "1", scriptPath, "digest", "token",
    ]

    @Test("The helper and its parent aren't stopped, and the exit code stays", .timeLimit(.minutes(1)))
    func helperSurvives() throws {
        let inspector = RenamedProcessInspector(arguments: [
            getpid(): Self.helperArguments, getppid(): Self.helperArguments,
        ])
        let signaler = GuardedSignaler(protected: [getpid(), getppid()])

        let outcome = try run("exit 7", inspector: inspector, signaler: signaler)

        #expect(outcome == .exited(7))
        #expect(signaler.signaled.isEmpty)
    }

    @Test("A process of the request that isn't above the helper is still stopped", .timeLimit(.minutes(1)))
    func strayProcessIsStopped() throws {
        let stray = Process()
        stray.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stray.arguments = ["60"]
        try stray.run()
        defer { stray.terminate() }
        let inspector = RenamedProcessInspector(arguments: [stray.processIdentifier: Self.helperArguments])
        let signaler = GuardedSignaler(protected: [getpid(), getppid()])

        let outcome = try run("exit 0", inspector: inspector, signaler: signaler)

        #expect(outcome == .cleanupFailed)
        stray.waitUntilExit()
        #expect(stray.terminationReason == .uncaughtSignal)
        #expect(signaler.signaled.isEmpty)
    }

    private func run(
        _ script: String, inspector: RenamedProcessInspector, signaler: GuardedSignaler
    ) throws -> SudoPrivilegedProcessOutcome {
        let fixture = try SudoTestFixture()
        defer { fixture.remove() }
        let capability = SudoReviewedScriptCapability(bytes: Data(script.utf8), temporaryDirectoryURL: fixture.root)
        return try capability.withDescriptor { descriptor in
            SudoPrivilegedProcessSupervisor(inspector: inspector, signaler: signaler).execute(
                scriptDescriptor: descriptor, displayName: Self.scriptPath, deadline: Date.now.addingTimeInterval(30)
            )
        }
    }
}

/// The real processes of this Mac, some of them with other arguments.
private struct RenamedProcessInspector: SudoProcessInspecting {
    let arguments: [Int32: [String]]
    private let base = SystemSudoProcessInspector()

    init(arguments: [Int32: [String]]) { self.arguments = arguments }

    func identity(for processIdentifier: Int32) -> SudoProcessIdentity? { base.identity(for: processIdentifier) }
    func executableURL(for processIdentifier: Int32) -> URL? { base.executableURL(for: processIdentifier) }
    func arguments(for processIdentifier: Int32) -> [String]? {
        arguments[processIdentifier] ?? base.arguments(for: processIdentifier)
    }
    func directChildProcessIdentifiers(of processIdentifier: Int32) -> [Int32] {
        base.directChildProcessIdentifiers(of: processIdentifier)
    }
    func processGroupIdentifier(for processIdentifier: Int32) -> Int32? {
        base.processGroupIdentifier(for: processIdentifier)
    }
    func processIdentifiers(inProcessGroup processGroupIdentifier: Int32) -> [Int32]? {
        base.processIdentifiers(inProcessGroup: processGroupIdentifier)
    }
    func allProcessIdentifiers() -> [Int32] { base.allProcessIdentifiers() }
    func isRunning(_ identity: SudoProcessIdentity) -> Bool { base.isRunning(identity) }
}

/// Records signals to the test process and its parent instead of sending them.
/// It sends no signals to groups, because the parent's group has other processes.
private final class GuardedSignaler: SudoProcessSignaling, @unchecked Sendable {
    private let protected: Set<Int32>
    private let base = SystemSudoProcessSignaler()
    private let lock = NSLock()
    private var recorded: [Int32] = []

    init(protected: Set<Int32>) { self.protected = protected }

    var signaled: [Int32] { lock.withLock { recorded } }

    func signal(processIdentifier: Int32, signal: Int32) -> Bool {
        guard protected.contains(processIdentifier) else {
            // Children of the protected processes belong to the test run.
            guard kill(processIdentifier, 0) == 0, getpgid(processIdentifier) != getpgrp() || isStray(processIdentifier)
            else { return true }
            return base.signal(processIdentifier: processIdentifier, signal: signal)
        }
        lock.withLock { recorded.append(processIdentifier) }
        return true
    }

    func signal(processGroupIdentifier: Int32, signal: Int32) -> Bool { true }

    private func isStray(_ processIdentifier: Int32) -> Bool {
        SystemSudoProcessInspector().arguments(for: processIdentifier) == ["/bin/sleep", "60"]
    }
}
