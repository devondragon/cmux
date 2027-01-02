@testable import CmuxSudoBrokerUI
import AppKit
import CmuxSudoBroker
import Foundation
import Testing

@Suite("Sudo approval window close", .serialized)
@MainActor
struct SudoApprovalWindowCloseTests {
    @Test("A close that the app starts leaves a request pending", arguments: [false, true])
    func closingDoesNotDeny(programmatic: Bool) async throws {
        let presentation = Self.presentation()
        var denialCount = 0
        var closeCount = 0
        let controller = SudoApprovalWindowController(
            presentation: presentation,
            approve: {},
            deny: { denialCount += 1 },
            didClose: { closeCount += 1 }
        )
        if programmatic {
            controller.dismiss()
        } else {
            controller.close()
        }
        await Self.finishCloseEvent()
        #expect(closeCount == 1)
        #expect(denialCount == 0)
        #expect(presentation.canDecide)
    }

    @Test("Closing the window without a choice denies the request")
    func userCloseDenies() async {
        let presentation = Self.presentation()
        var denialCount = 0
        var closeCount = 0
        let controller = SudoApprovalWindowController(
            presentation: presentation,
            approve: {},
            deny: { denialCount += 1 },
            didClose: { closeCount += 1 }
        )
        defer { controller.dismiss() }

        // The red button and Command-W both end up in performClose.
        controller.window?.performClose(nil)
        await Self.finishCloseEvent()

        #expect(denialCount == 1)
        // As with Deny, the window goes away when the broker has settled the request.
        #expect(closeCount == 0)
    }

    @Test("Closing the window after a choice only closes it", arguments: [nil, .approved, .executing] as [SudoRequestPhase?])
    func userCloseAfterDecision(phase: SudoRequestPhase?) async {
        let presentation = Self.presentation()
        presentation.beginDecision()
        if let phase { presentation.update(phase: phase) }
        var denialCount = 0
        var closeCount = 0
        let controller = SudoApprovalWindowController(
            presentation: presentation,
            approve: {},
            deny: { denialCount += 1 },
            didClose: { closeCount += 1 }
        )

        controller.window?.performClose(nil)
        await Self.finishCloseEvent()

        #expect(denialCount == 0)
        #expect(closeCount == 1)
    }

    /// Lets AppKit finish a close event, including work scheduled by the window's
    /// delegate. No time-based delay is needed to observe the callback path.
    private static func finishCloseEvent() async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform { continuation.resume() }
        }
    }

    private static func presentation() -> SudoApprovalPresentation {
        SudoApprovalPresentation(snapshot: SudoPendingRequest(
            request: SudoRequest(
                id: "close-test",
                reason: "test",
                requesterPid: 123,
                requesterCommand: "test",
                currentDirectory: "/tmp",
                createdAt: .now
            ),
            script: "echo test\n"
        ))
    }
}
