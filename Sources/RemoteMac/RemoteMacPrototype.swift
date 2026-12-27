#if DEBUG
import AppKit
import CMUXMobileCore
import CmuxCloud
import CmuxMobileTransport
import CmuxSettings
import CmuxSurfaceCatalogModel
import CmuxTerminalSizing
import Foundation
import OSLog

nonisolated private let remoteMacLog = Logger(subsystem: "dev.cmux", category: "remote-mac-prototype")

/// Fork: DMX-11 step 1. Links this app to dmux on another Mac with a fixed key,
/// reusing the device mirroring, and reports the typing delay.
///
/// Debug builds only, and only with an explicit configuration file. It needs no
/// cmux account and sends nothing to cmux's servers.
@MainActor
final class RemoteMacPrototype: NSObject {
    enum PrototypeError: Error, LocalizedError {
        case notClient
        case workspaceNotFound(String)
        case noMirroredTerminal
        case disabledByPolicy

        var errorDescription: String? {
            switch self {
            case .notClient: "This app is not a remote Mac prototype client."
            case .workspaceNotFound(let id): "No workspace \(id) on the other Mac."
            case .noMirroredTerminal: "Open a workspace from the other Mac first."
            case .disabledByPolicy: ManagedRemoteConnectionsPolicy.disabledMessage
            }
        }
    }

    private let configuration: RemoteMacPrototypeConfiguration
    private let catalog: SurfaceCatalog
    private var listener: RemoteMacPrototypeListener?
    private var provider: DeviceSurfaceProvider?
    private var policyTask: Task<Void, Never>?

    /// Starts the prototype when the launch environment asks for it; otherwise nil.
    static func launch(environment: [String: String], catalog: SurfaceCatalog) -> RemoteMacPrototype? {
        guard let path = environment[RemoteMacPrototypeConfiguration.environmentKey], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        do {
            let prototype = RemoteMacPrototype(configuration: try .load(from: url), catalog: catalog)
            try prototype.start(configurationURL: url)
            return prototype
        } catch {
            remoteMacLog.error("remote Mac prototype not started: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    init(configuration: RemoteMacPrototypeConfiguration, catalog: SurfaceCatalog) {
        self.configuration = configuration
        self.catalog = catalog
        super.init()
    }

    private func start(configurationURL: URL) throws {
        switch configuration.role {
        case .host:
            let instance = SurfaceDeviceInstanceID(
                deviceID: MobileHostIdentity.deviceID(), tag: MobileHostIdentity.instanceTag()
            )
            try configuration
                .clientConfiguration(hostInstance: instance, hostName: Host.current().localizedName ?? "Mac")
                .write(to: configurationURL.deletingPathExtension().appendingPathExtension("client.json"))
            let listener = RemoteMacPrototypeListener(
                configuration: configuration, layouts: MobileHostIrxRuntime.shared.deviceWorkspaceLayouts
            )
            self.listener = listener
            listener.start()
        case .client:
            try connect()
        }
    }

    nonisolated private static var isAllowedByPolicy: Bool {
        ManagedRemoteConnectionsPolicy.isEnabled && !MobileRemoteControlPolicy.isDeviceDiscoveryDisabled()
    }

    private func connect() throws {
        guard Self.isAllowedByPolicy else { throw PrototypeError.disabledByPolicy }
        let grant = try RemoteMacPrototypeGrant(configuration: configuration)
        let record = DeviceDirectoryRecord(
            instance: grant.instance,
            deviceName: configuration.hostName ?? configuration.host,
            platform: "mac",
            bundleID: nil,
            presenceState: .unknown,
            isPaired: true,
            lastSeenAt: nil,
            routes: [grant.route],
            ownerUserID: nil,
            // Holding the key is the trust here; there is no account to compare.
            accountTrust: .sameAccount
        )
        let link = DeviceLink(
            record: record,
            runtime: DeviceLinkRuntime(
                sharedKeyTransport: RemoteMacPrototypeTransportFactory(
                    key: configuration.key, isAllowed: { Self.isAllowedByPolicy }
                ),
                routeSelector: DeviceRouteSelector(
                    allowsDebugLoopback: configuration.isLoopback,
                    allowsLegacyTailscale: !configuration.isLoopback
                )
            ),
            authorization: grant,
            isAllowed: { Self.isAllowedByPolicy }
        )
        let provider = DeviceSurfaceProvider(record: record, link: link, catalog: catalog)
        // The Mac in use sets the size, as DMX-11 decided; the default is the smallest window.
        provider.preferredSizingPolicy = TerminalSizingPolicy(mode: .latest)
        self.provider = provider
        catalog.register(provider)
        provider.update(record: record)
        policyTask = Self.stop(link, whenBannedIn: .default) { Self.isAllowedByPolicy }
    }

    /// Ends the link whenever a policy that bans it arrives. The transport
    /// factory refuses to dial again while the ban lasts.
    static func stop(
        _ link: DeviceLink, whenBannedIn center: NotificationCenter, isAllowed: @escaping @MainActor () -> Bool
    ) -> Task<Void, Never> {
        let changes = ManagedDevicePolicy.changeSignals(notificationCenter: center)
        return Task { @MainActor [weak link] in
            for await _ in changes where !isAllowed() {
                link?.stop()
            }
        }
    }

    // MARK: - Client actions

    var remoteWorkspaces: [SurfaceRemoteWorkspace] { provider?.info.remoteWorkspaces ?? [] }

    var status: [String: Any] {
        var result: [String: Any] = ["role": configuration.role.rawValue]
        if let listener { result["listener"] = String(describing: listener.state) }
        if let provider {
            result["phase"] = String(describing: provider.link.phase)
            if let failure = provider.link.lastFailure { result["last_failure"] = failure.message }
            result["mirrored_terminals"] = provider.sessions.map { panelID, session in
                [
                    "panel_id": panelID.uuidString,
                    "remote_surface_id": session.remoteSurfaceID.uuidString,
                    "phase": String(describing: session.phase),
                ]
            }
            result["workspaces"] = remoteWorkspaces.map { ["id": $0.id, "name": $0.name] }
        }
        return result
    }

    @discardableResult
    func openWorkspace(id: String, focus: Bool) async throws -> [String: Any] {
        guard let provider else { throw PrototypeError.notClient }
        guard let workspace = remoteWorkspaces.first(where: { $0.id == id }) else {
            throw PrototypeError.workspaceNotFound(id)
        }
        let opened = try await TerminalController.openExistingRemoteWorkspace(
            workspace, machine: provider.machine, provider: provider, catalog: catalog, focus: focus
        )
        return [
            "workspace_id": opened.workspaceID.uuidString,
            "panel_ids": opened.projections.map { $0.panelID.uuidString },
        ]
    }

    func measureTypingDelay(panelID: UUID?, count: Int) async throws -> [String: Any] {
        guard let provider else { throw PrototypeError.notClient }
        let session = panelID.map { provider.sessions[$0] } ?? provider.sessions.values.first { $0.phase == .attached }
        guard let session else { throw PrototypeError.noMirroredTerminal }
        let delay = RemoteMacTypingDelay(session: session, link: provider.link)
        let roundTrips = try await delay.roundTrips(count: count)
        let keystrokes = try await delay.keystrokes(count: count)
        remoteMacLog.info("typing delay \(String(describing: keystrokes), privacy: .public) round trip \(String(describing: roundTrips), privacy: .public)")
        return ["round_trip": roundTrips?.payload ?? [:], "keystroke": keystrokes?.payload ?? [:]]
    }
}
#endif
