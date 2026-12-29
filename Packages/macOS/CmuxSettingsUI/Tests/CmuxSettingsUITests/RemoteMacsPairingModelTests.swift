import Foundation
import Testing
@testable import CmuxSettingsUI

/// The time limit only bounds a failure. Every wait ends when its test is canceled.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct RemoteMacsPairingModelTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 0)
    private let code = RemoteMacsPairingCode("K7QX-92MD-4HTP-W3RC")
    private let clock = ManualClock()
    private let host = FakePairingHost()
    private let model: RemoteMacsPairingModel

    init() {
        let host = host
        model = RemoteMacsPairingModel(
            actions: host.actions,
            copy: { host.copied.append($0) },
            announce: { host.announced.append($0) },
            clock: clock,
            now: { Self.start }
        )
        host.offer = .code(code, expires: Self.start.addingTimeInterval(600))
    }

    @Test func showsTheCodeAndCountsDown() async throws {
        #expect(model.phase == .closed)
        try await openAndShowCode()
        #expect(model.secondsLeft == 600)
        #expect(model.timeLeft == "10:00")

        clock.advance(by: .seconds(1))
        try await wait { model.secondsLeft == 599 }
        try await clock.waitForSleepers()
        clock.advance(by: .milliseconds(18_500))
        try await wait { model.secondsLeft == 581 }
        #expect(model.timeLeft == "9:41")
        #expect(model.phase == .code(code))
        #expect(host.cancels == 0)
    }

    @Test func closingCancelsAndForgetsTheCode() async throws {
        try await openAndShowCode()
        model.close()
        #expect(model.phase == .closed)
        try await wait { host.cancels == 1 }
        #expect(clock.sleeperCount == 0)

        model.copyCode()
        #expect(host.copied.isEmpty)
        // A second close, as when a button and the sheet both ask for it. It does nothing.
        model.close()
        model.open()
        try await wait { model.phase == .code(code) }
        #expect(host.cancels == 1)
    }

    @Test func expiryCancelsAndHidesTheCode() async throws {
        try await openAndShowCode()
        clock.advance(by: .milliseconds(599_999))
        try await wait { model.secondsLeft == 1 }
        #expect(model.phase == .code(code))
        #expect(host.cancels == 0)

        try await clock.waitForSleepers()
        clock.advance(by: .milliseconds(1))
        try await wait { host.cancels == 1 }
        #expect(model.phase == .expired)
        #expect(model.secondsLeft == 0)
        #expect(host.announced == ["This code has expired."])
    }

    @Test func expiredCodeCanBeReplaced() async throws {
        try await expire()
        let next = RemoteMacsPairingCode("AAAA-BBBB-CCCC-DDDD")
        host.offer = .code(next, expires: Self.start.addingTimeInterval(600))
        model.requestNewCode()
        try await wait { model.phase == .code(next) }
        #expect(model.secondsLeft == 600)
        #expect(host.starts == 2)
        #expect(host.cancels == 1)
    }

    @Test func pairedNameHidesTheCode() async throws {
        try await openAndShowCode()
        host.pair("MacBook Air")
        try await wait { model.phase == .paired("MacBook Air") }
        #expect(model.message == "Paired with MacBook Air.")
        #expect(host.announced == ["Paired with MacBook Air."])
        #expect(model.secondsLeft == 0)

        // The countdown has ended too, so it can't replace the name later.
        try await wait { host.nameStreamsEnded == 1 }
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(600))
        #expect(model.phase == .paired("MacBook Air"))
    }

    /// The laptop can use the code in its last moment and be announced just after it.
    @Test func nameThatArrivesAfterExpiryIsShown() async throws {
        try await expire()
        host.pair("MacBook Air")
        try await wait { model.phase == .paired("MacBook Air") }
    }

    /// The laptop's pairing was saved under the old code, just after the user asked for a new one. The
    /// sheet no longer shows the new code, so it must not work either.
    @Test func nameThatArrivesWithANewCodeCancelsThatCode() async throws {
        try await expire()
        host.holdsStart = true
        model.requestNewCode()
        try await wait { host.starts == 2 }
        host.pair("MacBook Air")
        host.releaseStart()
        try await wait { model.phase == .paired("MacBook Air") && host.cancels == 2 }
        #expect(host.log == ["start", "started", "cancel", "start", "started", "cancel"])
        #expect(clock.sleeperCount == 0)

        // Closing comes later, and the sheet still said that the Mac is paired.
        #expect(host.announced.last == "Paired with MacBook Air.")
        model.close()
        model.open()
        try await wait { host.starts == 3 }
        #expect(host.log.dropFirst(6) == ["cancel", "start"])
        host.releaseStart()
    }

    @Test func refusedStartShowsItsMessage() async throws {
        host.offer = .unavailable("The list of paired Macs can't be read.")
        model.open()
        try await wait { model.phase == .unavailable("The list of paired Macs can't be read.") }
        #expect(model.message == "The list of paired Macs can't be read.")
        #expect(host.announced == ["The list of paired Macs can't be read."])
        model.copyCode()
        #expect(host.copied.isEmpty)
    }

    @Test func blockingCancelsTheCodeAndSaysWhy() async throws {
        try await openAndShowCode()
        #expect(host.announced.isEmpty)
        model.block("The port is in use.")
        #expect(model.phase == .unavailable("The port is in use."))
        #expect(model.secondsLeft == 0)
        #expect(host.announced == ["The port is in use."])
        try await wait { host.cancels == 1 }
        #expect(clock.sleeperCount == 0)
    }

    @Test func blockingBeforeTheCodeArrivesCancelsIt() async throws {
        host.holdsStart = true
        model.open()
        try await wait { host.starts == 1 }
        model.block("The port is in use.")
        host.releaseStart()
        try await wait { host.cancels == 1 }
        #expect(host.log == ["start", "started", "cancel"])
        #expect(model.phase == .unavailable("The port is in use."))
    }

    @Test func blockingChangesNothingWithoutACode() async throws {
        model.block("The port is in use.")
        #expect(model.phase == .closed)

        try await openAndShowCode()
        host.pair("MacBook Air")
        try await wait { model.phase == .paired("MacBook Air") }
        model.block("The port is in use.")
        #expect(model.phase == .paired("MacBook Air"))
        #expect(host.announced == ["Paired with MacBook Air."])
    }

    /// The host makes the code only after the sheet is gone, so the cancel has to come later still.
    @Test func closingBeforeTheCodeArrivesCancelsIt() async throws {
        host.holdsStart = true
        model.open()
        try await wait { host.starts == 1 }
        model.close()
        #expect(host.cancels == 0)
        host.releaseStart()
        try await wait { host.cancels == 1 }
        #expect(host.log == ["start", "started", "cancel"])
        #expect(model.phase == .closed)
    }

    /// The first sheet's cancel must not end the second sheet's code.
    @Test func reopeningWaitsForTheLastCancel() async throws {
        try await openAndShowCode()
        model.close()
        model.open()
        try await wait { model.phase == .code(code) }
        #expect(host.log == ["start", "started", "cancel", "start", "started"])
    }

    @Test func copyPassesTheCodeOn() async throws {
        try await openAndShowCode()
        model.copyCode()
        #expect(host.copied == [code])
    }

    private func openAndShowCode() async throws {
        model.open()
        #expect(model.phase == .starting)
        try await wait { model.phase == .code(code) }
        try await clock.waitForSleepers()
    }

    private func expire() async throws {
        try await openAndShowCode()
        clock.advance(by: .seconds(600))
        try await wait { host.cancels == 1 }
        #expect(model.phase == .expired)
    }

    private func wait(until condition: () -> Bool) async throws {
        try await ChangeWaiter().wait(until: condition)
    }
}
