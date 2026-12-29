import Foundation
import Observation

/// What the Pair sheet shows: one pairing code, from asking for it until the sheet closes.
///
/// The page keeps one model for every time it shows the sheet. Each run waits for the one before
/// it, so the cancel of a closed sheet can't end the code of the next one.
@MainActor
@Observable
final class RemoteMacsPairingModel {
    enum Phase: Equatable {
        /// The sheet is closed.
        case closed
        /// Waiting for the host's answer.
        case starting
        /// The other Mac can use this code now.
        case code(RemoteMacsPairingCode)
        /// The time ran out before a Mac paired.
        case expired
        /// The Mac with this name used the code.
        case paired(String)
        /// There is no code, for the reason in the text.
        case unavailable(String)
    }

    /// The code exists nowhere else in this model, so leaving ``Phase/code(_:)`` forgets it.
    private(set) var phase = Phase.closed
    /// How long the code still works, rounded up. 0 when there is no code.
    private(set) var secondsLeft = 0

    @ObservationIgnored private let actions: RemoteMacsSettingsActions
    @ObservationIgnored private let copy: (RemoteMacsPairingCode) -> Void
    @ObservationIgnored private let announce: (String) -> Void
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var run: Task<Void, Never>?

    /// - Parameters:
    ///   - actions: Starts and cancels codes, and announces new pairings.
    ///   - copy: Puts a code on the pasteboard.
    ///   - announce: Speaks a text with VoiceOver. It never gets the code.
    ///   - clock: Counts down. The default keeps counting while the Mac sleeps, as the host's does.
    ///   - now: Read once per code, to turn its expiry date into a time on `clock`.
    init(
        actions: RemoteMacsSettingsActions,
        copy: @escaping (RemoteMacsPairingCode) -> Void,
        announce: @escaping (String) -> Void,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.actions = actions
        self.copy = copy
        self.announce = announce
        self.clock = clock
        self.now = now
    }

    /// The time left as minutes and seconds.
    var timeLeft: String {
        Duration.seconds(secondsLeft).formatted(.time(pattern: .minuteSecond))
    }

    /// Why the sheet shows no code: it expired, a Mac used it, or there is none. Otherwise nil.
    var message: String? {
        switch phase {
        case .closed, .starting, .code:
            nil
        case .expired:
            String(localized: "settings.remoteMacs.pair.expired", defaultValue: "This code has expired.", bundle: .module)
        case .paired(let name):
            String(localized: "settings.remoteMacs.pair.paired", defaultValue: "Paired with \(name).", bundle: .module)
        case .unavailable(let reason):
            reason
        }
    }

    /// Asks for a code. Call it when the sheet appears.
    func open() {
        guard phase == .closed else { return }
        begin()
    }

    /// Asks for another code after one expired.
    func requestNewCode() {
        guard phase == .expired else { return }
        begin()
    }

    /// Forgets the code and cancels it on the host. Call it when the sheet is gone, however it closed.
    func close() {
        guard phase != .closed else { return }
        end(in: .closed)
    }

    /// Cancels the code because no Mac can connect any more. A Mac that already paired stays on screen.
    ///
    /// - Parameter reason: Shown in place of the code.
    func block(_ reason: String) {
        switch phase {
        case .closed, .paired, .unavailable(reason): return
        case .starting, .code, .expired, .unavailable: end(in: .unavailable(reason))
        }
    }

    private func end(in newPhase: Phase) {
        show(newPhase)
        let previous = run
        previous?.cancel()
        run = Task { [actions] in
            // The host may still be making the code. A cancel before that would miss it.
            await previous?.value
            await actions.cancelPairing()
        }
    }

    /// Copies the code, if there is one.
    func copyCode() {
        guard case .code(let code) = phase else { return }
        copy(code)
    }

    /// Leaves the code, and says why if there is something to say.
    private func show(_ newPhase: Phase) {
        phase = newPhase
        secondsLeft = 0
        if let message { announce(message) }
    }

    private func begin() {
        phase = .starting
        let previous = run
        previous?.cancel()
        run = Task {
            await previous?.value
            await pair()
        }
    }

    /// Shows a code until a Mac pairs or this task is canceled.
    ///
    /// Nothing may change ``phase`` after a cancellation. It belongs to the next run by then.
    private func pair() async {
        guard !Task.isCancelled else { return }
        // Subscribed before there is a code, so no name is missed.
        let names = actions.pairedNames()
        let offer = await actions.startPairing()
        guard !Task.isCancelled else { return }
        switch offer {
        case .unavailable(let reason):
            show(.unavailable(reason))
        case .code(let code, let expires):
            let lifetime = Duration.seconds(expires.timeIntervalSince(now()))
            secondsLeft = wholeSeconds(lifetime)
            phase = .code(code)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.countDown(lifetime, on: self.clock) }
                // Goes on after the code expired. A Mac that used it in the last moment is announced late.
                for await name in names {
                    guard !Task.isCancelled else { return }
                    show(.paired(name))
                    group.cancelAll()
                    // The Mac may have used the code before this one, and this one would go on working. The
                    // new pairing is safe: it has used up its code, and only a code can be canceled.
                    await actions.cancelPairing()
                    return
                }
            }
        }
    }

    private func countDown(_ lifetime: Duration, on clock: some Clock<Duration>) async {
        let end = clock.now.advanced(by: lifetime)
        while !Task.isCancelled {
            let left = clock.now.duration(to: end)
            secondsLeft = wholeSeconds(left)
            guard secondsLeft > 0 else {
                show(.expired)
                await actions.cancelPairing()
                return
            }
            // Until the next whole second, so late wakeups don't add up.
            do {
                try await clock.sleep(until: end.advanced(by: .seconds(1 - secondsLeft)), tolerance: nil)
            } catch {
                return
            }
        }
    }

    private func wholeSeconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return max(0, Int(seconds) + (attoseconds > 0 ? 1 : 0))
    }
}
