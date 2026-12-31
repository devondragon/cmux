import CmuxFoundation
import Foundation
import Testing
@testable import CmuxComputerUse

/// A dmux opened from a cmux terminal inherits cmux's variables. If it used them,
/// both apps would install their helper in one folder and replace each other's.
struct DmuxRuntimeScopeTests {
    private static let inherited = [
        "CMUX_TAG": "some-tag",
        "CMUX_CUA_RUNTIME_SCOPE": "com.cmuxterm.app",
        "CMUX_BUNDLE_ID": "com.cmuxterm.app",
    ]

    @Test(arguments: ["CMUX_TAG", "CMUX_CUA_RUNTIME_SCOPE", "CMUX_BUNDLE_ID"])
    func dmuxIgnoresEachInheritedVariable(name: String) {
        #expect(Self.paths([name: Self.inherited[name]!], app: DmuxIdentity.bundleIdentifier).scope
            == DmuxIdentity.bundleIdentifier)
    }

    @Test func dmuxAndCmuxNeverShareAFolderOrSocket() {
        let dmux = Self.paths(Self.inherited, app: DmuxIdentity.bundleIdentifier)
        let cmux = Self.paths(Self.inherited, app: "com.cmuxterm.app")
        #expect(dmux.installedHelperAppURL != cmux.installedHelperAppURL)
        #expect(dmux.runtimeDirectoryURL != cmux.runtimeDirectoryURL)
        #expect(dmux.stateDirectoryURL != cmux.stateDirectoryURL)
        #expect(dmux.scope == Self.paths([:], app: DmuxIdentity.bundleIdentifier).scope)
    }

    @Test func otherAppsKeepTheirPrecedence() {
        #expect(Self.paths(["CMUX_CUA_RUNTIME_SCOPE": "scope"], app: "com.cmuxterm.app").scope == "scope")
        #expect(Self.paths(["CMUX_BUNDLE_ID": "id"], app: "com.cmuxterm.app").scope == "id")
        #expect(Self.paths(["CMUX_TAG": "tag"], app: "com.cmuxterm.app").scope.hasPrefix("tag-"))
    }

    private static func paths(_ environment: [String: String], app: String) -> ComputerUseRuntimePaths {
        ComputerUseRuntimePaths(
            homeDirectoryURL: URL(fileURLWithPath: "/Users/someone"),
            socketRootDirectoryURL: URL(fileURLWithPath: "/tmp"),
            userIdentifier: 501,
            environment: environment,
            bundleIdentifier: app,
            authenticationToken: "token",
            hostAuthenticationToken: "host-token"
        )
    }
}
