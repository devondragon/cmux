import Foundation

/// What the Remote Macs page shows. The app sends a new one after every change.
///
/// Names and messages are display text. The app builds the messages, and takes the ones whose
/// wording is fixed from here: ``portInUseMessage``, ``Laptop/removalNotSavedMessage``,
/// ``Host/stillListsThisMacMessage`` and ``Host/mayListThisMacMessage``.
public struct RemoteMacsSettingsSnapshot: Equatable, Sendable {
    /// A Mac that can connect to this one.
    public struct Laptop: Identifiable, Equatable, Sendable {
        /// Identifies the pairing. The page passes it to ``RemoteMacsSettingsActions/removeLaptop``.
        public let id: String
        /// The name that Mac gave when it paired.
        public let name: String
        /// When it last paired. Tells Macs with the same name apart.
        public let pairedAt: Date
        /// Whether it has an open connection to this Mac.
        public let isConnected: Bool

        /// Creates a row.
        ///
        /// - Parameters:
        ///   - id: Identifies the pairing.
        ///   - name: The Mac's name.
        ///   - pairedAt: When it last paired.
        ///   - isConnected: Whether it is connected now.
        public init(id: String, name: String, pairedAt: Date, isConnected: Bool = false) {
            self.id = id
            self.name = name
            self.pairedAt = pairedAt
            self.isConnected = isConnected
        }

        /// Warns that the removal lasts only until the app quits, because it couldn't be saved.
        public var removalNotSavedMessage: String {
            String(
                localized: "settings.remoteMacs.laptop.removalNotSaved",
                defaultValue: "\(name) was removed, but the change couldn't be saved. It will be able to connect again after dmux restarts.",
                bundle: .module
            )
        }
    }

    /// A Mac that this one can connect to.
    public struct Host: Identifiable, Equatable, Sendable {
        /// Identifies the pairing. The page passes it to ``RemoteMacsSettingsActions/removeHost``.
        public let id: String
        /// The name that Mac gave when it paired.
        public let name: String
        /// When it last paired. Tells Macs with the same name apart.
        public let pairedAt: Date
        /// Whether this Mac has an open connection to it.
        public let isConnected: Bool
        /// Whether its pairing is being removed. That can take some seconds when it is away.
        public let isRemoving: Bool

        /// Creates a row.
        ///
        /// - Parameters:
        ///   - id: Identifies the pairing.
        ///   - name: The Mac's name.
        ///   - pairedAt: When it last paired.
        ///   - isConnected: Whether this Mac is connected to it now.
        ///   - isRemoving: Whether its pairing is being removed.
        public init(id: String, name: String, pairedAt: Date, isConnected: Bool = false, isRemoving: Bool = false) {
            self.isRemoving = isRemoving
            self.id = id
            self.name = name
            self.pairedAt = pairedAt
            self.isConnected = isConnected
        }

        /// Says that only this Mac forgot the pairing, because the other one didn't answer.
        public var stillListsThisMacMessage: String {
            String(
                localized: "settings.remoteMacs.host.stillListsThisMac",
                defaultValue: "The pairing was removed on this Mac, but \"\(name)\" couldn't be reached and still lists this Mac as paired. Remove this Mac there, too.",
                bundle: .module
            )
        }

        /// Says that the other Mac may have saved a pairing that this one doesn't have, because its
        /// answer got lost and it can't be asked to forget it.
        public var mayListThisMacMessage: String {
            String(
                localized: "settings.remoteMacs.host.mayListThisMac",
                defaultValue: "\"\(name)\" may list this Mac as paired. If it does, remove this Mac there.",
                bundle: .module
            )
        }
    }

    /// A result that the user has to read, such as a Mac that still lists this one.
    public struct Notice: Identifiable, Equatable, Sendable {
        /// Identifies the notice. The page passes it to ``RemoteMacsSettingsActions/dismissNotice``.
        public let id: UUID
        /// The text to show.
        public let text: String

        /// Creates a notice.
        ///
        /// - Parameters:
        ///   - id: Identifies the notice.
        ///   - text: The text to show.
        public init(id: UUID, text: String) {
            self.id = id
            self.text = text
        }
    }

    /// The port that an address leaves out.
    public static let defaultPort = 47611

    /// Whether the user turned the setting on. A policy can still forbid connections.
    public var isAllowed: Bool
    /// Why a policy locks the setting, or nil when none does.
    public var managedMessage: String?
    /// This Mac's `.local` name.
    public var hostName: String
    /// This Mac's Tailscale address, if it has one.
    public var tailscaleAddress: String?
    /// The name that leads to ``tailscaleAddress``, once it is known.
    public var tailscaleName: String?
    /// The port to listen on.
    public var port: Int
    /// Why this Mac isn't listening although it should, or nil.
    public var listenerMessage: String?
    /// Why this Mac's key can't be used, or nil.
    public var keyMessage: String?
    /// Whether the list of paired Macs is there but can't be used. Nobody can connect then, and an
    /// empty ``laptops`` or ``hosts`` doesn't mean that there are none.
    public var pairingsAreUnreadable: Bool
    /// The Macs that can connect to this one.
    public var laptops: [Laptop]
    /// The Macs that this one can connect to.
    public var hosts: [Host]
    /// Unread results of removing ``laptops``, oldest first. The app keeps them until they are dismissed.
    public var laptopNotices: [Notice]
    /// Unread results of removing ``hosts``, oldest first. The app keeps them until they are dismissed.
    public var hostNotices: [Notice]

    /// Creates a snapshot. The defaults are those of a Mac that has never used the feature.
    ///
    /// - Parameters:
    ///   - isAllowed: Whether the user turned the setting on.
    ///   - managedMessage: Why a policy locks the setting.
    ///   - hostName: This Mac's `.local` name.
    ///   - tailscaleAddress: This Mac's Tailscale address.
    ///   - tailscaleName: The name that leads to `tailscaleAddress`.
    ///   - port: The port to listen on.
    ///   - listenerMessage: Why this Mac isn't listening although it should.
    ///   - keyMessage: Why this Mac's key can't be used.
    ///   - pairingsAreUnreadable: Whether the list of paired Macs can't be used.
    ///   - laptops: The Macs that can connect to this one.
    ///   - hosts: The Macs that this one can connect to.
    ///   - laptopNotices: Unread results of removing laptops.
    ///   - hostNotices: Unread results of removing hosts.
    public init(
        isAllowed: Bool = false,
        managedMessage: String? = nil,
        hostName: String = "",
        tailscaleAddress: String? = nil,
        tailscaleName: String? = nil,
        port: Int = RemoteMacsSettingsSnapshot.defaultPort,
        listenerMessage: String? = nil,
        keyMessage: String? = nil,
        pairingsAreUnreadable: Bool = false,
        laptops: [Laptop] = [],
        hosts: [Host] = [],
        laptopNotices: [Notice] = [],
        hostNotices: [Notice] = []
    ) {
        self.isAllowed = isAllowed
        self.managedMessage = managedMessage
        self.hostName = hostName
        self.tailscaleAddress = tailscaleAddress
        self.tailscaleName = tailscaleName
        self.port = port
        self.listenerMessage = listenerMessage
        self.keyMessage = keyMessage
        self.pairingsAreUnreadable = pairingsAreUnreadable
        self.laptops = laptops
        self.hosts = hosts
        self.laptopNotices = laptopNotices
        self.hostNotices = hostNotices
    }

    /// Says that the list of paired Macs can't be used, or nil when it can.
    public var pairingsMessage: String? {
        guard pairingsAreUnreadable else { return nil }
        return String(
            localized: "settings.remoteMacs.pairings.unreadable",
            defaultValue: "The list of paired Macs can't be read, so no Mac can connect.",
            bundle: .module
        )
    }

    /// Why no Mac can connect although the setting is on, or nil. A pairing code can't work then.
    var blockingMessage: String? { pairingsMessage ?? keyMessage ?? listenerMessage }

    /// Says that another program has ``port``.
    public var portInUseMessage: String {
        // As text, because a number would get a grouping separator.
        let port = String(port)
        return String(
            localized: "settings.remoteMacs.port.inUse",
            defaultValue: "Port \(port) is in use by another program, so no Mac can connect. Choose another port.",
            bundle: .module
        )
    }

    /// The addresses to type on the other Mac, best first. Each works on its own.
    ///
    /// A Tailscale address works from any network, so it comes before the `.local` name.
    var addresses: [RemoteMacsAddress] {
        var addresses: [RemoteMacsAddress] = []
        if let tailscaleAddress {
            if let tailscaleName {
                addresses.append(RemoteMacsAddress(text: withPort(tailscaleName), note: recommendedNote))
            }
            addresses.append(RemoteMacsAddress(
                text: withPort(tailscaleAddress), note: tailscaleName == nil ? recommendedNote : tailscaleNote
            ))
        }
        if !hostName.isEmpty {
            // On its own there is nothing to choose.
            addresses.append(RemoteMacsAddress(text: withPort(hostName), note: addresses.isEmpty ? nil : sameNetworkNote))
        }
        return addresses
    }

    /// Adds the port to a host, unless it is the default one.
    private func withPort(_ host: String) -> String {
        guard port != Self.defaultPort else { return host }
        // An IPv6 address needs brackets to carry a port.
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private var recommendedNote: String {
        String(localized: "settings.remoteMacs.address.recommended", defaultValue: "Tailscale (recommended)", bundle: .module)
    }

    private var tailscaleNote: String {
        String(localized: "settings.remoteMacs.address.tailscale", defaultValue: "Tailscale", bundle: .module)
    }

    private var sameNetworkNote: String {
        String(localized: "settings.remoteMacs.address.sameNetwork", defaultValue: "Same network only", bundle: .module)
    }
}
