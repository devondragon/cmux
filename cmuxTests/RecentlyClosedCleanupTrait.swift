import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Takes what a test added to the shared Recently Closed store out again, also
/// if the test fails. Use it after `.exclusiveAppContext`, which keeps other
/// tests that need the shared app state from running meanwhile.
struct RecentlyClosedCleanupTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let idsBefore = await recordIds()
        do {
            try await function()
        } catch {
            await removeRecords(except: idsBefore)
            throw error
        }
        await removeRecords(except: idsBefore)
    }

    @MainActor
    private func recordIds() -> Set<UUID> {
        Set(ClosedItemHistoryStore.shared.menuSnapshot().items.map(\.id))
    }

    @MainActor
    private func removeRecords(except idsBefore: Set<UUID>) {
        for id in recordIds().subtracting(idsBefore) {
            _ = ClosedItemHistoryStore.shared.removeRecord(id: id)
        }
    }
}

extension Trait where Self == RecentlyClosedCleanupTrait {
    static var cleansRecentlyClosed: Self { Self() }
}
