import CMUXMobileCore
import Foundation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Makes a test host answer requests for its list of workspaces and groups in the wrong way.
struct RemoteMacTestListFault: Sendable {
    /// The host refuses, and a laptop keeps the list that it has.
    let refuses = RemoteMacTestSwitch()
    /// The laptop has to start over with an empty list, and then the host refuses.
    let makesForget = RemoteMacTestSwitch()

    /// The wrong answer, or nil when the host should answer.
    func answer(_ request: MobileHostRPCRequest) -> MobileHostRPCResult? {
        guard request.method == "mobile.sync.fetch", refuses.isOn || makesForget.isOn else { return nil }
        let coder = MobileSyncFrameCoder()
        if !refuses.isOn,
           let asked = try? coder.decode(MobileSyncFetchRequest.self, fromJSONObject: request.params),
           asked.collections.contains(where: { $0.cursor != nil }),
           // A change from another start of the host doesn't fit the list that the laptop has.
           let unfit = try? coder.jsonObject(from: MobileSyncFetchResponse(
               epoch: "another-start",
               workspaces: MobileSyncCollectionPayload(mode: .delta, rev: 2, fromRev: 1, records: [], removedIDs: []),
               groups: nil
           )) {
            return .ok(unfit)
        }
        return .failure(MobileHostRPCError(code: "unavailable", message: "Not now"))
    }
}
