import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// An announced power-off that happens, and one that another app stops.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class PowerOffAnnouncementTests {
    private let clock = SidebarTestManualClock()
    /// Every change, in order. The last one is the current state.
    private var changes: [Bool] = []
    private lazy var announcement = PowerOffAnnouncement(clock: clock) { [unowned self] in changes.append($0) }

    @Test func endsAMinuteAfterItsSave() async throws {
        let number = try #require(announcement.begin(isAlreadyTerminating: false))
        #expect(changes == [true])
        #expect(announcement.maySave(number))
        // The search for agents and the save take their time.
        clock.advance(by: .seconds(300))
        #expect(changes == [true])

        announcement.didSave(number)
        await clock.waitUntilSleeping(for: .seconds(60))
        clock.advance(by: .seconds(59))
        #expect(clock.sleeperCount == 1)
        #expect(changes == [true])
        clock.advance(by: .seconds(1))
        await waitForEnd()

        #expect(changes == [true, false])
        #expect(!announcement.maySave(number))
    }

    @Test func windowCloseEndsItAtOnce() async throws {
        let number = try #require(announcement.begin(isAlreadyTerminating: false))
        announcement.didSave(number)
        await clock.waitUntilSleeping()

        announcement.end()
        announcement.end()

        #expect(changes == [true, false])
        await clock.waitUntilIdle()
        #expect(changes == [true, false])
    }

    /// The observer still works when the user closes a window.
    @Test func endBeforeTheSaveMakesItUnwanted() throws {
        let number = try #require(announcement.begin(isAlreadyTerminating: false))

        announcement.end()

        #expect(!announcement.maySave(number))
        announcement.didSave(number)
        #expect(clock.sleeperCount == 0)
        #expect(changes == [true, false])
    }

    @Test(arguments: [false, true])
    func confirmedQuitIsNeverReset(isConfirmedBeforeTheSave: Bool) async throws {
        let number = try #require(announcement.begin(isAlreadyTerminating: false))
        if isConfirmedBeforeTheSave {
            announcement.quitIsCertain()
            #expect(announcement.maySave(number))
            announcement.didSave(number)
        } else {
            announcement.didSave(number)
            await clock.waitUntilSleeping()
            announcement.quitIsCertain()
        }
        await clock.waitUntilIdle()

        clock.advance(by: .seconds(60))
        announcement.end()

        #expect(clock.sleeperCount == 0)
        #expect(changes == [true])
    }

    @Test func secondAnnouncementStartsOver() async throws {
        let first = try #require(announcement.begin(isAlreadyTerminating: false))
        announcement.didSave(first)
        await clock.waitUntilSleeping()
        clock.advance(by: .seconds(50))

        let second = try #require(announcement.begin(isAlreadyTerminating: true))
        await clock.waitUntilIdle()
        #expect(!announcement.maySave(first))
        #expect(announcement.maySave(second))
        announcement.didSave(first)
        clock.advance(by: .seconds(60))
        #expect(!changes.contains(false))

        announcement.didSave(second)
        await clock.waitUntilSleeping(for: .seconds(60))
        clock.advance(by: .seconds(60))
        await waitForEnd()
        #expect(changes == [true, true, false])
    }

    /// The quit set the state first, so the announcement must not end it.
    @Test func announcementDuringAQuitDoesNotEndIt() throws {
        announcement.quitIsCertain()
        let number = try #require(announcement.begin(isAlreadyTerminating: true))

        announcement.didSave(number)
        announcement.end()

        #expect(clock.sleeperCount == 0)
        #expect(changes == [true])
    }

    /// The quit stops the agents after its save, so a search from before must not be saved.
    @Test func nothingIsSavedAfterTheQuitsOwnSave() throws {
        let number = try #require(announcement.begin(isAlreadyTerminating: false))

        announcement.quitWillSave()

        #expect(!announcement.maySave(number))
        announcement.didSave(number)
        announcement.end()
        #expect(changes == [true])
        #expect(announcement.begin(isAlreadyTerminating: true) == nil)
        #expect(changes == [true])
    }

    private func waitForEnd() async {
        while changes.last != false { await Task.yield() }
    }
}
