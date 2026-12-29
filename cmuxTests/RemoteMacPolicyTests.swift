import CmuxSettings
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: each policy key alone, as a configuration profile forces it.
@Suite struct RemoteMacPolicyTests {
    private func policy(forcing key: ManagedDevicePolicyKey?) -> RemoteMacPolicy {
        RemoteMacPolicy(managed: ManagedDevicePolicy(
            releaseDomainDefaults: nil, forcedObject: { _, asked in asked == key?.rawValue ? true : nil }
        ))
    }

    @Test(arguments: [
        (ManagedDevicePolicyKey.disableRemoteControl, false, false),
        (.disableIncomingDeviceAccess, false, true),
        (.disableDeviceDiscovery, true, false),
        (.disableRemoteConnections, true, false),
        (.disableIrohNetworking, true, false),
        (.disableCloud, true, true),
        (nil, true, true),
    ] as [(ManagedDevicePolicyKey?, Bool, Bool)])
    func eachKeyForbidsItsDirection(key: ManagedDevicePolicyKey?, accepting: Bool, connecting: Bool) {
        let policy = policy(forcing: key)
        #expect(policy.allowsAccepting == accepting)
        #expect(policy.allowsConnecting == connecting)
    }
}
