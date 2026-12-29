import Foundation
import Observation
import os
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: how the Tailscale name joins this Mac's other addresses. Nothing here uses a network.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RemoteMacAddressBookTests {
    private nonisolated static let first = "100.101.102.103"
    private nonisolated static let second = "100.101.102.104"

    private let names = RemoteMacTestNames()
    private let waits = RemoteMacTestWaits()
    private let hasTailscale = RemoteMacTestSwitch()
    private let hasSecondAddress = RemoteMacTestSwitch()
    private let book: RemoteMacAddressBook
    private let change: AsyncStream<Void>.Continuation

    init() {
        let (changes, change) = AsyncStream<Void>.makeStream()
        self.change = change
        book = RemoteMacAddressBook(read: { [hasTailscale, hasSecondAddress] in
            RemoteMacLocalAddresses(localHostName: "studio", interfaces: hasTailscale.isOn ? [
                RemoteMacInterfaceAddress(interface: "utun4", address: hasSecondAddress.isOn ? Self.second : Self.first),
                RemoteMacInterfaceAddress(interface: "utun4", address: "fd7a:115c:a1e0::1"),
            ] : [])
        }, findName: { [names] in await names.find($0) }, wait: { [waits] in await waits.wait($0) },
        networkChanges: { changes })
        hasTailscale.turnOn()
    }

    /// Runs `body` while the book follows the network.
    private func following(_ body: () async throws -> Void) async rethrows {
        let task = Task { await book.follow() }
        defer {
            task.cancel()
            waits.finish()
            names.finish()
        }
        try await body()
    }

    private func wait(until condition: () -> Bool) async throws {
        while true {
            let (changes, change) = AsyncStream<Void>.makeStream()
            if withObservationTracking(condition, onChange: { change.finish() }) { return }
            for await _ in changes {}
            try Task.checkCancellation()
        }
    }

    /// Lets an answer that was just given arrive.
    private func settle() async {
        for _ in 0..<100 { await Task.yield() }
    }

    private func findFirstName() async throws {
        try await wait { names.asked == [Self.first] }
        names.answer(0, with: "studio")
        try await wait { book.current.tailscaleName == "studio" }
    }

    @Test func otherAddressesDoNotWaitForTheName() async throws {
        try await following {
            try await wait { names.asked == [Self.first] }
            #expect(book.current.hostName == "studio.local")
            #expect(book.current.tailscaleAddress == Self.first)
            #expect(book.current.tailscaleName == nil)
            names.answer(0, with: "studio")
            try await wait { book.current.tailscaleName == "studio" }
            #expect(book.current.hostName == "studio.local")
            #expect(book.current.tailscaleAddress == Self.first)
        }
    }

    @Test(arguments: [true, false])
    func aLateAnswerForAnOldAddressIsDropped(comesFirst: Bool) async throws {
        try await following {
            try await wait { names.asked == [Self.first] }
            hasSecondAddress.turnOn()
            change.yield()
            // A lookup that hangs doesn't hold up the next one.
            try await wait { names.asked == [Self.first, Self.second] }
            #expect(book.current.tailscaleAddress == Self.second)
            if comesFirst {
                names.answer(0, with: "old")
                await settle()
                #expect(book.current.tailscaleName == nil)
            }
            names.answer(1, with: "studio")
            try await wait { book.current.tailscaleName == "studio" }
            names.answer(0, with: "old")
            await settle()
            #expect(book.current.tailscaleName == "studio")
            #expect(book.current.tailscaleAddress == Self.second)
        }
    }

    @Test func theNameStaysWhileItIsLookedUpAgain() async throws {
        try await following {
            try await findFirstName()
            change.yield()
            try await wait { names.asked.count == 2 }
            #expect(book.current.tailscaleName == "studio")
            names.answer(1, with: "mini")
            try await wait { book.current.tailscaleName == "mini" }
            change.yield()
            try await wait { names.asked.count == 3 }
            #expect(book.current.tailscaleName == "mini")
            // For example because MagicDNS was turned off. The name goes after the last attempt.
            for attempt in 0..<2 {
                names.answer(2 + attempt, with: nil)
                try await wait { waits.asked.count == attempt + 1 }
                #expect(book.current.tailscaleName == "mini")
                waits.end(attempt)
                try await wait { names.asked.count == attempt + 4 }
                #expect(book.current.tailscaleName == "mini")
            }
            names.answer(4, with: nil)
            try await wait { book.current.tailscaleName == nil }
            #expect(book.current.tailscaleAddress == Self.first)
        }
    }

    /// Tailscale's name server may not answer yet when the address has just appeared.
    @Test(arguments: [1, 2])
    func aNameThatIsNotFoundIsLookedUpAgain(failures: Int) async throws {
        try await following {
            for attempt in 0..<failures {
                try await wait { names.asked.count == attempt + 1 }
                names.answer(attempt, with: nil)
                try await wait { waits.asked.count == attempt + 1 }
                // Not before the wait is over.
                await settle()
                #expect(names.asked.count == attempt + 1)
                waits.end(attempt)
            }
            try await wait { names.asked.count == failures + 1 }
            names.answer(failures, with: "studio")
            try await wait { book.current.tailscaleName == "studio" }
            await settle()
            #expect(names.asked == Array(repeating: Self.first, count: failures + 1))
            #expect(waits.asked == Array([.seconds(2), .seconds(10)].prefix(failures)))
        }
    }

    @Test func theThirdAttemptIsTheLast() async throws {
        try await following {
            for attempt in 0..<2 {
                try await wait { names.asked.count == attempt + 1 }
                names.answer(attempt, with: nil)
                try await wait { waits.asked.count == attempt + 1 }
                waits.end(attempt)
            }
            try await wait { names.asked.count == 3 }
            names.answer(2, with: nil)
            await settle()
            #expect(names.asked.count == 3)
            #expect(waits.asked == [.seconds(2), .seconds(10)])
            #expect(book.current.tailscaleName == nil)
        }
    }

    @Test func anUpdateEndsTheWaitForAnotherAttempt() async throws {
        try await following {
            try await wait { names.asked == [Self.first] }
            names.answer(0, with: nil)
            try await wait { waits.asked.count == 1 }
            hasSecondAddress.turnOn()
            change.yield()
            try await wait { names.asked == [Self.first, Self.second] }
            waits.end(0)
            await settle()
            #expect(names.asked == [Self.first, Self.second])
            names.answer(1, with: "studio")
            try await wait { book.current.tailscaleName == "studio" }
            #expect(waits.asked.count == 1)
        }
    }

    /// Closing the settings page ends one `follow()`, and opening it again starts the next.
    @Test func aFollowThatEndsWhileItReadsPublishesNothing() async throws {
        let old = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let book = RemoteMacAddressBook(read: {
            old.withLock { $0?.cancel() }
            return RemoteMacLocalAddresses(localHostName: "old", interfaces: [
                RemoteMacInterfaceAddress(interface: "utun4", address: Self.first)
            ])
        }, findName: { [names] in await names.find($0) }, networkChanges: { AsyncStream { $0.finish() } })
        // It starts once this test waits for it.
        let task = Task { await book.follow() }
        old.withLock { $0 = task }
        await task.value
        await settle()
        #expect(book.current == RemoteMacLocalAddresses(localHostName: nil, interfaces: []))
        #expect(names.asked.isEmpty)
        names.finish()
    }

    @Test func theNameIsNotKeptForAnotherAddress() async throws {
        try await following {
            try await findFirstName()
            hasSecondAddress.turnOn()
            change.yield()
            try await wait { names.asked == [Self.first, Self.second] }
            #expect(book.current.tailscaleAddress == Self.second)
            #expect(book.current.tailscaleName == nil)
        }
    }

    @Test(arguments: [true, false])
    func theNameGoesWithTailscale(isKnown: Bool) async throws {
        try await following {
            try await wait { names.asked == [Self.first] }
            if isKnown { try await findFirstName() }
            hasTailscale.turnOff()
            change.yield()
            try await wait { book.current.tailscaleAddress == nil }
            #expect(book.current.tailscaleName == nil)
            names.answer(0, with: "old")
            await settle()
            #expect(book.current.tailscaleName == nil)
            #expect(book.current.hostName == "studio.local")
            #expect(names.asked.count == 1)
        }
    }

    @Test func withoutTailscaleNothingIsLookedUp() async throws {
        hasTailscale.turnOff()
        try await following {
            try await wait { book.current.hostName == "studio.local" }
            await settle()
            #expect(names.asked.isEmpty)
        }
    }
}
